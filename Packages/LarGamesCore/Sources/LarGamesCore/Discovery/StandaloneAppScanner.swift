import Foundation

/// Scans user-designated directories for standalone macOS `.app` game bundles (read-only).
public struct StandaloneAppScanner: Sendable {
    public init() {}

    public func scan(folders: [LibraryFolder], fileManager: FileManager = .default) -> [DiscoveredGameItem] {
        scanWithRoots(folders: folders, fileManager: fileManager).items
    }

    public func scanWithRoots(folders: [LibraryFolder], fileManager: FileManager = .default) -> ScanBatchResult {
        var results: [DiscoveredGameItem] = []
        var scopes: [ScannedRootScope] = []

        for folder in folders where folder.kind == .standaloneApps {
            let configuredURL = URL(fileURLWithPath: folder.path, isDirectory: true).standardizedFileURL
            let resolvedURL = configuredURL.resolvingSymlinksInPath().standardizedFileURL
            guard let entries = try? fileManager.contentsOfDirectory(
                at: resolvedURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            scopes.append(ScannedRootScope(
                source: .standalone,
                installOwner: .user,
                rootPath: resolvedURL.path,
                libraryFolderID: folder.id
            ))
            if configuredURL.path != resolvedURL.path {
                scopes.append(ScannedRootScope(
                    source: .standalone,
                    installOwner: .user,
                    rootPath: configuredURL.path,
                    libraryFolderID: folder.id
                ))
            }

            for appURL in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where appURL.pathExtension.lowercased() == "app" {
                let values = try? appURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                guard let item = inspectAppBundle(at: appURL, libraryFolderID: folder.id, fileManager: fileManager) else { continue }
                results.append(item)
            }
        }

        return ScanBatchResult(items: results, scannedScopes: scopes)
    }

    public func inspectAppBundle(
        at appURL: URL,
        libraryFolderID: String? = nil,
        fileManager: FileManager = .default
    ) -> DiscoveredGameItem? {
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist", isDirectory: false)
        var title = appURL.deletingPathExtension().lastPathComponent
        var bundleID: String?

        if let data = try? Data(contentsOf: infoPlistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            if let displayName = plist["CFBundleDisplayName"] as? String, !displayName.isEmpty {
                title = displayName
            } else if let bundleName = plist["CFBundleName"] as? String, !bundleName.isEmpty {
                title = bundleName
            }
            if let id = plist["CFBundleIdentifier"] as? String, !id.isEmpty {
                bundleID = id
            }
        }

        let canonicalKey: String
        if let bundleID {
            canonicalKey = "macos:\(bundleID.lowercased())"
        } else {
            let normalized = title.lowercased().replacingOccurrences(of: " ", with: "-")
            canonicalKey = "macos:name:\(normalized)"
        }

        return DiscoveredGameItem(
            canonicalKey: canonicalKey,
            title: title,
            source: .standalone,
            platformSystem: .macOS,
            steamAppID: nil,
            buildVariant: .macOS,
            installOwner: .user,
            installPath: appURL.standardizedFileURL.path,
            executablePath: appURL.standardizedFileURL.path,
            installedBuildID: nil,
            updateRequired: false,
            romHash: nil,
            localArtworkHints: [.icon: appURL.standardizedFileURL.path],
            isBuildResolved: true,
            libraryFolderID: libraryFolderID
        )
    }
}

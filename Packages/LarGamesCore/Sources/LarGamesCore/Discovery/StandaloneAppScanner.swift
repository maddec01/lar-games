import Foundation

/// Scans user-designated directories for standalone macOS `.app` game bundles (read-only).
public struct StandaloneAppScanner: Sendable {
    public init() {}

    public func scan(folders: [LibraryFolder], fileManager: FileManager = .default) -> [DiscoveredGameItem] {
        var results: [DiscoveredGameItem] = []

        for folder in folders where folder.kind == .standaloneApps {
            let rootURL = URL(fileURLWithPath: folder.path, isDirectory: true)
            guard let entries = try? fileManager.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for appURL in entries where appURL.pathExtension.lowercased() == "app" {
                guard let item = inspectAppBundle(at: appURL, fileManager: fileManager) else { continue }
                results.append(item)
            }
        }

        return results
    }

    public func inspectAppBundle(at appURL: URL, fileManager: FileManager = .default) -> DiscoveredGameItem? {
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
            installPath: appURL.path,
            executablePath: appURL.path,
            installedBuildID: nil,
            updateRequired: false,
            romHash: nil,
            localArtworkHints: [.icon: appURL.path]
        )
    }
}

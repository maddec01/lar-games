import Foundation

/// Result of a single scanner pass, pairing discovered items with the exact root scopes
/// that were verified mounted and successfully enumerated.
public struct ScanBatchResult: Sendable, Equatable {
    public let items: [DiscoveredGameItem]
    public let scannedScopes: [ScannedRootScope]

    public init(items: [DiscoveredGameItem], scannedScopes: [ScannedRootScope]) {
        self.items = items
        self.scannedScopes = scannedScopes
    }
}

/// Strictly read-only scanner for local macOS and Windows Steam libraries.
/// Parses `libraryfolders.vdf` and `appmanifest_*.acf` — never reads binary AppInfo V42
/// caches and never mutates `config.vdf` or any Steam file.
public struct SteamLibraryScanner: Sendable {
    /// Known non-game Steam redistributable / runtime AppIDs excluded from the user's game library.
    public static let excludedToolAppIDs: Set<Int> = [
        228980,  // Steamworks Common Redistributables
        1070560, // Steam Linux Runtime - Soldier
        1391110, // Steam Linux Runtime - Sniper
        1628350, // Steam Linux Runtime 3.0
        1493710, // Proton Experimental
        2180100, // Proton Hotfix
    ]

    /// Name prefixes identifying Steam compatibility/runtime tools rather than user games.
    public static let excludedToolNamePrefixes: [String] = [
        "proton ",
        "steam linux runtime",
        "steamworks common redistributables",
    ]

    public let defaultSteamRoot: URL

    public init(defaultSteamRoot: URL = Self.standardSteamRoot()) {
        self.defaultSteamRoot = defaultSteamRoot
    }

    public static func standardSteamRoot(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Steam", isDirectory: true)
    }

    /// Discovers all Steam library root URLs deterministically from `config/libraryfolders.vdf`
    /// and `steamapps/libraryfolders.vdf`, plus any explicit extra paths.
    public func discoverLibraryRoots(extraRoots: [URL] = []) -> [URL] {
        discoverLibraryRootsWithFolderIDs(extraFolders: extraRoots.map { (url: $0, folderID: nil) }).map(\.url)
    }

    private func discoverLibraryRootsWithFolderIDs(extraFolders: [(url: URL, folderID: String?)]) -> [(url: URL, folderID: String?)] {
        var roots: [(url: URL, folderID: String?)] = []
        var seen: Set<String> = []
        let fm = FileManager.default

        func appendIfPresent(_ url: URL, folderID: String?) {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            let normalized = resolved.path
            guard !seen.contains(normalized) else { return }
            let steamapps = resolved.appendingPathComponent("steamapps", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: steamapps.path, isDirectory: &isDir), isDir.boolValue {
                seen.insert(normalized)
                roots.append((resolved, folderID))
            }
        }

        appendIfPresent(defaultSteamRoot, folderID: nil)

        // Modern Steam stores the authoritative copy under config/libraryfolders.vdf; fall back to steamapps/.
        let vdfCandidates = [
            defaultSteamRoot.appendingPathComponent("config/libraryfolders.vdf", isDirectory: false),
            defaultSteamRoot.appendingPathComponent("steamapps/libraryfolders.vdf", isDirectory: false),
        ]
        for vdfURL in vdfCandidates {
            if let vdfText = try? String(contentsOf: vdfURL, encoding: .utf8),
               let parsed = try? VDFParser.parse(vdfText),
               let folders = (parsed["libraryfolders"] ?? parsed["LibraryFolders"])?.objectValue {
                // Sort keys numerically ("0", "1", "2", ...) so duplicate AppIDs resolve deterministically across scans.
                let sortedKeys = folders.keys.sorted { lhs, rhs in
                    if let li = Int(lhs), let ri = Int(rhs) { return li < ri }
                    return lhs < rhs
                }
                for key in sortedKeys {
                    guard let value = folders[key] else { continue }
                    if let path = value["path"]?.stringValue, !path.isEmpty {
                        appendIfPresent(URL(fileURLWithPath: path, isDirectory: true), folderID: nil)
                    } else if let directPath = value.stringValue, directPath.hasPrefix("/") {
                        appendIfPresent(URL(fileURLWithPath: directPath, isDirectory: true), folderID: nil)
                    }
                }
            }
        }

        for extra in extraFolders {
            let normalizedURL = extra.url.lastPathComponent.lowercased() == "steamapps"
                ? extra.url.deletingLastPathComponent()
                : extra.url
            appendIfPresent(normalizedURL, folderID: extra.folderID)
        }

        return roots
    }

    /// Returns the standardized and symlink-resolved `steamapps/common` paths for a configured Steam
    /// library root OR direct `steamapps` directory, matching `discoverLibraryRootsWithFolderIDs` normalization.
    public static func normalizedSteamCommonPaths(for folderPath: String) -> [String] {
        let rawURL = URL(fileURLWithPath: folderPath, isDirectory: true)
        let candidateRoots: [URL] = [
            rawURL.standardizedFileURL,
            rawURL.resolvingSymlinksInPath().standardizedFileURL,
        ]
        var paths: [String] = []
        var seen: Set<String> = []
        func appendPath(_ p: String) {
            if seen.insert(p).inserted { paths.append(p) }
        }
        for root in candidateRoots {
            let normalizedRoot = root.lastPathComponent.lowercased() == "steamapps"
                ? root.deletingLastPathComponent()
                : root
            appendPath(normalizedRoot.path)
            let common = normalizedRoot.appendingPathComponent("steamapps/common", isDirectory: true)
            appendPath(common.standardizedFileURL.path)
            appendPath(common.resolvingSymlinksInPath().standardizedFileURL.path)
        }
        return paths
    }

    public func scan(extraRoots: [URL] = []) -> [DiscoveredGameItem] {
        scanWithRoots(extraRoots: extraRoots).items
    }

    public func scanWithRoots(extraRoots: [URL] = []) -> ScanBatchResult {
        scanWithRoots(extraFolders: extraRoots.map { (url: $0, folderID: nil) })
    }

    public func scanWithRoots(extraFolders: [(url: URL, folderID: String?)]) -> ScanBatchResult {
        let roots = discoverLibraryRootsWithFolderIDs(extraFolders: extraFolders)
        let fm = FileManager.default
        var results: [DiscoveredGameItem] = []
        var scopes: [ScannedRootScope] = []
        var discoveredByAppID: [Int: (index: Int, isResolved: Bool)] = [:]
        var resolvedAppIDs: Set<Int> = []

        for entry in roots {
            let root = entry.url
            let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
            let commonDir = steamapps.appendingPathComponent("common", isDirectory: true)
                .resolvingSymlinksInPath()
                .standardizedFileURL
            guard let files = try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil) else {
                continue
            }

            let manifests = files
                .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            var unparsedAppIDs: Set<Int> = []
            var hadUnidentifiableReadFailure = false

            for fileURL in manifests {
                switch parseManifestOutcome(fileURL: fileURL, commonDir: commonDir, libraryFolderID: entry.folderID, fileManager: fm) {
                case let .parsed(item):
                    if let appID = item.steamAppID {
                        if let existing = discoveredByAppID[appID] {
                            // Prefer a resolved candidate over an earlier unresolved manifest in another library.
                            if !existing.isResolved && item.isBuildResolved {
                                results[existing.index] = item
                                discoveredByAppID[appID] = (existing.index, true)
                                resolvedAppIDs.insert(appID)
                                unparsedAppIDs.remove(appID)
                            }
                            continue
                        }
                        discoveredByAppID[appID] = (results.count, item.isBuildResolved)
                        if item.isBuildResolved {
                            resolvedAppIDs.insert(appID)
                        } else {
                            // Protect any existing installation for this AppID from pruning while unresolved.
                            unparsedAppIDs.insert(appID)
                        }
                    }
                    results.append(item)
                case .excludedOrMissingInstallDir:
                    continue
                case .readOrParseFailed:
                    if let filenameAppID = Self.extractAppID(fromManifestFilename: fileURL.lastPathComponent) {
                        unparsedAppIDs.insert(filenameAppID)
                    } else {
                        hadUnidentifiableReadFailure = true
                    }
                }
            }

            // Record this library's common/ directory as eligible for pruning, explicitly protecting any
            // AppID whose manifest existed on disk but was unreadable or truncated mid-write.
            if !hadUnidentifiableReadFailure {
                scopes.append(ScannedRootScope(
                    source: .steam,
                    installOwner: .steam,
                    rootPath: commonDir.path,
                    libraryFolderID: entry.folderID,
                    excludedSubtrees: [],
                    excludedSteamAppIDs: unparsedAppIDs
                ))
            }
        }

        // If a later library supplied a resolved candidate for an AppID that was unresolved in an earlier
        // library, remove that AppID from earlier scopes' exclusions so stale unresolved rows can reconcile.
        if !resolvedAppIDs.isEmpty {
            scopes = scopes.map { scope in
                let remaining = scope.excludedSteamAppIDs.subtracting(resolvedAppIDs)
                if remaining == scope.excludedSteamAppIDs { return scope }
                return ScannedRootScope(
                    source: scope.source,
                    installOwner: scope.installOwner,
                    rootPath: scope.rootPath,
                    libraryFolderID: scope.libraryFolderID,
                    excludedSubtrees: scope.excludedSubtrees,
                    excludedSteamAppIDs: remaining
                )
            }
        }

        return ScanBatchResult(items: results, scannedScopes: scopes)
    }

    private enum ManifestParseOutcome {
        case parsed(DiscoveredGameItem)
        case excludedOrMissingInstallDir
        case readOrParseFailed
    }

    private static func extractAppID(fromManifestFilename filename: String) -> Int? {
        guard filename.hasPrefix("appmanifest_"), filename.hasSuffix(".acf") else { return nil }
        let start = filename.index(filename.startIndex, offsetBy: "appmanifest_".count)
        let end = filename.index(filename.endIndex, offsetBy: -".acf".count)
        return Int(filename[start..<end])
    }

    public func parseManifest(
        fileURL: URL,
        commonDir: URL,
        fileManager: FileManager = .default
    ) -> DiscoveredGameItem? {
        if case let .parsed(item) = parseManifestOutcome(fileURL: fileURL, commonDir: commonDir, libraryFolderID: nil, fileManager: fileManager) {
            return item
        }
        return nil
    }

    private func parseManifestOutcome(
        fileURL: URL,
        commonDir: URL,
        libraryFolderID: String?,
        fileManager: FileManager
    ) -> ManifestParseOutcome {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              let parsed = try? VDFParser.parse(text),
              let appState = parsed["AppState"] ?? parsed["appstate"],
              let appIDString = appState["appid"]?.stringValue,
              let appID = Int(appIDString),
              let name = appState["name"]?.stringValue, !name.isEmpty,
              let installDir = appState["installdir"]?.stringValue, !installDir.isEmpty
        else { return .readOrParseFailed }

        if Self.excludedToolAppIDs.contains(appID) {
            return .excludedOrMissingInstallDir
        }

        let lowerName = name.lowercased()
        if Self.excludedToolNamePrefixes.contains(where: { lowerName.hasPrefix($0) }) {
            return .excludedOrMissingInstallDir
        }

        // Enforce path confinement strictly inside `commonDir` (reject path traversal / symlinks escaping commonDir).
        let canonicalCommon = commonDir.resolvingSymlinksInPath().standardizedFileURL
        let candidateInstall = canonicalCommon.appendingPathComponent(installDir, isDirectory: true)
        let resolvedInstall = candidateInstall.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedInstall.path.hasPrefix(canonicalCommon.path + "/") else {
            return .excludedOrMissingInstallDir
        }

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedInstall.path, isDirectory: &isDir), isDir.boolValue else {
            return .excludedOrMissingInstallDir
        }

        let stateFlags = Int(appState["StateFlags"]?.stringValue ?? "0") ?? 0
        let buildID = appState["buildid"]?.stringValue
        let targetBuildID = appState["TargetBuildID"]?.stringValue
        let hasValidTarget = targetBuildID.map { !$0.isEmpty && $0 != "0" } ?? false
        let updateRequired = ((stateFlags & 0x2) != 0) || (hasValidTarget && buildID != nil && targetBuildID != buildID)

        let detected = detectInstalledBuild(in: resolvedInstall, gameName: name, fileManager: fileManager)
        let platformSystem: PlatformSystem = detected.variant == .macOS ? .macOS : .windows
        let artworkHints = discoverLocalSteamArtworkHints(appID: appID, fileManager: fileManager)
        let artworkDimensions = Self.measureArtworkDimensions(artworkHints)

        return .parsed(DiscoveredGameItem(
            canonicalKey: "steam:\(appID)",
            title: name,
            source: .steam,
            platformSystem: platformSystem,
            steamAppID: appID,
            buildVariant: detected.variant,
            installOwner: .steam,
            installPath: resolvedInstall.path,
            executablePath: detected.executablePath,
            installedBuildID: buildID,
            updateRequired: updateRequired,
            romHash: nil,
            localArtworkHints: artworkHints,
            artworkDimensions: artworkDimensions,
            isBuildResolved: detected.isResolved,
            libraryFolderID: libraryFolderID
        ))
    }

    public struct DetectedBuild: Sendable, Equatable {
        public let variant: BuildVariant
        public let executablePath: String?
        public let isResolved: Bool

        public init(variant: BuildVariant, executablePath: String?, isResolved: Bool = true) {
            self.variant = variant
            self.executablePath = executablePath
            self.isResolved = isResolved
        }
    }

    /// Inspects a Steam game's install directory read-only to classify macOS `.app` vs Windows `.exe`
    /// and rank the best launch target (excluding redistributables, uninstallers, and crash handlers).
    public func detectInstalledBuild(
        in installURL: URL,
        gameName: String,
        fileManager: FileManager = .default
    ) -> DetectedBuild {
        // 1. Check for native macOS .app bundle at top level or 1 level deep (including dotted dir names like "Game 1.2")
        if let appBundle = findMacAppBundle(in: installURL, gameName: gameName, fileManager: fileManager) {
            return DetectedBuild(variant: .macOS, executablePath: appBundle.path, isResolved: true)
        }

        // 2. Inspect for Windows .exe binaries (up to depth 4 to reach Unreal *Win64-Shipping.exe)
        if let exe = findRankedWindowsExecutable(in: installURL, gameName: gameName, fileManager: fileManager) {
            return DetectedBuild(variant: .windows, executablePath: exe.path, isResolved: true)
        }

        // 3. If no .app or .exe found, check for Windows DLL markers before defaulting to macOS (Unix/script ports)
        if containsWindowsDLLMarker(in: installURL, fileManager: fileManager) {
            return DetectedBuild(variant: .windows, executablePath: nil, isResolved: false)
        }
        return DetectedBuild(variant: .macOS, executablePath: nil, isResolved: false)
    }

    private func findMacAppBundle(in root: URL, gameName: String, fileManager: FileManager) -> URL? {
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard let topEntries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        func isValidAppBundle(_ url: URL) -> Bool {
            guard url.pathExtension.lowercased() == "app" else { return false }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { return false }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            return resolved.hasPrefix(canonicalRoot + "/")
        }

        let topApps = topEntries.filter(isValidAppBundle)
        if let best = rankAppBundles(topApps, gameName: gameName) {
            return best
        }

        var nestedApps: [URL] = []
        for dir in topEntries where !dir.lastPathComponent.lowercased().hasSuffix(".app") {
            let values = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            if let children = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) {
                nestedApps.append(contentsOf: children.filter(isValidAppBundle))
            }
        }
        return rankAppBundles(nestedApps, gameName: gameName)
    }

    private func rankAppBundles(_ bundles: [URL], gameName: String) -> URL? {
        guard !bundles.isEmpty else { return nil }
        let normalizedName = Self.normalizeForMatching(gameName)
        let ignoredTerms = ["crash", "helper", "unins", "updater", "report"]

        return bundles.max { lhs, rhs in
            scoreCandidate(lhs, normalizedGameName: normalizedName, ignoredTerms: ignoredTerms)
                < scoreCandidate(rhs, normalizedGameName: normalizedName, ignoredTerms: ignoredTerms)
        }
    }

    public func findRankedWindowsExecutable(
        in root: URL,
        gameName: String,
        fileManager: FileManager = .default
    ) -> URL? {
        let excludedPrefixes = [
            "vcredist", "vc_redist", "dxsetup", "directx", "dotnet", "ndp",
            "unins", "setup", "redist", "crash", "unitycrashhandler",
            "ueprereq", "easyanticheat_setup", "battleye", "vc20", "oalinst",
            "physx", "openal", "report", "bugreport", "bootstrap",
        ]
        let excludedDirs: Set<String> = [
            "redists", "_commonredist", "redist", "directx", "vcredist",
            "__installer", "support", "crashhandler",
        ]

        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        let maxDepth = 4
        var candidates: [(url: URL, depth: Int)] = []

        func collect(dir: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let entries = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for entry in entries {
                let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }

                let nameLower = entry.lastPathComponent.lowercased()
                if entry.pathExtension.lowercased() == "exe" {
                    guard values?.isRegularFile == true else { continue }
                    let resolved = entry.resolvingSymlinksInPath().standardizedFileURL.path
                    guard resolved.hasPrefix(canonicalRoot + "/") else { continue }
                    let stem = entry.deletingPathExtension().lastPathComponent.lowercased()
                    if !excludedPrefixes.contains(where: { stem.hasPrefix($0) || stem.contains("crashhandler") || stem.contains("uninstall") }) {
                        candidates.append((entry, depth))
                    }
                } else if depth < maxDepth,
                          values?.isDirectory == true,
                          !excludedDirs.contains(nameLower),
                          !nameLower.hasSuffix(".app") {
                    collect(dir: entry, depth: depth + 1)
                }
            }
        }

        collect(dir: root, depth: 0)
        guard !candidates.isEmpty else { return nil }

        let normalizedName = Self.normalizeForMatching(gameName)
        return candidates.max { lhs, rhs in
            let lScore = scoreExecutable(lhs.url, depth: lhs.depth, normalizedGameName: normalizedName)
            let rScore = scoreExecutable(rhs.url, depth: rhs.depth, normalizedGameName: normalizedName)
            return lScore < rScore
        }?.url
    }

    private func containsWindowsDLLMarker(in root: URL, fileManager: FileManager) -> Bool {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        return entries.contains { entry in
            let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true && entry.pathExtension.lowercased() == "dll"
        }
    }

    private func scoreCandidate(_ url: URL, normalizedGameName: String, ignoredTerms: [String]) -> Int {
        let stem = url.deletingPathExtension().lastPathComponent
        let lower = stem.lowercased()
        let normalizedStem = Self.normalizeForMatching(stem)
        var score = 0
        if normalizedStem == normalizedGameName { score += 100 }
        else if !normalizedStem.isEmpty && (normalizedGameName.contains(normalizedStem) || normalizedStem.contains(normalizedGameName)) {
            score += 60
        }
        if ignoredTerms.contains(where: { lower.contains($0) }) { score -= 120 }
        return score
    }

    private func scoreExecutable(_ url: URL, depth: Int, normalizedGameName: String) -> Int {
        let stem = url.deletingPathExtension().lastPathComponent
        let lower = stem.lowercased()
        let normalizedStem = Self.normalizeForMatching(stem)
        var score = max(0, 4 - depth) * 15

        if normalizedStem == normalizedGameName { score += 120 }
        else if !normalizedStem.isEmpty && (normalizedGameName.contains(normalizedStem) || normalizedStem.contains(normalizedGameName)) {
            score += 65
        }
        if lower.contains("launcher") { score -= 25 }
        if lower.contains("shipping") { score += 45 }
        if lower.contains("x64") || lower.contains("64") { score += 10 }
        if lower.contains("server") || lower.contains("dedicated") || lower.contains("editor") || lower.contains("tool") {
            score -= 60
        }
        return score
    }

    /// Looks up existing local Steam librarycache artwork files read-only (zero network calls),
    /// including both flat legacy paths and Steam's modern hashed subdirectories under `<appID>/`.
    private func discoverLocalSteamArtworkHints(appID: Int, fileManager: FileManager) -> [ArtworkSlot: String] {
        let cacheDir = defaultSteamRoot
            .appendingPathComponent("appcache/librarycache", isDirectory: true)
        var hints: [ArtworkSlot: String] = [:]

        let slotFilenames: [(ArtworkSlot, [String])] = [
            (.cover, ["library_600x900_2x.jpg", "library_600x900.jpg", "library_capsule.jpg", "header.jpg"]),
            (.hero, ["library_hero.jpg", "library_hero_2x.jpg"]),
            (.logo, ["logo.png"]),
            (.icon, ["icon.jpg", "icon.png"]),
        ]

        let legacySlotPaths: [(ArtworkSlot, [String])] = [
            (.cover, ["\(appID)_library_600x900.jpg", "\(appID)_header.jpg"]),
            (.hero, ["\(appID)_library_hero.jpg"]),
            (.logo, ["\(appID)_logo.png"]),
            (.icon, ["\(appID)_icon.jpg"]),
        ]

        let appDir = cacheDir.appendingPathComponent("\(appID)", isDirectory: true)
        var searchDirs: [URL] = [appDir]
        if let subEntries = try? fileManager.contentsOfDirectory(
            at: appDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for sub in subEntries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                if (try? sub.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    searchDirs.append(sub)
                }
            }
        }

        for (slot, filenames) in slotFilenames {
            outer: for filename in filenames {
                for dir in searchDirs {
                    let candidate = dir.appendingPathComponent(filename, isDirectory: false)
                    if fileManager.fileExists(atPath: candidate.path) {
                        hints[slot] = candidate.path
                        break outer
                    }
                }
            }
        }

        for (slot, legacyNames) in legacySlotPaths where hints[slot] == nil {
            for name in legacyNames {
                let candidate = cacheDir.appendingPathComponent(name, isDirectory: false)
                if fileManager.fileExists(atPath: candidate.path) {
                    hints[slot] = candidate.path
                    break
                }
            }
        }

        return hints
    }

    private static func measureArtworkDimensions(_ hints: [ArtworkSlot: String]) -> [ArtworkSlot: (width: Int, height: Int)] {
        var dims: [ArtworkSlot: (width: Int, height: Int)] = [:]
        for (slot, path) in hints {
            if let size = ImageHeaderProbe.pixelDimensions(atPath: path) {
                dims[slot] = size
            }
        }
        return dims
    }

    private static func normalizeForMatching(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}

import Foundation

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

    public let defaultSteamRoot: URL

    public init(defaultSteamRoot: URL = Self.standardSteamRoot()) {
        self.defaultSteamRoot = defaultSteamRoot
    }

    public static func standardSteamRoot(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Steam", isDirectory: true)
    }

    /// Discovers all Steam library root URLs from `libraryfolders.vdf` plus any explicit extra paths.
    public func discoverLibraryRoots(extraRoots: [URL] = []) -> [URL] {
        var roots: [URL] = []
        var seen: Set<String> = []
        let fm = FileManager.default

        func appendIfPresent(_ url: URL) {
            let normalized = url.standardizedFileURL.path
            guard !seen.contains(normalized) else { return }
            let steamapps = url.appendingPathComponent("steamapps", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: steamapps.path, isDirectory: &isDir), isDir.boolValue {
                seen.insert(normalized)
                roots.append(url)
            }
        }

        appendIfPresent(defaultSteamRoot)

        let vdfURL = defaultSteamRoot
            .appendingPathComponent("steamapps", isDirectory: true)
            .appendingPathComponent("libraryfolders.vdf", isDirectory: false)
        if let vdfText = try? String(contentsOf: vdfURL, encoding: .utf8),
           let parsed = try? VDFParser.parse(vdfText),
           let folders = (parsed["libraryfolders"] ?? parsed["LibraryFolders"])?.objectValue {
            for (_, value) in folders {
                if let path = value["path"]?.stringValue, !path.isEmpty {
                    appendIfPresent(URL(fileURLWithPath: path, isDirectory: true))
                } else if let directPath = value.stringValue, directPath.hasPrefix("/") {
                    appendIfPresent(URL(fileURLWithPath: directPath, isDirectory: true))
                }
            }
        }

        for extra in extraRoots {
            // Accept either `<root>` or `<root>/steamapps`
            if extra.lastPathComponent.lowercased() == "steamapps" {
                appendIfPresent(extra.deletingLastPathComponent())
            } else {
                appendIfPresent(extra)
            }
        }

        return roots
    }

    public func scan(extraRoots: [URL] = []) -> [DiscoveredGameItem] {
        let roots = discoverLibraryRoots(extraRoots: extraRoots)
        let fm = FileManager.default
        var results: [DiscoveredGameItem] = []

        for root in roots {
            let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
            let commonDir = steamapps.appendingPathComponent("common", isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil) else {
                continue
            }

            for fileURL in files where fileURL.lastPathComponent.hasPrefix("appmanifest_") && fileURL.pathExtension == "acf" {
                guard let item = parseManifest(fileURL: fileURL, commonDir: commonDir, fileManager: fm) else {
                    continue
                }
                results.append(item)
            }
        }

        return results
    }

    public func parseManifest(
        fileURL: URL,
        commonDir: URL,
        fileManager: FileManager = .default
    ) -> DiscoveredGameItem? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              let parsed = try? VDFParser.parse(text),
              let appState = parsed["AppState"] ?? parsed["appstate"],
              let appIDString = appState["appid"]?.stringValue,
              let appID = Int(appIDString),
              !Self.excludedToolAppIDs.contains(appID),
              let name = appState["name"]?.stringValue, !name.isEmpty,
              let installDir = appState["installdir"]?.stringValue, !installDir.isEmpty
        else { return nil }

        let installURL = commonDir.appendingPathComponent(installDir, isDirectory: true)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: installURL.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let stateFlags = Int(appState["StateFlags"]?.stringValue ?? "0") ?? 0
        let buildID = appState["buildid"]?.stringValue
        let targetBuildID = appState["TargetBuildID"]?.stringValue
        let hasValidTarget = targetBuildID.map { !$0.isEmpty && $0 != "0" } ?? false
        let updateRequired = ((stateFlags & 0x2) != 0) || (hasValidTarget && buildID != nil && targetBuildID != buildID)

        let detected = detectInstalledBuild(in: installURL, gameName: name, fileManager: fileManager)
        let platformSystem: PlatformSystem = detected.variant == .macOS ? .macOS : .windows
        let artworkHints = discoverLocalSteamArtworkHints(appID: appID, fileManager: fileManager)

        return DiscoveredGameItem(
            canonicalKey: "steam:\(appID)",
            title: name,
            source: .steam,
            platformSystem: platformSystem,
            steamAppID: appID,
            buildVariant: detected.variant,
            installOwner: .steam,
            installPath: installURL.path,
            executablePath: detected.executablePath,
            installedBuildID: buildID,
            updateRequired: updateRequired,
            romHash: nil,
            localArtworkHints: artworkHints
        )
    }

    public struct DetectedBuild: Sendable, Equatable {
        public let variant: BuildVariant
        public let executablePath: String?
    }

    /// Inspects a Steam game's install directory read-only to classify macOS `.app` vs Windows `.exe`
    /// and rank the best launch target (excluding redistributables, uninstallers, and crash handlers).
    public func detectInstalledBuild(
        in installURL: URL,
        gameName: String,
        fileManager: FileManager = .default
    ) -> DetectedBuild {
        // 1. Check for native macOS .app bundle at top level (or 1 level deep, e.g. bin/)
        if let appBundle = findMacAppBundle(in: installURL, gameName: gameName, fileManager: fileManager) {
            return DetectedBuild(variant: .macOS, executablePath: appBundle.path)
        }

        // 2. Otherwise inspect for Windows .exe binaries
        if let exe = findRankedWindowsExecutable(in: installURL, gameName: gameName, fileManager: fileManager) {
            return DetectedBuild(variant: .windows, executablePath: exe.path)
        }

        return DetectedBuild(variant: .windows, executablePath: nil)
    }

    private func findMacAppBundle(in root: URL, gameName: String, fileManager: FileManager) -> URL? {
        guard let topEntries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let topApps = topEntries.filter { $0.pathExtension.lowercased() == "app" }
        if let best = rankAppBundles(topApps, gameName: gameName) {
            return best
        }

        // Some macOS ports nest the .app one level deep (e.g. `osx/` or `bin/`)
        var nestedApps: [URL] = []
        for dir in topEntries where dir.pathExtension.isEmpty {
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if let children = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                nestedApps.append(contentsOf: children.filter { $0.pathExtension.lowercased() == "app" })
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

        var candidates: [(url: URL, depth: Int)] = []

        func collect(dir: URL, depth: Int) {
            guard depth <= 2 else { return }
            guard let entries = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for entry in entries {
                let nameLower = entry.lastPathComponent.lowercased()
                if entry.pathExtension.lowercased() == "exe" {
                    let stem = entry.deletingPathExtension().lastPathComponent.lowercased()
                    if !excludedPrefixes.contains(where: { stem.hasPrefix($0) || stem.contains("crashhandler") || stem.contains("uninstall") }) {
                        candidates.append((entry, depth))
                    }
                } else if depth < 2 {
                    var isDir: ObjCBool = false
                    if fileManager.fileExists(atPath: entry.path, isDirectory: &isDir),
                       isDir.boolValue,
                       !excludedDirs.contains(nameLower),
                       !nameLower.hasSuffix(".app") {
                        collect(dir: entry, depth: depth + 1)
                    }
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
        var score = (2 - depth) * 20

        if normalizedStem == normalizedGameName { score += 120 }
        else if !normalizedStem.isEmpty && (normalizedGameName.contains(normalizedStem) || normalizedStem.contains(normalizedGameName)) {
            score += 65
        }
        if lower.contains("launcher") { score -= 25 }
        if lower.contains("shipping") { score += 35 } // Unreal Engine *Win64-Shipping.exe
        if lower.contains("x64") || lower.contains("64") { score += 10 }
        if lower.contains("server") || lower.contains("dedicated") || lower.contains("editor") || lower.contains("tool") {
            score -= 60
        }
        return score
    }

    /// Looks up existing local Steam librarycache artwork files read-only (zero network calls).
    private func discoverLocalSteamArtworkHints(appID: Int, fileManager: FileManager) -> [ArtworkSlot: String] {
        let cacheDir = defaultSteamRoot
            .appendingPathComponent("appcache/librarycache", isDirectory: true)
        var hints: [ArtworkSlot: String] = [:]

        let slotCandidates: [(ArtworkSlot, [String])] = [
            (.cover, ["\(appID)/library_600x900.jpg", "\(appID)/library_capsule.jpg", "\(appID)_library_600x900.jpg", "\(appID)_header.jpg"]),
            (.hero, ["\(appID)/library_hero.jpg", "\(appID)_library_hero.jpg"]),
            (.logo, ["\(appID)/logo.png", "\(appID)_logo.png"]),
            (.icon, ["\(appID)/icon.jpg", "\(appID)_icon.jpg"]),
        ]

        for (slot, candidates) in slotCandidates {
            for rel in candidates {
                let candidateURL = cacheDir.appendingPathComponent(rel, isDirectory: false)
                if fileManager.fileExists(atPath: candidateURL.path) {
                    hints[slot] = candidateURL.path
                    break
                }
            }
        }
        return hints
    }

    private static func normalizeForMatching(_ text: String) -> String {
        text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}

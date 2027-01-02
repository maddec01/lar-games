import Foundation

/// Curated Ludusavi-compatible save manifest entry covering both filesystem paths and explicit
/// Windows Registry paths (which v1 flags as unsupported rather than silently ignoring).
public struct LudusaviManifestEntry: Codable, Sendable, Equatable {
    public let steamAppID: Int
    public let title: String
    public let windowsPaths: [String]
    public let macOSPaths: [String]
    public let registryPaths: [String]
    public let usesSteamCloud: Bool

    public init(
        steamAppID: Int,
        title: String,
        windowsPaths: [String] = [],
        macOSPaths: [String] = [],
        registryPaths: [String] = [],
        usesSteamCloud: Bool = false
    ) {
        self.steamAppID = steamAppID
        self.title = title
        self.windowsPaths = windowsPaths
        self.macOSPaths = macOSPaths
        self.registryPaths = registryPaths
        self.usesSteamCloud = usesSteamCloud
    }
}

public struct ResolvedSavePlan: Sendable, Equatable {
    public let gameID: String
    public let specs: [SavePathSpec]
    public let unsupportedRegistryPaths: [String]
    public let usesSteamCloud: Bool
    public let hasUnscopedSharedRoot: Bool

    public init(
        gameID: String,
        specs: [SavePathSpec],
        unsupportedRegistryPaths: [String] = [],
        usesSteamCloud: Bool = false
    ) {
        self.gameID = gameID
        self.specs = specs
        self.unsupportedRegistryPaths = unsupportedRegistryPaths
        self.usesSteamCloud = usesSteamCloud
        self.hasUnscopedSharedRoot = specs.contains { $0.isolation == .sharedDirectory && $0.globPatterns.isEmpty }
    }
}

/// Bundled + user-extensible Ludusavi filesystem manifest store (`docs/ARCHITECTURE.md` §7).
public struct LudusaviManifestStore: Sendable {
    public let entriesByAppID: [Int: LudusaviManifestEntry]

    public init(entries: [LudusaviManifestEntry]) {
        var map: [Int: LudusaviManifestEntry] = [:]
        for entry in entries {
            map[entry.steamAppID] = entry
        }
        self.entriesByAppID = map
    }

    public static func bundled(extraManifestURL: URL? = nil) -> LudusaviManifestStore {
        var entries = Self.curatedEntries
        if let extraManifestURL,
           let data = try? Data(contentsOf: extraManifestURL),
           let decoded = try? JSONDecoder().decode([LudusaviManifestEntry].self, from: data) {
            for item in decoded {
                entries.removeAll { $0.steamAppID == item.steamAppID }
                entries.append(item)
            }
        }
        return LudusaviManifestStore(entries: entries)
    }

    public func entry(forSteamAppID appID: Int?) -> LudusaviManifestEntry? {
        guard let appID else { return nil }
        return entriesByAppID[appID]
    }

    /// Expands Ludusavi placeholders (`<winAppData>`, `<winLocalAppData>`, `<winDocuments>`, `<home>`,
    /// `<game>`, `<xdgConfig>`) into canonical paths scoped to the game's isolated Wine prefix or macOS home.
    public func expandPaths(
        for game: GameRecord,
        installation: GameInstallation,
        paths: LarGamesPaths = .defaultLocal(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> (specs: [SavePathSpec], unsupportedRegistryPaths: [String], usesSteamCloud: Bool) {
        guard let entry = entry(forSteamAppID: game.steamAppID) else {
            return ([], [], false)
        }

        let templates: [String]
        let prefixPath: String?
        switch installation.buildVariant {
        case .windows:
            templates = entry.windowsPaths
            prefixPath = installation.winePrefixPath
                ?? paths.effectiveDefaultPrefixDirectory(forGameID: game.id).url.path
        case .macOS:
            templates = entry.macOSPaths
            prefixPath = nil
        case .rom:
            templates = []
            prefixPath = nil
        }

        let userRoot: String
        if let prefixPath {
            let steamUserDir = "\(prefixPath)/drive_c/users/steamuser"
            let macUserDir = "\(prefixPath)/drive_c/users/\(NSUserName())"
            if FileManager.default.fileExists(atPath: steamUserDir) {
                userRoot = steamUserDir
            } else if FileManager.default.fileExists(atPath: macUserDir) {
                userRoot = macUserDir
            } else {
                userRoot = steamUserDir
            }
        } else {
            userRoot = homeDirectory.path
        }
        let appData = prefixPath != nil
            ? "\(userRoot)/AppData/Roaming"
            : homeDirectory.appendingPathComponent("Library/Application Support").path
        let localAppData = prefixPath != nil
            ? "\(userRoot)/AppData/Local"
            : homeDirectory.appendingPathComponent("Library/Application Support").path
        let documents = prefixPath != nil
            ? "\(userRoot)/Documents"
            : homeDirectory.appendingPathComponent("Documents").path
        let xdgConfig = homeDirectory.appendingPathComponent(".config").path

        var specs: [SavePathSpec] = []
        for rawTemplate in templates {
            var expanded = rawTemplate
                .replacingOccurrences(of: "<winAppData>", with: appData)
                .replacingOccurrences(of: "<winLocalAppData>", with: localAppData)
                .replacingOccurrences(of: "<winDocuments>", with: documents)
                .replacingOccurrences(of: "<home>", with: userRoot)
                .replacingOccurrences(of: "<game>", with: installation.installPath)
                .replacingOccurrences(of: "<xdgConfig>", with: xdgConfig)
            expanded = URL(fileURLWithPath: expanded).standardizedFileURL.path
            specs.append(SavePathSpec(
                rootID: SaveRootIDGenerator.ludusaviRootID(variant: installation.buildVariant, template: rawTemplate),
                path: expanded,
                isolation: .gameScoped
            ))
        }

        let unsupportedRegistry = (installation.buildVariant == .windows) ? entry.registryPaths : []
        return (specs, unsupportedRegistry, entry.usesSteamCloud)
    }

    public static let curatedEntries: [LudusaviManifestEntry] = [
        LudusaviManifestEntry(
            steamAppID: 1245620,
            title: "ELDEN RING",
            windowsPaths: ["<winAppData>/EldenRing"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1145360,
            title: "Hades",
            windowsPaths: ["<winDocuments>/Saved Games/Hades"],
            macOSPaths: ["<home>/Library/Application Support/Supergiant Games/Hades"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 367520,
            title: "Hollow Knight",
            windowsPaths: ["<winLocalAppData>Low/Team Cherry/Hollow Knight"],
            macOSPaths: ["<home>/Library/Application Support/unity.Team Cherry.Hollow Knight"],
            registryPaths: ["HKEY_CURRENT_USER/Software/Team Cherry/Hollow Knight"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 504230,
            title: "Celeste",
            windowsPaths: ["<game>/Saves"],
            macOSPaths: ["<home>/Library/Application Support/Celeste/Saves"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 413150,
            title: "Stardew Valley",
            windowsPaths: ["<winAppData>/StardewValley/Saves"],
            macOSPaths: ["<xdgConfig>/StardewValley/Saves"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1091500,
            title: "Cyberpunk 2077",
            windowsPaths: ["<home>/Saved Games/CD Projekt Red/Cyberpunk 2077"],
            macOSPaths: ["<home>/Library/Application Support/CD Projekt Red/Cyberpunk 2077"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1086940,
            title: "Baldur's Gate 3",
            windowsPaths: ["<winLocalAppData>/Larian Studios/Baldur's Gate 3/PlayerProfiles"],
            macOSPaths: ["<home>/Documents/Larian Studios/Baldur's Gate 3/PlayerProfiles"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 2379780,
            title: "Balatro",
            windowsPaths: ["<winAppData>/Balatro"],
            macOSPaths: ["<home>/Library/Application Support/Balatro"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 646570,
            title: "Slay the Spire",
            windowsPaths: ["<game>/preferences", "<game>/saves"],
            macOSPaths: ["<game>/SlayTheSpire.app/Contents/Resources/preferences", "<game>/SlayTheSpire.app/Contents/Resources/saves"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 588650,
            title: "Dead Cells",
            windowsPaths: ["<game>/save"],
            macOSPaths: ["<game>/save", "<home>/Library/Application Support/Dead Cells/save"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 427520,
            title: "Factorio",
            windowsPaths: ["<winAppData>/Factorio/saves"],
            macOSPaths: ["<home>/Library/Application Support/factorio/saves"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 220,
            title: "Half-Life 2",
            windowsPaths: ["<game>/hl2/save"],
            macOSPaths: ["<game>/hl2/save"],
            registryPaths: ["HKEY_CURRENT_USER/Software/Valve/Source/hl2/Settings"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1145350,
            title: "Hades II",
            windowsPaths: ["<home>/Saved Games/Hades II"],
            macOSPaths: ["<home>/Library/Application Support/Supergiant Games/Hades II"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 632470,
            title: "Disco Elysium",
            windowsPaths: ["<winLocalAppData>Low/ZAUM Studio/Disco Elysium/SaveGames"],
            macOSPaths: [
                "<home>/Library/Application Support/ZAUM Studio/Disco Elysium/SaveGames",
                "<home>/Library/Application Support/com.zaumstudio.discoelysium/SaveGames",
            ],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1868140,
            title: "DAVE THE DIVER",
            windowsPaths: ["<winLocalAppData>Low/nexon/DAVE THE DIVER/SteamSData"],
            macOSPaths: [
                "<home>/Library/Application Support/com.nexon.dave/DAVE THE DIVER/SData",
                "<home>/Library/Application Support/nexon/DAVE THE DIVER/SData",
                "<home>/Library/Application Support/nexon/DAVE THE DIVER/SteamSData",
            ],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 553420,
            title: "TUNIC",
            windowsPaths: ["<winLocalAppData>Low/Andrew Shouldice/Secret Legend/SAVES"],
            macOSPaths: ["<home>/Library/Application Support/Andrew Shouldice/Secret Legend/SAVES"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 264710,
            title: "Subnautica",
            windowsPaths: [
                "<game>/SNAppData/SavedGames",
                "<winLocalAppData>Low/Unknown Worlds/Subnautica/Subnautica/SavedGames",
            ],
            macOSPaths: [
                "<game>/SNAppData/SavedGames",
                "<game>/Subnautica.app/SNAppData/SavedGames",
                "<home>/Library/Application Support/unity.Unknown Worlds.Subnautica/Subnautica/SavedGames",
            ],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 275850,
            title: "No Man's Sky",
            windowsPaths: ["<winAppData>/HelloGames/NMS"],
            macOSPaths: ["<home>/Library/Application Support/HelloGames/NMS"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1627720,
            title: "Lies of P",
            windowsPaths: ["<game>/LiesofP/Saved/SaveGames"],
            macOSPaths: [
                "<game>/LiesofP/Saved/SaveGames",
                "<home>/Library/Containers/com.neowiz.game.lop/Data/Library/Application Support/Neowiz/LiesofP/Saved/SaveGames",
            ],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 292030,
            title: "The Witcher 3: Wild Hunt",
            windowsPaths: ["<winDocuments>/The Witcher 3/gamesaves"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 814380,
            title: "Sekiro: Shadows Die Twice",
            windowsPaths: ["<winAppData>/Sekiro"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1593500,
            title: "God of War",
            windowsPaths: ["<home>/Saved Games/God of War"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 1687950,
            title: "Persona 5 Royal",
            windowsPaths: ["<winAppData>/SEGA/P5R/Steam"],
            usesSteamCloud: true
        ),
        LudusaviManifestEntry(
            steamAppID: 105600,
            title: "Terraria",
            windowsPaths: ["<winDocuments>/My Games/Terraria/Players", "<winDocuments>/My Games/Terraria/Worlds"],
            macOSPaths: ["<home>/Library/Application Support/Terraria/Players", "<home>/Library/Application Support/Terraria/Worlds"],
            usesSteamCloud: true
        ),
    ]
}

/// Combines runner-declared save specs, Ludusavi filesystem paths, and per-game custom save paths.
public struct SavePathResolver: Sendable {
    public let runnerRegistry: RunnerRegistry
    public let manifestStore: LudusaviManifestStore
    public let paths: LarGamesPaths
    public let homeDirectory: URL

    public init(
        runnerRegistry: RunnerRegistry,
        manifestStore: LudusaviManifestStore = .bundled(),
        paths: LarGamesPaths = .defaultLocal(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.runnerRegistry = runnerRegistry
        self.manifestStore = manifestStore
        self.paths = paths
        self.homeDirectory = homeDirectory
    }

    public func resolve(
        for game: GameRecord,
        installation: GameInstallation?,
        override: GameOverride?,
        profile: CompatibilityProfile? = nil,
        preferredSystemRunnerID: RunnerID? = nil
    ) async -> ResolvedSavePlan {
        var specs: [SavePathSpec] = []
        var seenPaths: Set<String> = []
        var seenIdentities: Set<FileSystemIdentity> = []
        var seenRootIDs: Set<String> = []
        var unsupportedRegistry: [String] = []
        var usesSteamCloud = false

        func pathsOverlap(_ a: String, _ b: String) -> Bool {
            if a == b { return true }
            let ap = a.hasSuffix("/") ? a : a + "/"
            let bp = b.hasSuffix("/") ? b : b + "/"
            return a.hasPrefix(bp) || b.hasPrefix(ap)
        }

        func isManagedSubpathConfined(_ path: String, isCustom: Bool) -> Bool {
            guard !isCustom else { return true }
            let managedContainers: [(container: URL, anchor: URL)] = [
                (paths.emulatorDataRootDirectory, paths.dataRoot),
                (paths.prefixesDirectory, paths.dataRoot),
                (paths.applicationSupportRoot.appendingPathComponent("Prefixes", isDirectory: true), paths.applicationSupportRoot),
            ]
            for (container, anchor) in managedContainers {
                let containerPath = container.standardizedFileURL.path
                let prefix = containerPath.hasSuffix("/") ? containerPath : containerPath + "/"
                if path == containerPath || path.hasPrefix(prefix) {
                    return (try? ConfigFileWriter.verifyContainedDirectory(
                        URL(fileURLWithPath: path, isDirectory: true),
                        inside: anchor
                    )) != nil
                }
            }
            return true
        }

        func appendUnique(_ spec: SavePathSpec) {
            let norm = URL(fileURLWithPath: spec.path).standardizedFileURL.path
            guard !norm.isEmpty else { return }
            guard isManagedSubpathConfined(norm, isCustom: spec.rootID.hasPrefix("custom-")) else {
                return
            }
            let canonical = DurableFileIO.resolveDeepestExistingPath(norm)
            let symlinkResolved = DurableFileIO.resolveSymlinkComponentsOnly(norm)
            let isNormMounted = DurableFileIO.isTargetVolumeMounted(forPath: norm)
            var dirIdentity: FileSystemIdentity?
            var st = stat()
            if Darwin.lstat(canonical, &st) == 0 {
                dirIdentity = FileSystemIdentity(dev: st.st_dev, ino: st.st_ino)
            }

            // If a duplicate alias matches an already-retained spec:
            // Preserve the alias's availability check path even when both direct path and symlink alias
            // are online at resolution time so a later offline transition still records `.unavailable`
            // (never `.empty`). If the incoming alias is already dangling/unmounted while the existing
            // entry looked mounted, also upgrade the primary `path` to the dangling alias.
            if seenPaths.contains(norm)
                || seenPaths.contains(canonical)
                || seenPaths.contains(symlinkResolved)
                || seenRootIDs.contains(spec.rootID)
                || (dirIdentity.map({ seenIdentities.contains($0) }) ?? false) {
                if let existingIdx = specs.firstIndex(where: { existing in
                    if existing.rootID == spec.rootID { return true }
                    let existingSymlinkResolved = existing.expectedResolvedPath
                        ?? DurableFileIO.resolveSymlinkComponentsOnly(existing.path)
                    if existingSymlinkResolved == symlinkResolved { return true }
                    let existingCanonical = DurableFileIO.resolveDeepestExistingPath(existing.path)
                    if existingCanonical == canonical { return true }
                    if let dirIdentity {
                        var est = stat()
                        if Darwin.lstat(existingCanonical, &est) == 0,
                           FileSystemIdentity(dev: est.st_dev, ino: est.st_ino) == dirIdentity {
                            return true
                        }
                    }
                    return false
                }) {
                    let prev = specs[existingIdx]
                    var aliases = prev.availabilityCheckPaths
                    let shouldUpgradePrimary = !isNormMounted
                        && DurableFileIO.isTargetVolumeMounted(forPath: prev.path)
                    if shouldUpgradePrimary {
                        if prev.path != norm && !aliases.contains(prev.path) {
                            aliases.append(prev.path)
                        }
                        aliases.removeAll { $0 == norm }
                        specs[existingIdx] = SavePathSpec(
                            rootID: prev.rootID,
                            path: norm,
                            isolation: prev.isolation,
                            globPatterns: prev.globPatterns,
                            note: prev.note,
                            expectedResolvedPath: prev.expectedResolvedPath ?? symlinkResolved,
                            availabilityCheckPaths: aliases
                        )
                    } else if norm != prev.path && !aliases.contains(norm) {
                        aliases.append(norm)
                        specs[existingIdx] = SavePathSpec(
                            rootID: prev.rootID,
                            path: prev.path,
                            isolation: prev.isolation,
                            globPatterns: prev.globPatterns,
                            note: prev.note,
                            expectedResolvedPath: prev.expectedResolvedPath ?? symlinkResolved,
                            availabilityCheckPaths: aliases
                        )
                    }
                }
                return
            }

            // Prevent overlapping nested `.gameScoped` roots (checking both existing canonical paths
            // and symlink-resolved targets so offline dangling links still suppress nested subdirs!).
            if spec.isolation == .gameScoped {
                if specs.contains(where: {
                    $0.isolation == .gameScoped && (
                        pathsOverlap(DurableFileIO.resolveDeepestExistingPath($0.path), canonical)
                            || pathsOverlap(DurableFileIO.resolveSymlinkComponentsOnly($0.path), symlinkResolved)
                    )
                }) {
                    return
                }
            }
            seenPaths.insert(norm)
            seenPaths.insert(canonical)
            seenPaths.insert(symlinkResolved)
            seenRootIDs.insert(spec.rootID)
            if let dirIdentity { seenIdentities.insert(dirIdentity) }
            // Keep `norm` on `SavePathSpec.path` for offline/dangling-link detection, and bind
            // `expectedResolvedPath` so `SaveVaultManager` verifies symlink targets for EVERY root
            // (Ludusavi, Wine, Emulator, Custom) and opens the symlink-free target directly!
            specs.append(SavePathSpec(
                rootID: spec.rootID,
                path: norm,
                isolation: spec.isolation,
                globPatterns: spec.globPatterns,
                note: spec.note,
                expectedResolvedPath: symlinkResolved,
                availabilityCheckPaths: []
            ))
        }

        if let installation {
            // Prefer specific Ludusavi paths BEFORE broad catch-all Wine prefix `drive_c/users` root!
            let ludusavi = manifestStore.expandPaths(
                for: game,
                installation: installation,
                paths: paths,
                homeDirectory: homeDirectory
            )
            for s in ludusavi.specs {
                appendUnique(s)
            }
            unsupportedRegistry = ludusavi.unsupportedRegistryPaths
            usesSteamCloud = ludusavi.usesSteamCloud

            if let runner = runnerRegistry.resolveRunner(
                for: game,
                installation: installation,
                override: override,
                profile: profile,
                preferredSystemRunnerID: preferredSystemRunnerID
            ),
            let runnerSpecs = try? await runner.savePathSpecs(for: game, installation: installation, override: override) {
                // Sort custom specs deterministically by symlink-resolved path so reordering case/symlink aliases
                // (e.g. `[SaveLeaf, saveleaf]` vs `[saveleaf, SaveLeaf]`) always retains the same canonical `rootID`!
                let nonCustom = runnerSpecs.filter { !$0.rootID.hasPrefix("custom-") }
                let custom = runnerSpecs
                    .filter { $0.rootID.hasPrefix("custom-") }
                    .sorted { DurableFileIO.resolveSymlinkComponentsOnly($0.path) < DurableFileIO.resolveSymlinkComponentsOnly($1.path) }
                for s in nonCustom + custom {
                    appendUnique(s)
                }
            }
        } else {
            // Even without a local installation, include any explicit custom save paths & registry notices,
            // sorted deterministically by symlink-resolved path so reordering aliases never changes the retained ID!
            let sortedCustom = (override?.customSavePaths ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { CustomSavePathExpander.expand($0) }
                .sorted { DurableFileIO.resolveSymlinkComponentsOnly($0) < DurableFileIO.resolveSymlinkComponentsOnly($1) }
            for expanded in sortedCustom {
                appendUnique(SavePathSpec(
                    rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded),
                    path: expanded,
                    isolation: .gameScoped
                ))
            }
            if let entry = manifestStore.entry(forSteamAppID: game.steamAppID) {
                unsupportedRegistry = entry.registryPaths
                usesSteamCloud = entry.usesSteamCloud
            }
        }

        return ResolvedSavePlan(
            gameID: game.id,
            specs: specs,
            unsupportedRegistryPaths: unsupportedRegistry,
            usesSteamCloud: usesSteamCloud
        )
    }
}

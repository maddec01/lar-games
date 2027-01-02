import CryptoKit
import Foundation

public enum GameSource: String, Codable, CaseIterable, Sendable {
    case steam
    case standalone
    case rom
}

public enum PreferredBuild: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto
    case macOS = "macos"
    case windows

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Automatic (Mac First)"
        case .macOS: return "Mac"
        case .windows: return "Windows"
        }
    }
}

public enum RunnerID: String, Codable, CaseIterable, Sendable, Identifiable {
    case nativeMacOS = "native-macos"
    case windowsProton = "windows-proton"
    case retroArch = "retroarch"
    case ares = "ares"
    case mesen = "mesen"
    case sameBoy = "sameboy"
    case mgba = "mgba"
    case melonDS = "melonds"
    case azahar = "azahar"
    case panda3ds = "panda3ds"
    case dolphin = "dolphin"
    case cemu = "cemu"
    case switchMetal = "switch-metal"
    case ryubing = "ryubing"
    case lichii = "lichii"
    case eglantine = "eglantine"
    case duckStation = "duckstation"
    case ppsspp = "ppsspp"
    case armsx2 = "armsx2"
    case playPS2 = "play-ps2"
    case rpcs3 = "rpcs3"
    case vita3k = "vita3k"
    case flycast = "flycast"
    case xemu = "xemu"

    public var id: String { rawValue }

    public var isEmulator: Bool {
        self != .nativeMacOS && self != .windowsProton
    }

    /// Managed directory identifier inside `Runtimes/<id>/`.
    public var managedRuntimeID: String? {
        switch self {
        case .nativeMacOS: return nil
        case .windowsProton: return "proton-arm64"
        default: return rawValue
        }
    }

    public var displayName: String {
        switch self {
        case .nativeMacOS: return "Native macOS"
        case .windowsProton: return "Windows Runtime"
        case .retroArch: return "RetroArch"
        case .ares: return "ares"
        case .mesen: return "Mesen"
        case .sameBoy: return "SameBoy"
        case .mgba: return "mGBA"
        case .melonDS: return "melonDS"
        case .azahar: return "Azahar"
        case .panda3ds: return "Panda3DS"
        case .dolphin: return "Dolphin"
        case .cemu: return "Cemu"
        case .switchMetal: return "MacGlantine"
        case .ryubing: return "Ryubing"
        case .lichii: return "Lichii"
        case .eglantine: return "Eglantine"
        case .duckStation: return "DuckStation"
        case .ppsspp: return "PPSSPP"
        case .armsx2: return "ARMSX2"
        case .playPS2: return "Play!"
        case .rpcs3: return "RPCS3"
        case .vita3k: return "Vita3K"
        case .flycast: return "Flycast"
        case .xemu: return "xemu"
        }
    }
}

/// Multi-slot artwork types supported per game.
public enum ArtworkSlot: String, Codable, CaseIterable, Sendable, Identifiable {
    case cover
    case hero
    case logo
    case icon

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cover: return "Cover"
        case .hero: return "Hero Backdrop"
        case .logo: return "Logo"
        case .icon: return "Icon"
        }
    }
}

/// User-selectable library shelf layout mode.
public enum GridAspectMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case nativeBoxShape = "native_box_shape"
    case uniformPoster = "uniform_poster"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .nativeBoxShape: return "Adaptive Shelf"
        case .uniformPoster: return "Uniform 2:3 Posters"
        }
    }

    public var subtitle: String {
        switch self {
        case .nativeBoxShape: return "Equal-height rows sized to each game's true box and cover artwork."
        case .uniformPoster: return "Consistent 2:3 vertical posters across every platform."
        }
    }
}

public extension PlatformSystem {
    /// Width / height ratio when `GridAspectMode.nativeBoxShape` is enabled.
    var nativeBoxAspectRatio: Double {
        switch self {
        case .nintendoSwitch, .nintendoSwitch2: return 0.62
        case .psp: return 0.59
        case .segaCD: return 0.64
        case .gameCube, .wii, .wiiU, .ps2, .xbox: return 0.71
        case .psVita, .wonderSwan: return 0.78
        case .atariLynx: return 0.82
        case .ps3: return 0.87
        case .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .n3ds, .psx, .saturn, .dreamcast, .pcEngine, .neoGeoPocket:
            return 1.0
        case .snes, .n64: return 1.38
        case .nes, .genesis, .sega32X, .masterSystem, .gameGear, .atari2600, .atari7800, .virtualBoy, .neoGeo, .arcade:
            return 0.72
        case .macOS, .windows, .other:
            return 2.0 / 3.0
        }
    }

    func cardAspectRatio(for mode: GridAspectMode) -> Double {
        switch mode {
        case .uniformPoster: return 2.0 / 3.0
        case .nativeBoxShape: return nativeBoxAspectRatio
        }
    }

    var shortBadge: String {
        switch self {
        case .macOS: return "MAC"
        case .windows: return "WIN"
        case .nintendoSwitch: return "NSW"
        case .nintendoSwitch2: return "SW2"
        case .wiiU: return "WIIU"
        case .wii: return "WII"
        case .gameCube: return "GC"
        case .n3ds: return "3DS"
        case .nds: return "NDS"
        case .n64: return "N64"
        case .snes: return "SNES"
        case .nes: return "NES"
        case .gameBoyAdvance: return "GBA"
        case .gameBoyColor: return "GBC"
        case .gameBoy: return "GB"
        case .virtualBoy: return "VB"
        case .ps3: return "PS3"
        case .ps2: return "PS2"
        case .psx: return "PS1"
        case .psVita: return "VITA"
        case .psp: return "PSP"
        case .xbox: return "XBOX"
        case .dreamcast: return "DC"
        case .saturn: return "SAT"
        case .genesis: return "GEN"
        case .segaCD: return "SCD"
        case .sega32X: return "32X"
        case .masterSystem: return "SMS"
        case .gameGear: return "GG"
        case .pcEngine: return "PCE"
        case .atari2600: return "2600"
        case .atari7800: return "7800"
        case .atariLynx: return "LYNX"
        case .neoGeo: return "NG"
        case .neoGeoPocket: return "NGP"
        case .wonderSwan: return "WS"
        case .arcade: return "ARC"
        case .other: return "SYS"
        }
    }
}

/// Deterministic RFC 4122 UUIDv5 generator so logical game sync IDs never collide across Macs.
public enum SyncIDGenerator: Sendable {
    // Fixed private namespace UUID for Lar Games canonical keys.
    private static let namespaceBytes: [UInt8] = [
        0x6B, 0xA7, 0xB8, 0x41, 0x9D, 0xAD, 0x41, 0xD1,
        0x80, 0xB4, 0x00, 0xC0, 0x4F, 0xD4, 0x30, 0xC8,
    ]

    public static func uuidV5(for canonicalKey: String) -> String {
        var data = Data(namespaceBytes)
        data.append(Data(canonicalKey.utf8))
        let digest = Insecure.SHA1.hash(data: data)
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        let uuid = uuid_t(
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )
        return UUID(uuid: uuid).uuidString.lowercased()
    }
}

public struct GameRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let syncID: String
    public let canonicalKey: String
    public var title: String
    public var source: GameSource
    public var platformSystem: PlatformSystem
    public var steamAppID: Int?
    public var supportedBuilds: [BuildVariant]
    public var isFavorite: Bool
    public var preferredBuild: PreferredBuild
    public var steamPlaytimeSeconds: Int?
    public var steamLastPlayedAt: Date?
    public var steamOwnerAccountID: String?
    public var steamPlaytimeSyncedAt: Date?
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int
    public var deviceID: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        syncID: String? = nil,
        canonicalKey: String,
        title: String,
        source: GameSource,
        platformSystem: PlatformSystem,
        steamAppID: Int? = nil,
        supportedBuilds: [BuildVariant] = [],
        isFavorite: Bool = false,
        preferredBuild: PreferredBuild = .auto,
        steamPlaytimeSeconds: Int? = nil,
        steamLastPlayedAt: Date? = nil,
        steamOwnerAccountID: String? = nil,
        steamPlaytimeSyncedAt: Date? = nil,
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1,
        deviceID: String = "local"
    ) {
        self.id = id
        self.syncID = syncID ?? SyncIDGenerator.uuidV5(for: canonicalKey)
        self.canonicalKey = canonicalKey
        self.title = title
        self.source = source
        self.platformSystem = platformSystem
        self.steamAppID = steamAppID
        self.supportedBuilds = supportedBuilds
        self.isFavorite = isFavorite
        self.preferredBuild = preferredBuild
        self.steamPlaytimeSeconds = steamPlaytimeSeconds
        self.steamLastPlayedAt = steamLastPlayedAt
        self.steamOwnerAccountID = steamOwnerAccountID
        self.steamPlaytimeSyncedAt = steamPlaytimeSyncedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
        self.deviceID = deviceID
    }
}

public struct GameInstallation: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let gameID: String
    public var buildVariant: BuildVariant
    public var installOwner: InstallOwner
    public var installPath: String
    public var executablePath: String?
    public var installedBuildID: String?
    public var updateRequired: Bool
    public var winePrefixPath: String?
    public var customExecutablePath: String?
    public var romHash: String?
    public var provisionalKey: String?
    public var lastVerifiedAt: Date?

    public init(
        id: String = UUID().uuidString.lowercased(),
        gameID: String,
        buildVariant: BuildVariant,
        installOwner: InstallOwner,
        installPath: String,
        executablePath: String? = nil,
        installedBuildID: String? = nil,
        updateRequired: Bool = false,
        winePrefixPath: String? = nil,
        customExecutablePath: String? = nil,
        romHash: String? = nil,
        provisionalKey: String? = nil,
        lastVerifiedAt: Date? = Date()
    ) {
        self.id = id
        self.gameID = gameID
        self.buildVariant = buildVariant
        self.installOwner = installOwner
        self.installPath = installPath
        self.executablePath = executablePath
        self.installedBuildID = installedBuildID
        self.updateRequired = updateRequired
        self.winePrefixPath = winePrefixPath
        self.customExecutablePath = customExecutablePath
        self.romHash = romHash
        self.provisionalKey = provisionalKey
        self.lastVerifiedAt = lastVerifiedAt
    }
}

public struct GameOverride: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let syncID: String
    public let gameID: String
    public var preferredBuild: PreferredBuild?
    public var runnerID: RunnerID?
    public var displayPolicy: DisplayPolicy?
    public var launchArgs: [String]
    public var envVars: [String: String]
    public var customSavePaths: [String]
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int
    public var deviceID: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        syncID: String = UUID().uuidString.lowercased(),
        gameID: String,
        preferredBuild: PreferredBuild? = nil,
        runnerID: RunnerID? = nil,
        displayPolicy: DisplayPolicy? = nil,
        launchArgs: [String] = [],
        envVars: [String: String] = [:],
        customSavePaths: [String] = [],
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1,
        deviceID: String = "local"
    ) {
        self.id = id
        self.syncID = syncID
        self.gameID = gameID
        self.preferredBuild = preferredBuild
        self.runnerID = runnerID
        self.displayPolicy = displayPolicy
        self.launchArgs = launchArgs
        self.envVars = envVars
        self.customSavePaths = customSavePaths
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
        self.deviceID = deviceID
    }
}

public struct GameArtworkRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let gameID: String
    public let slot: ArtworkSlot
    public var providerID: String
    public var sourceURL: String?
    public var localCachePath: String?
    public var isUserOverride: Bool
    public var width: Int?
    public var height: Int?
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        gameID: String,
        slot: ArtworkSlot,
        providerID: String,
        sourceURL: String? = nil,
        localCachePath: String? = nil,
        isUserOverride: Bool = false,
        width: Int? = nil,
        height: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.gameID = gameID
        self.slot = slot
        self.providerID = providerID
        self.sourceURL = sourceURL
        self.localCachePath = localCachePath
        self.isUserOverride = isUserOverride
        self.width = width
        self.height = height
        self.updatedAt = updatedAt
    }
}

public enum LaunchStrategyKind: String, Codable, Sendable {
    case childProcess = "child_process"
    case appBundle = "app_bundle"
    case steamHandoff = "steam_handoff"
    case winePrefix = "wine_prefix"
}

public enum PlaySessionStatus: String, Codable, Sendable {
    case launching
    case running
    case completed
    case interrupted
}

public struct PlaySessionRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let syncID: String
    public let gameID: String
    public var installationID: String?
    public var runnerID: RunnerID
    public var deviceID: String
    public var startedAt: Date
    public var endedAt: Date?
    public var sleepExcludedSeconds: Int
    public var durationSeconds: Int
    public var exitCode: Int?
    public var status: PlaySessionStatus
    public var launchStrategy: LaunchStrategyKind
    public var trackedPID: Int32?
    public var trackedPIDStartTime: Double?
    public var trackedBundleID: String?
    public var trackedExecutablePath: String?
    public var trackedWinePrefix: String?
    public var pinnedRuntimePath: String?
    public var protectedSaveRoots: [String]
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int

    public init(
        id: String = UUID().uuidString.lowercased(),
        syncID: String = UUID().uuidString.lowercased(),
        gameID: String,
        installationID: String? = nil,
        runnerID: RunnerID,
        deviceID: String = "local",
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        sleepExcludedSeconds: Int = 0,
        durationSeconds: Int = 0,
        exitCode: Int? = nil,
        status: PlaySessionStatus = .launching,
        launchStrategy: LaunchStrategyKind = .childProcess,
        trackedPID: Int32? = nil,
        trackedPIDStartTime: Double? = nil,
        trackedBundleID: String? = nil,
        trackedExecutablePath: String? = nil,
        trackedWinePrefix: String? = nil,
        pinnedRuntimePath: String? = nil,
        protectedSaveRoots: [String] = [],
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.syncID = syncID
        self.gameID = gameID
        self.installationID = installationID
        self.runnerID = runnerID
        self.deviceID = deviceID
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.sleepExcludedSeconds = sleepExcludedSeconds
        self.durationSeconds = durationSeconds
        self.exitCode = exitCode
        self.status = status
        self.launchStrategy = launchStrategy
        self.trackedPID = trackedPID
        self.trackedPIDStartTime = trackedPIDStartTime
        self.trackedBundleID = trackedBundleID
        self.trackedExecutablePath = trackedExecutablePath
        self.trackedWinePrefix = trackedWinePrefix
        self.pinnedRuntimePath = pinnedRuntimePath
        self.protectedSaveRoots = protectedSaveRoots
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }
}

public enum LibraryFolderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case steam
    case roms
    case standaloneApps = "standalone_apps"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .steam: return "Steam Library"
        case .roms: return "ROMs Folder"
        case .standaloneApps: return "macOS Games Folder"
        }
    }
}

public struct LibraryFolder: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var path: String
    public var kind: LibraryFolderKind
    public var systemHint: PlatformSystem?
    public var createdAt: Date

    /// Deterministic folder identity derived from kind + canonical path so removing and re-adding
    /// the same folder preserves identical provisional ROM keys without duplicating library rows.
    public static func deterministicID(kind: LibraryFolderKind, path: String) -> String {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return SyncIDGenerator.uuidV5(for: "folder:\(kind.rawValue):\(normalized)")
    }

    public init(
        id: String? = nil,
        path: String,
        kind: LibraryFolderKind,
        systemHint: PlatformSystem? = nil,
        createdAt: Date = Date()
    ) {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        self.id = id ?? Self.deterministicID(kind: kind, path: normalized)
        self.path = normalized
        self.kind = kind
        self.systemHint = systemHint
        self.createdAt = createdAt
    }
}

/// Aggregated read model for UI rendering (logical game + local installations + derived playtime + artwork + overrides).
public struct LibraryGame: Sendable, Equatable, Identifiable {
    public var id: String { game.id }
    public let game: GameRecord
    public let installations: [GameInstallation]
    public let override: GameOverride?
    public let artwork: [ArtworkSlot: GameArtworkRecord]
    public let totalPlaytimeSeconds: Int
    public let postSteamSyncPlaytimeSeconds: Int
    public let lastPlayedAt: Date?

    public init(
        game: GameRecord,
        installations: [GameInstallation] = [],
        override: GameOverride? = nil,
        artwork: [ArtworkSlot: GameArtworkRecord] = [:],
        totalPlaytimeSeconds: Int = 0,
        postSteamSyncPlaytimeSeconds: Int = 0,
        lastPlayedAt: Date? = nil
    ) {
        self.game = game
        self.installations = installations
        self.override = override
        self.artwork = artwork
        self.totalPlaytimeSeconds = totalPlaytimeSeconds
        self.postSteamSyncPlaytimeSeconds = postSteamSyncPlaytimeSeconds
        self.lastPlayedAt = lastPlayedAt
    }

    public var isInstalled: Bool {
        !installations.isEmpty
    }

    public var hasUpdateAvailable: Bool {
        installations.contains(where: \.updateRequired)
    }

    public var effectivePreferredBuild: PreferredBuild {
        override?.preferredBuild ?? game.preferredBuild
    }

    /// Selects the primary installation for a given build preference respecting dual-owner precedence
    /// (`steam` over `lar` for macOS builds; `lar` over `steam` for Windows builds).
    public func installation(for preference: PreferredBuild) -> GameInstallation? {
        guard !installations.isEmpty else { return nil }

        func pickBest(for variant: BuildVariant) -> GameInstallation? {
            let matching = installations.filter { $0.buildVariant == variant }
            guard !matching.isEmpty else { return nil }
            switch variant {
            case .macOS:
                return matching.first { $0.installOwner == .steam }
                    ?? matching.first { $0.installOwner == .lar }
                    ?? matching.first
            case .windows:
                return matching.first { $0.installOwner == .lar }
                    ?? matching.first { $0.installOwner == .steam }
                    ?? matching.first
            case .rom:
                return matching.first
            }
        }

        switch preference {
        case .macOS:
            return pickBest(for: .macOS) ?? pickBest(for: .windows) ?? pickBest(for: .rom)
        case .windows:
            return pickBest(for: .windows) ?? pickBest(for: .macOS) ?? pickBest(for: .rom)
        case .auto:
            return pickBest(for: .macOS) ?? pickBest(for: .windows) ?? pickBest(for: .rom)
        }
    }

    public var primaryInstallation: GameInstallation? {
        installation(for: effectivePreferredBuild)
    }

    public var combinedPlaytimeSeconds: Int {
        guard let steamSeconds = game.steamPlaytimeSeconds else {
            return totalPlaytimeSeconds
        }
        return max(totalPlaytimeSeconds, steamSeconds + postSteamSyncPlaytimeSeconds)
    }

    /// Strict Steam account isolation predicate for Steam Library views, sidebar counts,
    /// keyboard/controller navigation, and Couch Mode:
    /// installed Steam titles are always visible; uninstalled Steam titles require an active
    /// signed-in Steam session AND an exact `steamOwnerAccountID` match (never exposing ownerless
    /// preserved rows from a prior account).
    public func isVisibleInSteamLibrary(activeSteamID64: String, isSteamConnected: Bool) -> Bool {
        guard game.source == .steam else { return false }
        if isInstalled { return true }
        let activeSteam = activeSteamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSteamConnected && !activeSteam.isEmpty else { return false }
        guard let owner = game.steamOwnerAccountID, !owner.isEmpty else { return false }
        return owner == activeSteam
    }

    /// General visibility predicate for cross-source views (e.g. Couch Mode empty-selection fallback):
    /// non-Steam games are always visible; Steam games enforce `isVisibleInSteamLibrary`.
    public func isVisibleForActiveSteamAccount(activeSteamID64: String, isSteamConnected: Bool) -> Bool {
        guard game.source == .steam else { return true }
        return isVisibleInSteamLibrary(activeSteamID64: activeSteamID64, isSteamConnected: isSteamConnected)
    }

    public static func visibleSteamGames(
        in games: [LibraryGame],
        activeSteamID64: String,
        isSteamConnected: Bool
    ) -> [LibraryGame] {
        games.filter { $0.isVisibleInSteamLibrary(activeSteamID64: activeSteamID64, isSteamConnected: isSteamConnected) }
    }

    /// Account-scoped base library list used by ALL browsing shelves (`All Games`, `Favorites`,
    /// `Recently Played`, `Platforms`, `Home`, `Systems`, and `Couch Mode`) so uninstalled Steam
    /// rows preserved from a prior account never leak across account switches.
    public static func visibleLibraryGames(
        in games: [LibraryGame],
        activeSteamID64: String,
        isSteamConnected: Bool
    ) -> [LibraryGame] {
        games.filter {
            $0.isVisibleForActiveSteamAccount(activeSteamID64: activeSteamID64, isSteamConnected: isSteamConnected)
        }
    }
}

// MARK: - Unified Achievements Models

public enum AchievementProvider: String, Codable, CaseIterable, Sendable, Identifiable {
    case steam
    case retroAchievements = "retroachievements"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .steam: return "Steam"
        case .retroAchievements: return "RetroAchievements"
        }
    }
}

public struct AchievementRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let syncID: String
    public let gameID: String
    public let provider: AchievementProvider
    public let accountID: String
    public let externalID: String
    public var title: String
    public var description: String?
    public var iconURL: String?
    public var points: Int
    public var unlockedAt: Date?
    public var hardcoreUnlockedAt: Date?
    public var updatedAt: Date
    public var deletedAt: Date?
    public var revision: Int
    public var deviceID: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        syncID: String? = nil,
        gameSyncID: String? = nil,
        gameID: String,
        provider: AchievementProvider,
        accountID: String,
        externalID: String,
        title: String,
        description: String? = nil,
        iconURL: String? = nil,
        points: Int = 0,
        unlockedAt: Date? = nil,
        hardcoreUnlockedAt: Date? = nil,
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1,
        deviceID: String = "local"
    ) {
        self.id = id
        let stableGameKey = gameSyncID ?? gameID
        self.syncID = syncID ?? SyncIDGenerator.uuidV5(for: "ach:\(stableGameKey):\(provider.rawValue):\(accountID):\(externalID)")
        self.gameID = gameID
        self.provider = provider
        self.accountID = accountID
        self.externalID = externalID
        self.title = title
        self.description = description
        self.iconURL = iconURL
        self.points = points
        self.unlockedAt = unlockedAt
        self.hardcoreUnlockedAt = hardcoreUnlockedAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
        self.deviceID = deviceID
    }

    public var isUnlocked: Bool {
        unlockedAt != nil || hardcoreUnlockedAt != nil
    }

    public var isHardcoreUnlocked: Bool {
        hardcoreUnlockedAt != nil
    }

    public var latestUnlockDate: Date? {
        switch (unlockedAt, hardcoreUnlockedAt) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}

public struct AchievementSummary: Sendable, Equatable {
    public let unlockedCount: Int
    public let hardcoreCount: Int
    public let totalCount: Int
    public let earnedPoints: Int
    public let totalPoints: Int

    public init(unlockedCount: Int, hardcoreCount: Int, totalCount: Int, earnedPoints: Int, totalPoints: Int) {
        self.unlockedCount = unlockedCount
        self.hardcoreCount = hardcoreCount
        self.totalCount = totalCount
        self.earnedPoints = earnedPoints
        self.totalPoints = totalPoints
    }

    public var completionFraction: Double {
        guard totalCount > 0 else { return 0 }
        return Double(unlockedCount) / Double(totalCount)
    }
}

public struct AchievementKPIs: Sendable, Equatable {
    public let totalTracked: Int
    public let unlockedCount: Int
    public let hardcoreCount: Int
    public let earnedPoints: Int

    public init(totalTracked: Int = 0, unlockedCount: Int = 0, hardcoreCount: Int = 0, earnedPoints: Int = 0) {
        self.totalTracked = totalTracked
        self.unlockedCount = unlockedCount
        self.hardcoreCount = hardcoreCount
        self.earnedPoints = earnedPoints
    }
}

public struct UnifiedAchievementFeedItem: Sendable, Equatable, Identifiable {
    public var id: String { achievement.id }
    public let achievement: AchievementRecord
    public let gameTitle: String
    public let platformSystem: PlatformSystem

    public init(achievement: AchievementRecord, gameTitle: String, platformSystem: PlatformSystem) {
        self.achievement = achievement
        self.gameTitle = gameTitle
        self.platformSystem = platformSystem
    }
}

// MARK: - Safe Unified Save Vault Models

public enum SaveSnapshotTrigger: String, Codable, Sendable, CaseIterable {
    case postExit = "post_exit"
    case manual
    case preRestore = "pre_restore"
    case undo

    public var displayName: String {
        switch self {
        case .postExit: return "After Exit"
        case .manual: return "Manual"
        case .preRestore: return "Before Restore"
        case .undo: return "Undo Backup"
        }
    }
}

public enum SaveRootStatus: String, Codable, Sendable {
    case captured
    case unavailable
    case empty
}

public struct SaveManifestFileEntry: Codable, Sendable, Equatable {
    public let rootID: String
    public let relativePath: String
    public let blobSHA256: String
    public let byteSize: Int64
    public let modifiedAt: Double
    public let posixPermissions: UInt16?
    /// When stored inside `SaveUndoWriteSet.overwrittenPaths`, records the SHA-256 that the restore
    /// wrote to disk so Undo can detect if the user modified the file after restoring.
    public let restoredSHA256: String?

    public init(
        rootID: String,
        relativePath: String,
        blobSHA256: String,
        byteSize: Int64,
        modifiedAt: Double,
        posixPermissions: UInt16? = nil,
        restoredSHA256: String? = nil
    ) {
        self.rootID = rootID
        self.relativePath = relativePath
        self.blobSHA256 = blobSHA256
        self.byteSize = byteSize
        self.modifiedAt = modifiedAt
        self.posixPermissions = posixPermissions
        self.restoredSHA256 = restoredSHA256
    }
}

public struct SaveManifestRootEntry: Codable, Sendable, Equatable {
    public let rootID: String
    public let canonicalPath: String
    public let isolation: SaveIsolationMode
    public let status: SaveRootStatus
    public let fileCount: Int
    public let totalBytes: Int64
    public let globPatterns: [String]

    public init(
        rootID: String,
        canonicalPath: String,
        isolation: SaveIsolationMode,
        status: SaveRootStatus,
        fileCount: Int,
        totalBytes: Int64,
        globPatterns: [String] = []
    ) {
        self.rootID = rootID
        self.canonicalPath = canonicalPath
        self.isolation = isolation
        self.status = status
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.globPatterns = globPatterns
    }
}

public struct SaveCreatedFileRecord: Codable, Sendable, Equatable {
    public let rootID: String
    public let relativePath: String
    public let restoredSHA256: String

    public init(rootID: String, relativePath: String, restoredSHA256: String) {
        self.rootID = rootID
        self.relativePath = relativePath
        self.restoredSHA256 = restoredSHA256
    }
}

public struct SaveUndoRootInfo: Codable, Sendable, Equatable {
    public let rootID: String
    public let canonicalPath: String
    public let volumeUUID: String?
    public let rootInode: UInt64?
    public let isolation: SaveIsolationMode
    public let hadPreExistingFiles: Bool

    public init(
        rootID: String,
        canonicalPath: String,
        volumeUUID: String? = nil,
        rootInode: UInt64? = nil,
        isolation: SaveIsolationMode,
        hadPreExistingFiles: Bool
    ) {
        self.rootID = rootID
        self.canonicalPath = canonicalPath
        self.volumeUUID = volumeUUID
        self.rootInode = rootInode
        self.isolation = isolation
        self.hadPreExistingFiles = hadPreExistingFiles
    }
}

/// Exact inverse write-set persisted in `preRestore` snapshots & local recovery manifests
/// so one-click Undo Restore never overwrites unrelated files in `.sharedDirectory` containers
/// and always removes newly created files even when a shared root was empty before restore.
public struct SaveUndoWriteSet: Codable, Sendable, Equatable {
    public let sourceRestoreID: String
    public let restoredFromSnapshotID: String
    public let roots: [SaveUndoRootInfo]
    public let overwrittenPaths: [SaveManifestFileEntry]
    public let prunedPaths: [SaveManifestFileEntry]
    public let createdPaths: [SaveCreatedFileRecord]

    public init(
        sourceRestoreID: String,
        restoredFromSnapshotID: String,
        roots: [SaveUndoRootInfo],
        overwrittenPaths: [SaveManifestFileEntry],
        prunedPaths: [SaveManifestFileEntry],
        createdPaths: [SaveCreatedFileRecord]
    ) {
        self.sourceRestoreID = sourceRestoreID
        self.restoredFromSnapshotID = restoredFromSnapshotID
        self.roots = roots
        self.overwrittenPaths = overwrittenPaths
        self.prunedPaths = prunedPaths
        self.createdPaths = createdPaths
    }
}

public struct SaveSnapshotManifest: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let gameID: String
    public let createdAt: Date
    public let trigger: SaveSnapshotTrigger
    public let roots: [SaveManifestRootEntry]
    public let files: [SaveManifestFileEntry]
    public let unsupportedRegistryPaths: [String]
    public let usesSteamCloud: Bool
    public let undoWriteSet: SaveUndoWriteSet?
    /// For `.undo` snapshots: records the `sourceRestoreID` that was durably consumed by this Undo.
    public let undidRestoreID: String?

    public init(
        schemaVersion: Int = 1,
        gameID: String,
        createdAt: Date = Date(),
        trigger: SaveSnapshotTrigger,
        roots: [SaveManifestRootEntry],
        files: [SaveManifestFileEntry],
        unsupportedRegistryPaths: [String] = [],
        usesSteamCloud: Bool = false,
        undoWriteSet: SaveUndoWriteSet? = nil,
        undidRestoreID: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.gameID = gameID
        self.createdAt = createdAt
        self.trigger = trigger
        self.roots = roots
        self.files = files
        self.unsupportedRegistryPaths = unsupportedRegistryPaths
        self.usesSteamCloud = usesSteamCloud
        self.undoWriteSet = undoWriteSet
        self.undidRestoreID = undidRestoreID
    }
}

public struct SaveSnapshotRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let syncID: String
    public let gameID: String
    public let deviceID: String
    public let createdAt: Date
    public let trigger: SaveSnapshotTrigger
    public let contentHash: String
    public let fileCount: Int
    public let totalBytes: Int64
    public let manifestJSON: String
    public let note: String?
    public let updatedAt: Date
    public let deletedAt: Date?
    public let revision: Int

    public init(
        id: String = UUID().uuidString.lowercased(),
        syncID: String = UUID().uuidString.lowercased(),
        gameID: String,
        deviceID: String = "local",
        createdAt: Date = Date(),
        trigger: SaveSnapshotTrigger,
        contentHash: String,
        fileCount: Int,
        totalBytes: Int64,
        manifestJSON: String,
        note: String? = nil,
        updatedAt: Date = Date(),
        deletedAt: Date? = nil,
        revision: Int = 1
    ) {
        self.id = id
        self.syncID = syncID
        self.gameID = gameID
        self.deviceID = deviceID
        self.createdAt = createdAt
        self.trigger = trigger
        self.contentHash = contentHash
        self.fileCount = fileCount
        self.totalBytes = totalBytes
        self.manifestJSON = manifestJSON
        self.note = note
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
        self.revision = revision
    }

    public var decodedManifest: SaveSnapshotManifest? {
        guard let data = manifestJSON.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SaveSnapshotManifest.self, from: data)
    }
}

public struct SaveSnapshotCountSummary: Sendable, Equatable {
    public let count: Int
    public let latestAt: Date?

    public init(count: Int, latestAt: Date?) {
        self.count = count
        self.latestAt = latestAt
    }
}

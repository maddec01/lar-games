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
        case .auto: return "Automatic (Mac native first)"
        case .macOS: return "macOS Native"
        case .windows: return "Windows (ARM64 Runtime)"
        }
    }
}

public enum RunnerID: String, Codable, CaseIterable, Sendable, Identifiable {
    case nativeMacOS = "native-macos"
    case windowsProton = "windows-proton"
    case retroArch = "retroarch"
    case ppsspp = "ppsspp"
    case dolphin = "dolphin"
    case switchMetal = "switch-metal"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nativeMacOS: return "Native macOS"
        case .windowsProton: return "Windows Proton / FEX"
        case .retroArch: return "RetroArch"
        case .ppsspp: return "PPSSPP"
        case .dolphin: return "Dolphin"
        case .switchMetal: return "Switch Emulator"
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

/// User-selectable library grid card aspect ratio mode.
public enum GridAspectMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case uniformPoster = "uniform_poster"
    case nativeBoxShape = "native_box_shape"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .uniformPoster: return "Uniform 2:3 Posters"
        case .nativeBoxShape: return "Native Box Shapes"
        }
    }

    public var subtitle: String {
        switch self {
        case .uniformPoster: return "Consistent 2:3 vertical posters across every platform."
        case .nativeBoxShape: return "Tall Switch/DVD/PSP cases, square GB/PS1 boxes, wide SNES/N64 covers."
        }
    }
}

public extension PlatformSystem {
    /// Width / height ratio when `GridAspectMode.nativeBoxShape` is enabled.
    var nativeBoxAspectRatio: Double {
        switch self {
        case .nintendoSwitch: return 0.62
        case .psp: return 0.59
        case .gameCube, .wii: return 0.71
        case .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .n3ds, .psx, .saturn, .dreamcast, .pcEngine, .neoGeoPocket:
            return 1.0
        case .snes, .n64: return 1.38
        case .nes, .genesis, .masterSystem, .gameGear, .atari2600, .neoGeo, .arcade:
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
        case .psp: return "PSP"
        case .gameBoy: return "GB"
        case .gameBoyColor: return "GBC"
        case .gameBoyAdvance: return "GBA"
        case .gameCube: return "GC"
        case .wii: return "WII"
        case .snes: return "SNES"
        case .nes: return "NES"
        case .n64: return "N64"
        case .nds: return "NDS"
        case .n3ds: return "3DS"
        case .psx: return "PS1"
        case .saturn: return "SAT"
        case .dreamcast: return "DC"
        case .genesis: return "GEN"
        case .masterSystem: return "SMS"
        case .gameGear: return "GG"
        case .pcEngine: return "PCE"
        case .atari2600: return "2600"
        case .neoGeo: return "NG"
        case .neoGeoPocket: return "NGP"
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
    public let lastPlayedAt: Date?

    public init(
        game: GameRecord,
        installations: [GameInstallation] = [],
        override: GameOverride? = nil,
        artwork: [ArtworkSlot: GameArtworkRecord] = [:],
        totalPlaytimeSeconds: Int = 0,
        lastPlayedAt: Date? = nil
    ) {
        self.game = game
        self.installations = installations
        self.override = override
        self.artwork = artwork
        self.totalPlaytimeSeconds = totalPlaytimeSeconds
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
        totalPlaytimeSeconds + (game.steamPlaytimeSeconds ?? 0)
    }
}

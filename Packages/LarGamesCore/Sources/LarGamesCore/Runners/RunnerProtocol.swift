import Foundation

/// Isolation classification for save roots (shared by PR 4 Runner declarations and PR 5 Save Vault).
public enum SaveIsolationMode: String, Codable, Sendable, Equatable {
    case gameScoped = "game_scoped"
    case sharedDirectory = "shared_directory"
}

/// Logical save root declared by a runner or per-game override.
public struct SavePathSpec: Codable, Sendable, Equatable, Identifiable {
    public var id: String { rootID }
    public let rootID: String
    public let path: String
    public let isolation: SaveIsolationMode
    public let globPatterns: [String]
    public let note: String?
    /// Symlink-resolved target bound when `SavePathResolver` created this plan.
    /// Verified pre-flight on snapshot, restore, and undo so retargeting ANY symlink (Ludusavi,
    /// Wine, Emulator, or Custom) after plan resolution is rejected before opening or writing.
    public let expectedResolvedPath: String?
    /// Deduplicated alias paths (such as symlink aliases pointing to the same target) whose
    /// mount/dangling-link availability must also hold so offline targets record `.unavailable`.
    public let availabilityCheckPaths: [String]

    public init(
        rootID: String,
        path: String,
        isolation: SaveIsolationMode,
        globPatterns: [String] = [],
        note: String? = nil,
        expectedResolvedPath: String? = nil,
        availabilityCheckPaths: [String] = []
    ) {
        self.rootID = rootID
        self.path = path
        self.isolation = isolation
        self.globPatterns = globPatterns
        self.note = note
        self.expectedResolvedPath = expectedResolvedPath
        self.availabilityCheckPaths = availabilityCheckPaths
    }

    private enum CodingKeys: String, CodingKey {
        case rootID, path, isolation, globPatterns, note, expectedResolvedPath, availabilityCheckPaths
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.rootID = try c.decode(String.self, forKey: .rootID)
        self.path = try c.decode(String.self, forKey: .path)
        self.isolation = try c.decode(SaveIsolationMode.self, forKey: .isolation)
        self.globPatterns = try c.decodeIfPresent([String].self, forKey: .globPatterns) ?? []
        self.note = try c.decodeIfPresent(String.self, forKey: .note)
        self.expectedResolvedPath = try c.decodeIfPresent(String.self, forKey: .expectedResolvedPath)
        self.availabilityCheckPaths = try c.decodeIfPresent([String].self, forKey: .availabilityCheckPaths) ?? []
    }
}

public enum RuntimeSource: String, Codable, Sendable, Equatable {
    case managed
    case externalProtium = "external_protium"
    case systemApplication = "system_application"
    case builtin
}

public enum RuntimeStatus: Sendable, Equatable {
    case ready(version: String, path: String, source: RuntimeSource, isCodeSignVerified: Bool = false)
    case missing(guidance: String)
    case invalidSignature(detail: String)
    case unsupportedHost(reason: String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var resolvedPath: String? {
        if case let .ready(_, path, _, _) = self { return path }
        return nil
    }

    public var isCodeSignVerified: Bool {
        if case let .ready(_, _, _, verified) = self { return verified }
        return false
    }
}

/// In-memory credential handoff for runners supporting RetroAchievements (never persisted to SQLite or user configs).
public struct RunnerCredentialHandoff: Sendable, Equatable {
    public let retroAchievementsUsername: String?
    public let retroAchievementsToken: String?
    public let retroAchievementsHardcore: Bool

    public init(
        retroAchievementsUsername: String? = nil,
        retroAchievementsToken: String? = nil,
        retroAchievementsHardcore: Bool = false
    ) {
        self.retroAchievementsUsername = retroAchievementsUsername
        self.retroAchievementsToken = retroAchievementsToken
        self.retroAchievementsHardcore = retroAchievementsHardcore
    }
}

public struct InstallRequest: Sendable, Equatable {
    public let game: GameRecord
    public let preferredBuild: BuildVariant
    public let preferLarManagedDepot: Bool

    public init(game: GameRecord, preferredBuild: BuildVariant, preferLarManagedDepot: Bool = false) {
        self.game = game
        self.preferredBuild = preferredBuild
        self.preferLarManagedDepot = preferLarManagedDepot
    }
}

public struct InstallProgress: Sendable, Equatable {
    public let fractionCompleted: Double?
    public let message: String
    public let terminalLine: String?

    public init(fractionCompleted: Double? = nil, message: String, terminalLine: String? = nil) {
        self.fractionCompleted = fractionCompleted
        self.message = message
        self.terminalLine = terminalLine
    }
}

public enum InstallOutcome: Sendable, Equatable {
    case installed(GameInstallation)
    case handedOffToSteam(appID: Int)
    case cancelled
}

public enum CompletionStrategy: Sendable, Equatable {
    case childProcess
    case appBundle(bundleIdentifier: String?, appURL: URL?)
    case steamHandoff(appID: Int, expectedBundleID: String?)
    case winePrefix(wineserverPath: String, prefixPath: String)

    public var strategyKind: LaunchStrategyKind {
        switch self {
        case .childProcess: return .childProcess
        case .appBundle: return .appBundle
        case .steamHandoff: return .steamHandoff
        case .winePrefix: return .winePrefix
        }
    }
}

public enum LaunchAction: Sendable, Equatable {
    case spawnProcess(executableURL: URL, arguments: [String], workingDirectory: URL?, environment: [String: String])
    case openURL(URL)
    case openApplication(bundleURL: URL, arguments: [String], environment: [String: String])
}

/// Complete, pure launch specification returned by `GameRunner.prepareLaunch` before touching OS processes.
public struct LaunchPlan: Sendable, Equatable {
    public let sessionID: String
    public let gameID: String
    public let installationID: String
    public let runnerID: RunnerID
    public let action: LaunchAction
    public let completionStrategy: CompletionStrategy
    public let requestedDisplayPolicy: DisplayPolicy
    public let effectiveDisplayPolicy: DisplayPolicy
    public let displayPolicySupport: DisplayPolicySupport
    public let displayPolicyNote: String?
    public let pinnedRuntimePath: String?
    public let ephemeralSessionDirectory: URL?
    public let protectedSaveRoots: [String]
    public let winePrefixPath: String?
    public let trackedExecutablePath: String?
    public let trackedBundleID: String?
    public let candidateExecutables: [String]

    public var requiresExecutableSelection: Bool {
        candidateExecutables.count > 1 && trackedExecutablePath == nil
    }

    public init(
        sessionID: String = UUID().uuidString.lowercased(),
        gameID: String,
        installationID: String,
        runnerID: RunnerID,
        action: LaunchAction,
        completionStrategy: CompletionStrategy,
        requestedDisplayPolicy: DisplayPolicy,
        effectiveDisplayPolicy: DisplayPolicy,
        displayPolicySupport: DisplayPolicySupport,
        displayPolicyNote: String? = nil,
        pinnedRuntimePath: String? = nil,
        ephemeralSessionDirectory: URL? = nil,
        protectedSaveRoots: [String] = [],
        winePrefixPath: String? = nil,
        trackedExecutablePath: String? = nil,
        trackedBundleID: String? = nil,
        candidateExecutables: [String] = []
    ) {
        self.sessionID = sessionID
        self.gameID = gameID
        self.installationID = installationID
        self.runnerID = runnerID
        self.action = action
        self.completionStrategy = completionStrategy
        self.requestedDisplayPolicy = requestedDisplayPolicy
        self.effectiveDisplayPolicy = effectiveDisplayPolicy
        self.displayPolicySupport = displayPolicySupport
        self.displayPolicyNote = displayPolicyNote
        self.pinnedRuntimePath = pinnedRuntimePath
        self.ephemeralSessionDirectory = ephemeralSessionDirectory
        self.protectedSaveRoots = protectedSaveRoots
        self.winePrefixPath = winePrefixPath
        self.trackedExecutablePath = trackedExecutablePath
        self.trackedBundleID = trackedBundleID
        self.candidateExecutables = candidateExecutables
    }
}

public enum RunnerError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedHost(String)
    case runtimeUnavailable(String)
    case missingExecutable(String)
    case ambiguousExecutable([String])
    case invalidEnvironmentOverride(key: String, reason: String)
    case installationNotSupported(String)
    case gameAlreadyRunning(gameID: String)
    case saveContainerLocked(path: String)
    case saveRecoveryPaused(String)
    case prefixIsolationFailed(String)
    case configPreparationFailed(String)
    case launchFailed(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedHost(msg): return msg
        case let .runtimeUnavailable(msg): return msg
        case let .missingExecutable(msg): return msg
        case .ambiguousExecutable:
            return "Multiple executables were found. Choose which file starts the game."
        case let .invalidEnvironmentOverride(key, reason):
            return "The environment variable '\(key)' isn't allowed: \(reason)"
        case let .installationNotSupported(msg): return msg
        case .gameAlreadyRunning:
            return "This game is already running or launching."
        case .saveContainerLocked:
            return "Another running game is using the same save folder. Quit it, then try again."
        case let .saveRecoveryPaused(msg): return msg
        case .prefixIsolationFailed:
            return "Couldn't prepare this Windows game to launch."
        case .configPreparationFailed:
            return "Couldn't prepare this game's launch configuration."
        case let .launchFailed(msg):
            return "Couldn't launch the game: \(msg)"
        case let .installFailed(msg):
            return msg
        }
    }
}

/// Core runner protocol (`docs/ARCHITECTURE.md` §3).
public protocol GameRunner: Sendable {
    var id: RunnerID { get }
    var displayName: String { get }
    var supportedSystems: Set<PlatformSystem> { get }

    func runtimeStatus() async -> RuntimeStatus
    func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport
    func install(
        request: InstallRequest,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome
    func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan
    func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec]
}

import Foundation

/// App-level settings that influence how individual runtimes and emulators are configured
/// when installed, updated, or when the user changes preferences in Settings.
public struct AppRuntimeSettings: Sendable, Equatable {
    public let paths: LarGamesPaths
    public let globalDisplayPolicy: DisplayPolicy
    public let screenMetrics: DisplayScreenMetrics
    public let windowControlEnabled: Bool
    public let retroAchievementsHardcore: Bool

    public init(
        paths: LarGamesPaths = .defaultLocal(),
        globalDisplayPolicy: DisplayPolicy = .fullscreenWithMenuBar,
        screenMetrics: DisplayScreenMetrics = .defaultMacDisplay,
        windowControlEnabled: Bool = false,
        retroAchievementsHardcore: Bool = false
    ) {
        self.paths = paths
        self.globalDisplayPolicy = globalDisplayPolicy
        self.screenMetrics = screenMetrics
        self.windowControlEnabled = windowControlEnabled
        self.retroAchievementsHardcore = retroAchievementsHardcore
    }

    /// Monotonic schema version bumped whenever configurator output changes so existing
    /// configured runtimes are automatically flagged as needing reconfiguration.
    public static let configuratorSchemaVersion = 2

    /// Stable fingerprint of the settings that affect persistent on-disk runtime configuration files.
    /// Excludes per-session-only toggles (like `retroAchievementsHardcore`, which is only injected
    /// into ephemeral `RunTmp/` configs at launch) so unrelated emulators aren't rewritten unnecessarily.
    public var configurationSignature: String {
        [
            "v\(Self.configuratorSchemaVersion)",
            paths.dataRoot.standardizedFileURL.path,
            globalDisplayPolicy.rawValue,
            windowControlEnabled ? "wc1" : "wc0",
        ].joined(separator: "|")
    }
}

/// How cleanly a runtime's configs, saves, and caches are isolated inside Lar Games' chosen Storage Location.
public enum RuntimeStorageIsolationMode: String, Codable, Sendable, Equatable {
    /// All runtime configs, saves, states, and caches live strictly inside `<StorageRoot>/EmulatorData/<id>/`
    /// (or `<StorageRoot>/Prefixes` / `<StorageRoot>/Library`), leaving zero files in `~/Library` or `~/.config`.
    case fullyIsolated = "fully_isolated"
    /// Config files and primary save folders are redirected into `<StorageRoot>/EmulatorData/<id>/`,
    /// though the upstream emulator may still write minor macOS preferences, logs, or caches locally.
    case configAndSavesIsolated = "config_and_saves_isolated"
    /// The upstream macOS emulator does not expose a verified CLI/environment/portable data directory override.
    /// Lar Games configures launch arguments & display behavior and leaves the emulator's own data folder untouched.
    case appManaged = "app_managed"

    public var badgeTitle: String {
        switch self {
        case .fullyIsolated: return "Storage Isolated"
        case .configAndSavesIsolated: return "Config & Saves Isolated"
        case .appManaged: return "Emulator-Managed Data"
        }
    }
}

/// Logical grouping for settings shown in the UI next to each runtime.
public enum RuntimeConfigCategory: String, Codable, Sendable, Equatable, CaseIterable {
    case storage
    case graphics
    case display
    case experience
    case saves
    case security

    public var displayName: String {
        switch self {
        case .storage: return "Storage"
        case .graphics: return "Graphics"
        case .display: return "Display"
        case .experience: return "Behavior"
        case .saves: return "Saves"
        case .security: return "Integrity"
        }
    }
}

/// One human-readable configuration entry displayed next to a runtime in Runtimes & Updates.
public struct RuntimeConfigSetting: Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let value: String
    public let category: RuntimeConfigCategory
    public let detail: String
    /// Name of the Lar Games app setting that drives this value (e.g. `"Storage Location"`, `"Display Mode"`),
    /// or `nil` for runtime-specific defaults.
    public let influencedByAppSetting: String?
    /// `true` when persisted into a config file on disk; `false` when applied dynamically at launch.
    public let isAppliedOnDisk: Bool

    public init(
        id: String,
        label: String,
        value: String,
        category: RuntimeConfigCategory,
        detail: String,
        influencedByAppSetting: String? = nil,
        isAppliedOnDisk: Bool = true
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.category = category
        self.detail = detail
        self.influencedByAppSetting = influencedByAppSetting
        self.isAppliedOnDisk = isAppliedOnDisk
    }
}

/// Full configuration inspection & status report for one runtime or emulator.
/// All filesystem existence checks are computed off the main thread when the report is constructed
/// so SwiftUI views perform zero synchronous disk I/O in `body`.
public struct RuntimeConfigurationReport: Sendable, Equatable, Identifiable {
    public var id: String { runtimeID }
    public let runtimeID: String
    public let displayName: String
    public let storageIsolation: RuntimeStorageIsolationMode
    public let storageIsolationNote: String
    public let dataDirectory: URL?
    public let dataDirectoryExists: Bool
    public let configFilePaths: [String]
    public let existingConfigFilePaths: Set<String>
    public let saveDirectoryPaths: [String]
    public let settings: [RuntimeConfigSetting]
    public let isConfiguredOnDisk: Bool
    public let needsReconfiguration: Bool
    public let lastConfiguredAt: Date?
    public let lastError: String?
    public let launchArgumentsPreview: [String]
    public let launchEnvironmentPreview: [String: String]

    public init(
        runtimeID: String,
        displayName: String,
        storageIsolation: RuntimeStorageIsolationMode,
        storageIsolationNote: String,
        dataDirectory: URL?,
        dataDirectoryExists: Bool = false,
        configFilePaths: [String],
        existingConfigFilePaths: Set<String> = [],
        saveDirectoryPaths: [String],
        settings: [RuntimeConfigSetting],
        isConfiguredOnDisk: Bool,
        needsReconfiguration: Bool = false,
        lastConfiguredAt: Date? = nil,
        lastError: String? = nil,
        launchArgumentsPreview: [String] = [],
        launchEnvironmentPreview: [String: String] = [:]
    ) {
        self.runtimeID = runtimeID
        self.displayName = displayName
        self.storageIsolation = storageIsolation
        self.storageIsolationNote = storageIsolationNote
        self.dataDirectory = dataDirectory
        self.dataDirectoryExists = dataDirectoryExists
        self.configFilePaths = configFilePaths
        self.existingConfigFilePaths = existingConfigFilePaths
        self.saveDirectoryPaths = saveDirectoryPaths
        self.settings = settings
        self.isConfiguredOnDisk = isConfiguredOnDisk
        self.needsReconfiguration = needsReconfiguration
        self.lastConfiguredAt = lastConfiguredAt
        self.lastError = lastError
        self.launchArgumentsPreview = launchArgumentsPreview
        self.launchEnvironmentPreview = launchEnvironmentPreview
    }

    public func withError(_ message: String) -> RuntimeConfigurationReport {
        RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: dataDirectory,
            dataDirectoryExists: dataDirectoryExists,
            configFilePaths: configFilePaths,
            existingConfigFilePaths: existingConfigFilePaths,
            saveDirectoryPaths: saveDirectoryPaths,
            settings: settings,
            isConfiguredOnDisk: isConfiguredOnDisk,
            needsReconfiguration: needsReconfiguration,
            lastConfiguredAt: lastConfiguredAt,
            lastError: message,
            launchArgumentsPreview: launchArgumentsPreview,
            launchEnvironmentPreview: launchEnvironmentPreview
        )
    }
}

/// Launch-time arguments, environment variables, and save roots derived by a `RuntimeConfigurator`
/// so runners and configurators share a single source of truth.
public struct RuntimeLaunchConfiguration: Sendable, Equatable {
    public let arguments: [String]
    public let environment: [String: String]
    public let saveRoots: [SavePathSpec]

    public init(
        arguments: [String] = [],
        environment: [String: String] = [:],
        saveRoots: [SavePathSpec] = []
    ) {
        self.arguments = arguments
        self.environment = environment
        self.saveRoots = saveRoots
    }
}

public enum RuntimeConfigurationError: Error, LocalizedError, Sendable, Equatable {
    case storageRootUnavailable(String)
    case unsafePath(String)
    case protectedPathOverlap(String)
    case configReadFailed(String)
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .storageRootUnavailable(msg): return msg
        case let .unsafePath(msg): return msg
        case let .protectedPathOverlap(msg): return msg
        case let .configReadFailed(msg): return msg
        case let .writeFailed(msg): return msg
        }
    }
}

/// Three-state isolation result so disconnected external storage fails closed rather than silently
/// falling back to the user's personal macOS emulator data directories.
public enum RuntimeIsolationDecision: Sendable, Equatable {
    case isolated(URL)
    case unmanaged
    case storageUnavailable(String)
}

/// Shared policy determining whether a runner should launch an emulator with Lar-managed isolated data
/// inside `<StorageRoot>/EmulatorData/<id>` vs. leaving an unmanaged `/Applications` or legacy install alone.
///
/// Crucially:
/// 1. When a custom storage location is configured and currently disconnected, returns `.storageUnavailable`
///    so launches and Save Vault resolution NEVER silently target personal `~/Library` / `~/.config` saves.
/// 2. An unmanaged `/Applications/*.app` emulator is NEVER silently hijacked by an orphaned managed marker —
///    `.systemApplication` only isolates when the marker records explicit `systemApplication` opt-in.
/// 3. Pre-upgrade legacy managed installs without `.lar-configured.json` stay unmanaged until explicitly opted in.
public enum RuntimeIsolationPolicy: Sendable {
    public static func resolveIsolation(
        runtimeID: String,
        source: RuntimeSource?,
        paths: LarGamesPaths
    ) -> RuntimeIsolationDecision {
        if paths.isUsingCustomStorageRoot && !paths.isStorageRootAvailable {
            return .storageUnavailable(
                "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
            )
        }
        let dataDir = paths.emulatorDataDirectory(for: runtimeID)
        guard let marker = RuntimeConfigurationMarker.read(in: dataDir) else {
            return .unmanaged
        }
        if source == .systemApplication {
            guard marker.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue else {
                return .unmanaged
            }
        }
        return .isolated(dataDir)
    }

    public static func usesManagedData(
        runtimeID: String,
        source: RuntimeSource?,
        paths: LarGamesPaths
    ) -> Bool {
        if case .isolated = resolveIsolation(runtimeID: runtimeID, source: source, paths: paths) {
            return true
        }
        return false
    }
}

/// Optional metadata about the currently detected runtime passed to configurators so version-gated
/// capabilities (e.g. PPSSPP 2.0+ `--memstick`) and source opt-in markers stay 100% consistent.
public struct RuntimeInstallContext: Sendable, Equatable {
    public let path: String?
    public let version: String?
    public let source: RuntimeSource?

    public init(path: String? = nil, version: String? = nil, source: RuntimeSource? = nil) {
        self.path = path
        self.version = version
        self.source = source
    }
}

/// Modular per-runtime configurator responsible for:
/// 1. Describing every setting applied to the runtime (for UI transparency next to each runtime),
/// 2. Applying on-disk config files & isolated data directories immediately after install or app-setting changes,
/// 3. Providing launch-time arguments/environment/save roots to the runtime's runner, and
/// 4. Cleanly removing managed data when the user removes the runtime.
public protocol RuntimeConfigurator: Sendable {
    /// Canonical catalog/managed runtime identifier (e.g. `"retroarch"`, `"dolphin"`, `"ppsspp"`, `"proton-arm64"`).
    var runtimeID: String { get }
    var displayName: String { get }
    var storageIsolation: RuntimeStorageIsolationMode { get }
    var storageIsolationNote: String { get }

    /// Pure description of the configuration this runtime uses under `settings` (zero disk writes).
    func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport

    /// Applies on-disk configuration files & isolated data directories for this runtime.
    /// Existing unrelated user keys in config files are preserved.
    @discardableResult
    func applyConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) throws -> RuntimeConfigurationReport

    /// Produces launch-time arguments, environment variables, and save roots bound to `settings`.
    func launchConfiguration(
        settings: AppRuntimeSettings,
        effectiveDisplayPolicy: DisplayPolicy,
        context: RuntimeInstallContext
    ) -> RuntimeLaunchConfiguration

    /// Returns `true` if the emulator's standard macOS user directory (outside Lar's `EmulatorData/`)
    /// already holds user saves or configuration data, so legacy updates/reinstalls without a marker
    /// do not silently redirect the user to an empty isolated folder.
    func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool

    /// Removes only Lar-managed data inside `<StorageRoot>/EmulatorData/<runtimeID>`, refusing if any
    /// protected path (such as an explicitly placed Save Vault) overlaps the directory.
    func removeManagedData(paths: LarGamesPaths, protectedPaths: [URL]) throws
}

public extension RuntimeConfigurator {
    func describeConfiguration(
        settings: AppRuntimeSettings,
        installedRuntimePath: String?
    ) -> RuntimeConfigurationReport {
        describeConfiguration(settings: settings, context: RuntimeInstallContext(path: installedRuntimePath))
    }

    @discardableResult
    func applyConfiguration(
        settings: AppRuntimeSettings,
        installedRuntimePath: String?
    ) throws -> RuntimeConfigurationReport {
        try applyConfiguration(settings: settings, context: RuntimeInstallContext(path: installedRuntimePath))
    }

    func launchConfiguration(
        settings: AppRuntimeSettings,
        effectiveDisplayPolicy: DisplayPolicy,
        installedRuntimePath: String?
    ) -> RuntimeLaunchConfiguration {
        launchConfiguration(
            settings: settings,
            effectiveDisplayPolicy: effectiveDisplayPolicy,
            context: RuntimeInstallContext(path: installedRuntimePath)
        )
    }

    func hasExistingStandardMacOSData(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        false
    }

    func removeManagedData(paths: LarGamesPaths, protectedPaths: [URL] = []) throws {
        try ConfigFileWriter.removeManagedDataDirectory(
            runtimeID: runtimeID,
            paths: paths,
            protectedPaths: protectedPaths
        )
    }
}

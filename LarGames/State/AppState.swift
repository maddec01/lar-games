import AppKit
import Foundation
import LarGamesCore
import Observation

enum SidebarSection: Hashable, Identifiable {
    case search
    case home
    case systems
    case allGames
    case recentlyPlayed
    case favorites
    case steamLibrary
    case platform(PlatformSystem)
    case achievements
    case saveVault
    case runtimes

    var id: String {
        switch self {
        case .search: return "search"
        case .home: return "home"
        case .systems: return "systems"
        case .allGames: return "all"
        case .recentlyPlayed: return "recent"
        case .favorites: return "favorites"
        case .steamLibrary: return "steamLibrary"
        case let .platform(sys): return "platform:\(sys.rawValue)"
        case .achievements: return "achievements"
        case .saveVault: return "saveVault"
        case .runtimes: return "runtimes"
        }
    }

    var title: String {
        switch self {
        case .search: return "Search"
        case .home: return "Home"
        case .systems: return "All Systems"
        case .allGames: return "All Games"
        case .recentlyPlayed: return "Recently Played"
        case .favorites: return "Favorites"
        case .steamLibrary: return "Steam"
        case let .platform(sys): return sys.displayName
        case .achievements: return "Achievements"
        case .saveVault: return "Save Vault"
        case .runtimes: return "Runtimes & Updates"
        }
    }

    var systemImage: String {
        switch self {
        case .search: return "magnifyingglass"
        case .home: return "house"
        case .systems: return "rectangle.stack"
        case .allGames: return "square.grid.2x2"
        case .recentlyPlayed: return "clock"
        case .favorites: return "star"
        case .steamLibrary: return "cloud"
        case let .platform(sys): return sys.sfSymbolName
        case .achievements: return "trophy"
        case .saveVault: return "externaldrive.badge.checkmark"
        case .runtimes: return "shippingbox"
        }
    }
}

enum LibraryFilterMode: String, CaseIterable, Identifiable {
    case all = "All Games"
    case installed = "Installed"
    case notInstalled = "Not Installed"
    case macOS = "macOS"
    case windows = "Windows"
    case emulated = "Emulated"

    var id: String { rawValue }
}

enum LibrarySortMode: String, CaseIterable, Identifiable {
    case title = "Title"
    case recentlyPlayed = "Recently Played"
    case playtime = "Playtime"

    var id: String { rawValue }
}

extension PlatformSystem {
    var sfSymbolName: String {
        switch self {
        case .macOS: return "desktopcomputer"
        case .windows: return "pc"
        case .nintendoSwitch, .nintendoSwitch2: return "gamecontroller"
        case .psp, .psVita, .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .n3ds, .gameGear, .neoGeoPocket, .atariLynx, .wonderSwan, .virtualBoy:
            return "dpad"
        default:
            return "opticaldisc"
        }
    }
}

enum InstallAttemptPhase: Equatable {
    case idle
    case running(UUID)
    case succeeded(String)
    case failed(String)
    case cancelled
}

enum LaunchPreparationStepKind: Equatable {
    case runtime(id: String)
    case retroArchCore(system: PlatformSystem, coreFilename: String)
    case launch
}

enum LaunchPreparationStepStatus: Equatable {
    case pending
    case active(RuntimeInstallProgress?)
    case completed
    case failed(String)
}

struct LaunchPreparationStep: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let kind: LaunchPreparationStepKind
    var status: LaunchPreparationStepStatus
}

enum LaunchPreparationPhase: Equatable {
    case awaitingConfirmation
    case preparing
    case launching
    case completed
    case failed(stepKind: LaunchPreparationStepKind, message: String)
    case cancelled
}

struct GameLaunchPreparation: Identifiable, Equatable {
    let id: UUID
    let game: LibraryGame
    var steps: [LaunchPreparationStep]
    var phase: LaunchPreparationPhase
    var availableEmulators: [ConsoleEmulatorOption] = []
    var selectedRunnerID: RunnerID? = nil
    var manualDownloadURL: URL? = nil
}

struct GameRuntimeDetails: Sendable, Equatable {
    let runnerID: RunnerID
    let runtimeName: String
    let version: String?
    let coreDisplayName: String?
    let coreFilename: String?
    let isCoreInstalled: Bool
    let locationLabel: String
    let locationPath: String?
    let status: RuntimeStatus
    let autoInstallRuntimeID: String?
}

@MainActor
@Observable
final class AppState {
    private static let displayPolicyKey = "works.lar.games.globalDisplayPolicy"
    private static let gridAspectModeKey = "works.lar.games.gridAspectMode"
    private static let artworkProvidersKey = "works.lar.games.artworkProviders"
    private static let customConsoleArtFolderKey = "works.lar.games.customConsoleArtFolder"
    private static let steamID64Key = "works.lar.games.steamID64"
    private static let raHardcoreKey = "works.lar.games.raHardcore"
    private static let saveVaultPathKey = "works.lar.games.saveVaultPath"
    private static let storageRootPathKey = "works.lar.games.storageRootPath"
    private static let legacyCustomRuntimesPathKey = "works.lar.games.customRuntimesPath"
    private static let artworkCheckedSignaturesKey = "works.lar.games.artworkCheckedSignatures"
    private static let autoInstallRuntimesKey = "works.lar.games.autoInstallMissingRuntimes"
    private static let onboardingCompletedKey = "works.lar.games.onboardingCompleted"
    private static let userUninstalledRuntimesKey = "works.lar.games.userUninstalledRuntimes"
    private static let preferredEmulatorsKey = "works.lar.games.preferredEmulatorBySystem"

    private(set) var paths: LarGamesPaths
    let hostCapabilities: HostCapabilities
    private let secretStore: any SecretStore
    private let steamCredentialCoordinator: SteamCredentialCoordinator
    private let workspaceBridge: any WorkspaceSessionBridge
    private let profileStore: CompatibilityProfileStore
    private var repository: LibraryRepository?
    private var scanner: LibraryScannerCoordinator?
    private var artworkManager: ArtworkManager?
    private var runtimeManager: RuntimeManager?
    private var runtimeUpdateService: RuntimeUpdateService?
    private let runtimeConfigService = RuntimeConfigurationService()
    private var runnerRegistry: RunnerRegistry?
    private var sessionMonitor: ProcessSessionMonitor?
    private var achievementsService: AchievementsService?
    private var savePathResolver: SavePathResolver?
    private var saveVaultManager: SaveVaultManager?
    private var previewSavePlansByGameID: [String: ResolvedSavePlan] = [:]
    private let steamClient: SteamWebAPIClient
    private var pendingRescan = false

    var games: [LibraryGame] = [] {
        didSet { rebuildLibraryIndex() }
    }
    /// What the shelves, sidebar and Couch Mode read: `games` scoped to the signed-in account, sorted and counted once
    /// per change instead of on every view update.
    private(set) var library = LibraryIndex()
    /// The last result of `filteredGames`, reused while nothing it depends on changed.
    @ObservationIgnored private var filteredGamesCache: (key: LibraryQuery, games: [LibraryGame])?
    var folders: [LibraryFolder] = []
    var selectedSection: SidebarSection = .home
    var selectedGameID: String?
    /// The game whose details the window shows over its page.
    var openGameID: String?
    /// The game whose artwork is being changed.
    var artworkPickerGame: LibraryGame?
    var searchText: String = ""
    /// Set as the Search page opens, which then moves the keyboard into its field.
    var isSearchFocusRequested = false
    var filterMode: LibraryFilterMode = .all
    var sortMode: LibrarySortMode = .title
    var isScanning: Bool = false
    var isScrapingArtwork: Bool = false
    var isHydratingArtwork: Bool = false
    var backgroundArtworkProgressText: String? = nil
    private var backgroundArtworkTask: Task<Void, Never>?
    private var artworkCheckedSignatureByGameID: [String: String] = [:]
    private var suppressAutoHydrationAfterClear: Bool = false
    private var steamPlatformProbeTask: Task<Void, Never>?
    private var steamPlatformProbedAppIDs: Set<Int> = []
    var steamPlatformUnavailableAppIDs: Set<Int> = []
    var isSyncingSteamOwned: Bool = false
    var errorMessage: String?
    var isCouchModeActive: Bool = false
    /// Games the user stopped from Lar Games, so a quick exit isn't reported as a problem.
    private var stoppedGameIDs: Set<String> = []
    /// Game waiting for the one-time question about Accessibility permission.
    var windowControlPromptGame: LibraryGame?
    let presentationSettings: PresentationSettings
    let presentation: GamePresentationController
    var artworkAutomatedCacheBytes: Int64 = 0
    var artworkCustomOverrideBytes: Int64 = 0
    var unhydratedRemoteArtworkCount: Int = 0

    /// Live runtime verification summaries & modular configuration reports for `RuntimesView`.
    var runtimeSummaries: [DetectedRuntimeSummary] = []
    var runtimeConfigurationsByID: [String: RuntimeConfigurationReport] = [:]
    var storageLocationUsage: StorageLocationUsage = StorageLocationUsage(
        rootPath: LarGamesPaths.defaultLocal().dataRoot.path,
        isAvailable: true,
        categories: []
    )
    var installedRetroArchCores: Set<String> = []
    var depotDownloaderStatus: RuntimeStatus = .missing(guidance: "Installs automatically when you download a Windows Steam game.")
    var isProbingSteamPlatforms: Bool = false
    /// Live active/launching sessions keyed by `gameID`.
    var activeSessionsByGameID: [String: ActiveSessionState] = [:]
    /// Games currently preparing a launch (disables double-click reentrancy).
    var launchingGameIDs: Set<String> = []
    /// Live install status text keyed by `gameID` (STRICTLY while an install is actively running).
    var installProgressByGameID: [String: String] = [:]
    var installProgressFractionByGameID: [String: Double] = [:]
    /// Dismissible post-install outcome notice keyed by `gameID` (never disables Play/Install!).
    var installStatusBannerByGameID: [String: String] = [:]
    /// What the last launch or runtime action had to say, shown on the game's page until dismissed.
    var launchNotesByGameID: [String: String] = [:]
    /// Active interactive install sheet & streaming terminal/QR lines.
    var activeInstallSheet: InstallSheetContext?
    var installingGameID: String?
    /// The install under way, whose sheet can be closed and opened again.
    private(set) var runningInstall: InstallSheetContext?
    var activeInstallID: UUID?
    var activeInstallPhase: InstallAttemptPhase = .idle
    var installTerminalLines: [String] = []
    private var activeInstallTask: Task<Void, Never>?
    private var activeInstallOwnedDepotAttemptID: UUID?
    /// True while `setCustomRuntimesRoot` is running (including async Save Vault migration) so runtime installs cannot overlap a storage transition.
    var isChangingRuntimeLocation: Bool = false
    /// Set when a launch finds multiple candidate executables so the user can choose once.
    var ambiguousExecutablePrompt: AmbiguousExecutablePrompt?
    /// Cached in-memory credential presence map so SwiftUI `body` never queries Keychain synchronously.
    var providerCredentialStatus: [ArtworkProviderID: Bool] = [:]
    var hasSteamWebAPIKey: Bool = false {
        didSet { if hasSteamWebAPIKey != oldValue { rebuildLibraryIndex() } }
    }
    var hasSteamQRSession: Bool = false {
        didSet { if hasSteamQRSession != oldValue { rebuildLibraryIndex() } }
    }
    var steamSessionExpired: Bool = false {
        didSet { if steamSessionExpired != oldValue { rebuildLibraryIndex() } }
    }
    var steamAccountName: String? = nil
    var screenScraperUsername: String? = nil
    var localSteamUserHints: [LocalSteamUserHint] = []
    var isSteamConnected: Bool {
        ((hasSteamQRSession && !steamSessionExpired) || hasSteamWebAPIKey)
            && !steamID64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private func rebuildLibraryIndex() {
        let previous = library
        library = LibraryIndex(
            games: games,
            activeSteamID64: steamID64,
            isSteamConnected: isSteamConnected,
            revision: library.revision + 1
        )
        // Another account's games leave the pages along with the lists.
        let hasLeft = { [library] (id: String) in previous.isVisible(id) && !library.isVisible(id) }
        if let id = openGameID, hasLeft(id) { openGameID = nil }
        if let id = selectedGameID, hasLeft(id) { selectedGameID = nil }
    }

    func game(id: String) -> LibraryGame? { library.byID[id] }
    var hasBundledScreenScraperDevCreds: Bool {
        ScreenScraperDeveloperCredentials.hasBundledCredentials()
    }
    var appVersionString: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
    }
    /// Incremented whenever Keychain credentials change so Settings UI refreshes cleanly.
    var credentialsRevision: Int = 0

    // MARK: - Live Runtime Updates, Background Auto-Install & Onboarding
    var runtimeUpdatesByID: [String: RuntimeUpdateInfo] = [:]
    var isCheckingRuntimeUpdates: Bool = false
    var lastRuntimeUpdateCheckAt: Date? = nil
    var activeRuntimeInstalls: [String: RuntimeInstallProgress] = [:]
    private var activeRuntimeInstallGenerations: [String: Int] = [:]
    private var inFlightRuntimeInstallTasks: [String: (generation: Int, task: Task<String, Never>)] = [:]
    private var runtimeProgressSubscribers: [String: [UUID: @MainActor (RuntimeInstallProgress) -> Void]] = [:]
    private static let pendingLegacyCustomArtworkMigrationKey = "lar.pendingLegacyCustomArtworkMigration"

    private struct PendingRuntimeConfigRetry {
        let storageRootPath: String
        let installedPath: String?
        let source: RuntimeSource?
        let message: String
    }

    private var runtimeReconfigTask: Task<Void, Never>?
    private var runtimeReconfigPending = false
    private var lastInstallConfigurationErrorByID: [String: PendingRuntimeConfigRetry] = [:]
    private var pendingLegacyCustomArtworkMigration: Bool = false {
        didSet {
            if pendingLegacyCustomArtworkMigration {
                UserDefaults.standard.set(true, forKey: Self.pendingLegacyCustomArtworkMigrationKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.pendingLegacyCustomArtworkMigrationKey)
            }
        }
    }
    private var storageUsageGeneration: Int = 0
    private var userUninstalledRuntimeIDs: Set<String> = []
    /// Live "Preparing to Play" sheet state when launching a game whose runtime or core needs to be installed first.
    var activeLaunchPreparation: GameLaunchPreparation? = nil
    private var activeLaunchPreparationTask: Task<Void, Never>?
    private var activeLaunchPreparationInstallKeys: Set<String> = []
    private var pendingLaunchPrepExecution: (
        prepID: UUID,
        game: LibraryGame,
        installation: GameInstallation,
        runner: any GameRunner,
        mergedProfile: CompatibilityProfile?,
        steps: [LaunchPreparationStep]
    )?
    private var detailArtworkHydratedGameIDs: Set<String> = []
    private var achievementsAccountEpoch: Int = 0
    private var needsResyncAchievements: Bool = false
    private var steamPlatformProbeGeneration: Int = 0
    var showingSetupAssistant: Bool = false
    var showingSteamSignInSheet: Bool = false
    var requestedSettingsTab: SettingsTab? = nil

    var autoInstallMissingRuntimes: Bool {
        didSet {
            UserDefaults.standard.set(autoInstallMissingRuntimes, forKey: Self.autoInstallRuntimesKey)
        }
    }

    var preferredEmulatorBySystem: [PlatformSystem: RunnerID] = [:]

    var hasCompletedOnboarding: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: Self.onboardingCompletedKey)
        }
    }

    // MARK: - Per-Game Detail Data (Achievements & Session History)
    var gameAchievementsByGameID: [String: [AchievementRecord]] = [:]
    var gameAchievementErrorByGameID: [String: String] = [:]
    var gameSessionsByGameID: [String: [PlaySessionRecord]] = [:]
    var hasSaveLocationsByGameID: [String: Bool] = [:]
    var syncingSingleGameIDs: Set<String> = []

    // MARK: - Unified Achievements & Safe Save Vault State
    var achievementFeed: [UnifiedAchievementFeedItem] = []
    var achievementKPIs: AchievementKPIs = AchievementKPIs()
    var achievementSummariesByGameID: [String: AchievementSummary] = [:]
    var raSession: RetroAchievementsSessionInfo? = nil
    var isSyncingAchievements: Bool = false
    var achievementStatusMessage: String? = nil

    var saveSnapshotsByGameID: [String: [SaveSnapshotRecord]] = [:]
    var saveSnapshotCountsByGameID: [String: SaveSnapshotCountSummary] = [:]
    var undoAvailableByGameID: [String: Bool] = [:]
    var pendingLocalUndos: [PendingLocalUndoInfo] = []
    var pendingRecoveryLockedGameIDs: Set<String> = []
    var sharedPendingRecoveryGameIDs: Set<String> = []
    var sharedLockedGameIDs: Set<String> = []
    var corruptedRecoveryJournalCount: Int = 0
    var globalVaultRecoveryBarrier: String? = nil
    /// Incremented whenever Save Vault state changes externally (remount, promotion, post-exit snapshot)
    /// so `SaveVaultView` refreshes the currently selected game's timeline and root status.
    var saveVaultRefreshToken: Int = 0
    var saveVaultStats: SaveVaultStats = SaveVaultStats(
        vaultPath: LarGamesPaths.defaultLocal().defaultSaveVaultDirectory.path,
        isAvailable: true,
        blobCount: 0,
        totalBytes: 0
    )
    var isPerformingSaveVaultOp: Bool = false
    var saveVaultStatusMessage: String? = nil

    var retroAchievementsHardcore: Bool {
        didSet {
            UserDefaults.standard.set(retroAchievementsHardcore, forKey: Self.raHardcoreKey)
            if retroAchievementsHardcore != oldValue {
                Task { @MainActor [weak self] in
                    await self?.refreshRuntimeConfigurationReports()
                }
            }
        }
    }

    var customSaveVaultPath: String? {
        didSet {
            if let path = customSaveVaultPath, !path.isEmpty {
                UserDefaults.standard.set(path, forKey: Self.saveVaultPathKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.saveVaultPathKey)
            }
        }
    }

    var steamID64: String {
        didSet {
            let trimmed = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.steamID64Key)
            } else {
                UserDefaults.standard.set(trimmed, forKey: Self.steamID64Key)
            }
            if steamID64 != oldValue { rebuildLibraryIndex() }
        }
    }

    var globalDisplayPolicy: DisplayPolicy {
        didSet {
            UserDefaults.standard.set(globalDisplayPolicy.rawValue, forKey: Self.displayPolicyKey)
            if globalDisplayPolicy != oldValue {
                scheduleManagedRuntimeReconfiguration()
            }
        }
    }

    var gridAspectMode: GridAspectMode {
        didSet {
            UserDefaults.standard.set(gridAspectMode.rawValue, forKey: Self.gridAspectModeKey)
        }
    }

    var artworkProviderConfigs: [ArtworkProviderConfig] {
        didSet {
            if let data = try? JSONEncoder().encode(artworkProviderConfigs) {
                UserDefaults.standard.set(data, forKey: Self.artworkProvidersKey)
            }
        }
    }

    var storageRootPath: String? {
        didSet {
            if let path = storageRootPath, !path.isEmpty {
                UserDefaults.standard.set(path, forKey: Self.storageRootPathKey)
                UserDefaults.standard.removeObject(forKey: Self.legacyCustomRuntimesPathKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.storageRootPathKey)
                UserDefaults.standard.removeObject(forKey: Self.legacyCustomRuntimesPathKey)
            }
        }
    }

    var customRuntimesPath: String? {
        get { storageRootPath }
        set { storageRootPath = newValue }
    }

    var customConsoleArtFolderPath: String? {
        didSet {
            if let path = customConsoleArtFolderPath, !path.isEmpty {
                UserDefaults.standard.set(path, forKey: Self.customConsoleArtFolderKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.customConsoleArtFolderKey)
            }
        }
    }

    init(paths: LarGamesPaths? = nil, secretStore: (any SecretStore)? = nil) {
        let presentationSettings = PresentationSettings(store: .standard)
        self.presentationSettings = presentationSettings
        self.presentation = GamePresentationController(settings: presentationSettings)
        var migratedFromLegacyCustomRuntimes = false
        let savedStorageRootPath: String? = {
            if let modern = UserDefaults.standard.string(forKey: Self.storageRootPathKey), !modern.isEmpty {
                return modern
            }
            if let legacy = UserDefaults.standard.string(forKey: Self.legacyCustomRuntimesPathKey), !legacy.isEmpty {
                UserDefaults.standard.set(legacy, forKey: Self.storageRootPathKey)
                UserDefaults.standard.removeObject(forKey: Self.legacyCustomRuntimesPathKey)
                migratedFromLegacyCustomRuntimes = true
                return legacy
            }
            return nil
        }()
        let storageRootURL: URL? = savedStorageRootPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        let resolvedPaths = paths ?? LarGamesPaths.defaultLocal(storageRoot: storageRootURL)
        let resolvedSecretStore: any SecretStore = secretStore ?? {
            // Official signed releases embed a Developer ID provisioning profile with
            // `keychain-access-groups`, enabling macOS Data Protection Keychain with ZERO password prompts.
            // Unsigned/local builds fall back to an app-private AES-256-GCM vault (never touching legacy
            // Login Keychain, which triggers SecurityAgent password dialogs).
            if SystemKeychainBackend().isDataProtectionAvailable(
                service: "works.lar.games",
                probeAccount: KeychainStore.vaultAccount
            ) {
                return KeychainStore(service: "works.lar.games")
            }
            return LocalEncryptedSecretStore(
                directory: resolvedPaths.applicationSupportRoot.appendingPathComponent("Auth", isDirectory: true)
            )
        }()
        self.paths = resolvedPaths
        self.storageRootPath = savedStorageRootPath
        self.artworkCheckedSignatureByGameID = (UserDefaults.standard.dictionary(forKey: Self.artworkCheckedSignaturesKey) as? [String: String]) ?? [:]
        self.hostCapabilities = .current
        self.secretStore = resolvedSecretStore
        self.steamCredentialCoordinator = SteamCredentialCoordinator(secretStore: resolvedSecretStore)
        self.workspaceBridge = WorkspaceSessionBridgeImpl()
        self.profileStore = CompatibilityProfileStore(userOverridesURL: resolvedPaths.compatibilityOverridesURL)
        self.steamClient = SteamWebAPIClient()
        let savedPolicy = UserDefaults.standard.string(forKey: Self.displayPolicyKey)
            .flatMap(DisplayPolicy.init(rawValue:)) ?? .fullscreenWithMenuBar
        let savedAspect = UserDefaults.standard.string(forKey: Self.gridAspectModeKey)
            .flatMap(GridAspectMode.init(rawValue:)) ?? .nativeBoxShape
        let savedConfigs: [ArtworkProviderConfig] = {
            guard let data = UserDefaults.standard.data(forKey: Self.artworkProvidersKey),
                  let decoded = try? JSONDecoder().decode([ArtworkProviderConfig].self, from: data)
            else { return ArtworkProviderConfig.defaultConfigs }
            return ArtworkProviderConfig.reconciled(decoded)
        }()
        let savedConsoleArt = UserDefaults.standard.string(forKey: Self.customConsoleArtFolderKey)
        let savedSteamID = UserDefaults.standard.string(forKey: Self.steamID64Key)
            ?? (try? resolvedSecretStore.secret(forAccount: KeychainAccount.steamID64))
            ?? ""
        let savedRAHardcore = UserDefaults.standard.bool(forKey: Self.raHardcoreKey)
        // Upgrade safety for legacy `customRuntimesPath` users: previously, `customRuntimesPath` stored only
        // `Runtimes/` and `Cores/`, while Save Vault, Prefixes, and ArtworkCache remained in local Application Support.
        // Preserve the existing local Save Vault binding whenever local vault data exists and the external vault
        // does not already hold real vault data, and schedule a one-time copy of custom artwork overrides!
        var savedVaultPath = UserDefaults.standard.string(forKey: Self.saveVaultPathKey)
        var needsLegacyArtworkMigration = UserDefaults.standard.bool(forKey: Self.pendingLegacyCustomArtworkMigrationKey)
        if migratedFromLegacyCustomRuntimes, resolvedPaths.isUsingCustomStorageRoot {
            if savedVaultPath == nil || savedVaultPath?.isEmpty == true {
                let legacyLocalVault = resolvedPaths.applicationSupportRoot.appendingPathComponent("SaveVault", isDirectory: true)
                let newStorageVault = resolvedPaths.defaultSaveVaultDirectory
                let legacyHasData = ConfigFileWriter.directoryHasEntries(at: legacyLocalVault.appendingPathComponent("blobs", isDirectory: true))
                    || ConfigFileWriter.directoryHasEntries(at: legacyLocalVault.appendingPathComponent("manifests", isDirectory: true))
                    || ConfigFileWriter.directoryHasEntries(at: legacyLocalVault)
                let externalHasData = ConfigFileWriter.directoryHasEntries(at: newStorageVault.appendingPathComponent("blobs", isDirectory: true))
                    || ConfigFileWriter.directoryHasEntries(at: newStorageVault.appendingPathComponent("manifests", isDirectory: true))
                if legacyHasData && !externalHasData {
                    savedVaultPath = legacyLocalVault.path
                    UserDefaults.standard.set(legacyLocalVault.path, forKey: Self.saveVaultPathKey)
                }
            }
            let legacyCustomArt = resolvedPaths.applicationSupportRoot
                .appendingPathComponent("ArtworkCache/custom", isDirectory: true)
            if ConfigFileWriter.directoryHasEntries(at: legacyCustomArt) {
                needsLegacyArtworkMigration = true
            }
        }
        self.pendingLegacyCustomArtworkMigration = needsLegacyArtworkMigration
        if needsLegacyArtworkMigration {
            UserDefaults.standard.set(true, forKey: Self.pendingLegacyCustomArtworkMigrationKey)
        }
        let savedAutoInstall: Bool = UserDefaults.standard.object(forKey: Self.autoInstallRuntimesKey) == nil
            ? true
            : UserDefaults.standard.bool(forKey: Self.autoInstallRuntimesKey)
        let savedOnboarding = UserDefaults.standard.bool(forKey: Self.onboardingCompletedKey)

        self.globalDisplayPolicy = savedPolicy
        self.gridAspectMode = savedAspect
        self.artworkProviderConfigs = savedConfigs
        self.customConsoleArtFolderPath = savedConsoleArt
        self.steamID64 = savedSteamID
        self.retroAchievementsHardcore = savedRAHardcore
        self.customSaveVaultPath = savedVaultPath
        self.autoInstallMissingRuntimes = savedAutoInstall
        self.hasCompletedOnboarding = savedOnboarding
        self.userUninstalledRuntimeIDs = Set(UserDefaults.standard.stringArray(forKey: Self.userUninstalledRuntimesKey) ?? [])
        if let rawMap = UserDefaults.standard.dictionary(forKey: Self.preferredEmulatorsKey) as? [String: String] {
            var loaded: [PlatformSystem: RunnerID] = [:]
            for (sysKey, runnerKey) in rawMap {
                if let sys = PlatformSystem(rawValue: sysKey),
                   let rid = RunnerID(rawValue: runnerKey),
                   EmulatorSuggestionCatalog.isSupported(rid, for: sys) {
                    loaded[sys] = rid
                }
            }
            self.preferredEmulatorBySystem = loaded
        }
        self.providerCredentialStatus = Self.computeCredentialStatus(using: resolvedSecretStore)
        self.hasSteamWebAPIKey = resolvedSecretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
        self.hasSteamQRSession = resolvedSecretStore.hasSecret(forAccount: KeychainAccount.steamAccessToken)
            || resolvedSecretStore.hasSecret(forAccount: KeychainAccount.steamRefreshToken)
        self.steamAccountName = try? resolvedSecretStore.secret(forAccount: KeychainAccount.steamAccountName)
        self.screenScraperUsername = try? resolvedSecretStore.secret(forAccount: KeychainAccount.screenScraperUsername)
        self.localSteamUserHints = SteamWebAPIClient.detectLocalSteamUsers()

        let rtManager = RuntimeManager(paths: resolvedPaths, hostCapabilities: hostCapabilities)
        self.runtimeManager = rtManager
        self.runtimeUpdateService = RuntimeUpdateService(runtimeManager: rtManager)
        let registry = Self.makeRunnerRegistry(
            runtimeManager: rtManager,
            paths: resolvedPaths,
            hostCapabilities: hostCapabilities,
            profileStore: profileStore,
            presentationSettings: presentationSettings
        )
        self.runnerRegistry = registry
        self.savePathResolver = SavePathResolver(
            runnerRegistry: registry,
            manifestStore: .bundled(),
            paths: resolvedPaths
        )

        do {
            let db = try SQLiteDatabase(path: resolvedPaths.databaseURL.path)
            let repo = LibraryRepository(database: db)
            self.repository = repo
            self.scanner = LibraryScannerCoordinator(repository: repo)
            let cache = ArtworkDiskCache(
                rootDirectory: resolvedPaths.artworkCacheDirectory,
                storageAnchorRoot: resolvedPaths.dataRoot
            )
            self.artworkManager = ArtworkManager(repository: repo, cache: cache, secrets: resolvedSecretStore)
            let monitor = ProcessSessionMonitor(
                repository: repo,
                runtimeManager: rtManager,
                paths: resolvedPaths,
                workspace: workspaceBridge,
                onSessionChange: { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.refreshActiveSessions()
                        await self?.reloadFromDatabase()
                    }
                },
                onSessionFinished: { [weak self] finishedSession in
                    Task { @MainActor [weak self] in
                        await self?.handleSessionFinished(finishedSession)
                    }
                }
            )
            self.sessionMonitor = monitor
            self.achievementsService = AchievementsService(
                secretStore: resolvedSecretStore,
                credentialCoordinator: steamCredentialCoordinator,
                repository: repo
            )
            let effectiveVaultURL = savedVaultPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
                ?? resolvedPaths.defaultSaveVaultDirectory
            self.saveVaultManager = SaveVaultManager(
                repository: repo,
                sessionMonitor: monitor,
                paths: resolvedPaths,
                vaultRootURL: effectiveVaultURL
            )
        } catch {
            self.errorMessage = error.localizedDescription
        }
        rebuildLibraryIndex()
    }

    /// Preview/screenshot initializer with pre-populated in-memory state (zero disk or Keychain I/O).
    init(
        previewGames: [LibraryGame],
        previewFolders: [LibraryFolder] = [],
        displayPolicy: DisplayPolicy = .fullscreenWithMenuBar,
        gridAspectMode: GridAspectMode = .nativeBoxShape,
        artworkProviderConfigs: [ArtworkProviderConfig] = ArtworkProviderConfig.defaultConfigs,
        previewSecrets: [String: String] = [:],
        previewAutomatedCacheBytes: Int64 = 38_400_000,
        previewCustomOverrideBytes: Int64 = 4_400_000,
        previewUnhydratedRemoteCount: Int = 0,
        customConsoleArtFolderPath: String? = nil,
        previewHostCapabilities: HostCapabilities = HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 3, isAppleSilicon: true),
        previewRuntimeSummaries: [DetectedRuntimeSummary] = [],
        previewDepotDownloaderStatus: RuntimeStatus = .ready(version: "3.4.0", path: "/opt/homebrew/bin/DepotDownloader", source: .systemApplication),
        previewActiveSessions: [ActiveSessionState] = [],
        previewAchievements: [UnifiedAchievementFeedItem] = [],
        previewRASession: RetroAchievementsSessionInfo? = nil,
        previewSaveSnapshots: [String: [SaveSnapshotRecord]] = [:],
        previewPendingLocalUndos: [PendingLocalUndoInfo] = [],
        previewSaveVaultStats: SaveVaultStats? = nil,
        previewSavePlans: [String: ResolvedSavePlan] = [:]
    ) {
        let presentationSettings = PresentationSettings(store: nil)
        self.presentationSettings = presentationSettings
        self.presentation = GamePresentationController(settings: presentationSettings)
        self.paths = .defaultLocal()
        self.hostCapabilities = previewHostCapabilities
        let memStore = InMemorySecretStore(initial: previewSecrets)
        self.secretStore = memStore
        self.steamCredentialCoordinator = SteamCredentialCoordinator(secretStore: memStore)
        self.workspaceBridge = HeadlessWorkspaceBridge()
        self.profileStore = CompatibilityProfileStore()
        self.steamClient = SteamWebAPIClient()
        self.repository = nil
        self.scanner = nil
        self.artworkManager = nil
        self.runtimeManager = nil
        self.runtimeUpdateService = nil
        self.runnerRegistry = nil
        self.sessionMonitor = nil
        self.achievementsService = nil
        self.savePathResolver = nil
        self.saveVaultManager = nil
        self.previewSavePlansByGameID = previewSavePlans
        self.games = previewGames
        self.folders = previewFolders
        self.globalDisplayPolicy = displayPolicy
        self.gridAspectMode = gridAspectMode
        self.artworkProviderConfigs = ArtworkProviderConfig.reconciled(artworkProviderConfigs)
        self.artworkAutomatedCacheBytes = previewAutomatedCacheBytes
        self.artworkCustomOverrideBytes = previewCustomOverrideBytes
        self.unhydratedRemoteArtworkCount = previewUnhydratedRemoteCount
        self.customConsoleArtFolderPath = customConsoleArtFolderPath
        self.steamID64 = ""
        self.retroAchievementsHardcore = true
        self.customSaveVaultPath = nil
        self.autoInstallMissingRuntimes = true
        self.hasCompletedOnboarding = true
        self.providerCredentialStatus = Self.computeCredentialStatus(using: memStore)
        self.hasSteamWebAPIKey = memStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
        self.hasSteamQRSession = memStore.hasSecret(forAccount: KeychainAccount.steamAccessToken)
        self.steamAccountName = try? memStore.secret(forAccount: KeychainAccount.steamAccountName)
        self.screenScraperUsername = try? memStore.secret(forAccount: KeychainAccount.screenScraperUsername)
        self.runtimeSummaries = previewRuntimeSummaries
        self.depotDownloaderStatus = previewDepotDownloaderStatus
        self.activeSessionsByGameID = Dictionary(uniqueKeysWithValues: previewActiveSessions.map { ($0.gameID, $0) })
        self.achievementFeed = previewAchievements
        self.achievementKPIs = AchievementKPIs(
            totalTracked: previewAchievements.count,
            unlockedCount: previewAchievements.filter { $0.achievement.isUnlocked }.count,
            hardcoreCount: previewAchievements.filter { $0.achievement.isHardcoreUnlocked }.count,
            earnedPoints: previewAchievements.filter { $0.achievement.isUnlocked }.reduce(0) { $0 + $1.achievement.points }
        )
        self.raSession = previewRASession
        self.saveSnapshotsByGameID = previewSaveSnapshots
        self.saveSnapshotCountsByGameID = previewSaveSnapshots.mapValues { list in
            SaveSnapshotCountSummary(count: list.count, latestAt: list.first?.createdAt)
        }
        var undoMap: [String: Bool] = [:]
        for (gid, list) in previewSaveSnapshots {
            let consumed = Set(list.filter { $0.trigger == .undo }.compactMap { $0.decodedManifest?.undidRestoreID })
            let hasPre = list.contains { snap in
                snap.trigger == .preRestore && !consumed.contains(snap.decodedManifest?.undoWriteSet?.sourceRestoreID ?? "")
            }
            if hasPre { undoMap[gid] = true }
        }
        for pending in previewPendingLocalUndos {
            undoMap[pending.gameID] = true
        }
        self.undoAvailableByGameID = undoMap
        self.pendingLocalUndos = previewPendingLocalUndos
        if let previewSaveVaultStats {
            self.saveVaultStats = previewSaveVaultStats
        }
        rebuildLibraryIndex()
    }

    func bootstrap() async {
        // Gate ProcessSessionMonitor launches on SaveVaultManager crash recovery too!
        if let vault = saveVaultManager {
            await sessionMonitor?.setPreLaunchRecoveryHook {
                await vault.ensureStartupRecoveryCompleted()
            }
        }
        // 1. Reconcile unfinished sessions FIRST before admitting launches OR running Save Vault recovery!
        await sessionMonitor?.startupReconcile()
        // 2. Sweep any orphaned `.staging/<uuid>` runtime staging folders from a prior interrupted install.
        await runtimeManager?.sweepStaleStagingDirectories()
        // 3. Reconcile pending crash recoveries SECOND (after live sessions have reattached)!
        await saveVaultManager?.reconcilePendingRecoveriesOnStartup()
        // 3. Install event-driven volume mount observer (zero polling!) to auto-resume deferred recovery/promotion.
        await workspaceBridge.installVolumeMountObserver { [weak self] in
            Task { @MainActor [weak self] in
                await self?.handleVolumeMounted()
            }
        }
        await migrateLegacyCustomArtworkOverridesIfNeeded()
        await refreshActiveSessions()
        presentation.recover(liveSessionIDs: Set(activeSessionsByGameID.values.map(\.sessionID)))
        await reloadFromDatabase()
        await refreshAchievementsFromDB()
        await refreshSaveVaultSummary()
        await refreshArtworkCacheUsage()
        await refreshRuntimes()
        await syncOutdatedManagedRuntimeConfigurations()
        await scanLibrary()
        if !hasCompletedOnboarding {
            showingSetupAssistant = true
        } else if autoInstallMissingRuntimes {
            let discoveredSystems = Set(games.map { $0.game.platformSystem })
            let hasSteam = games.contains { $0.game.source == .steam } || isSteamConnected
            Task { [weak self] in
                await self?.autoInstallMissingDependenciesInBackground(
                    for: discoveredSystems,
                    includeWindowsSteam: hasSteam
                )
            }
        }
    }

    private func migrateLegacyCustomArtworkOverridesIfNeeded() async {
        guard pendingLegacyCustomArtworkMigration,
              paths.isUsingCustomStorageRoot,
              paths.isStorageRootAvailable
        else { return }
        let localCacheRoot = paths.applicationSupportRoot.appendingPathComponent("ArtworkCache", isDirectory: true)
        let newCacheRoot = paths.artworkCacheDirectory
        let oldAnchor = paths.applicationSupportRoot
        let newAnchor = paths.dataRoot
        let migrated = await Task.detached(priority: .utility) {
            (try? ArtworkDiskCache.migrateCustomOverrides(
                from: localCacheRoot,
                to: newCacheRoot,
                oldAnchor: oldAnchor,
                newAnchor: newAnchor
            )) != nil
        }.value
        if migrated {
            pendingLegacyCustomArtworkMigration = false
        }
    }

    private func handleVolumeMounted() async {
        guard let saveVaultManager else { return }
        _ = await saveVaultManager.reconcilePendingRecoveriesOnStartup()
        await migrateLegacyCustomArtworkOverridesIfNeeded()
        await refreshActiveSessions()
        await refreshSaveVaultSummary()
        if paths.isUsingCustomStorageRoot {
            await refreshRuntimes()
            await syncOutdatedManagedRuntimeConfigurations()
            if !storageLocationUsage.categories.isEmpty {
                await refreshStorageLocationUsage()
            }
        }
        saveVaultRefreshToken += 1
    }

    func reloadFromDatabase() async {
        guard let repository else { return }
        do {
            async let loadedGames = repository.fetchLibraryGames()
            async let loadedFolders = repository.fetchLibraryFolders()
            let (newGames, newFolders) = try await (loadedGames, loadedFolders)
            // An unchanged library keeps every shelf as it is.
            if newGames != games { games = newGames }
            if newFolders != folders { folders = newFolders }
        } catch {
            self.errorMessage = "Failed to load library: \(error.localizedDescription)"
        }
    }

    func scanLibrary() async {
        guard let scanner else { return }
        if isScanning {
            // Queue one coalesced follow-up scan so folders added mid-scan are never missed.
            pendingRescan = true
            return
        }

        isScanning = true
        errorMessage = nil

        repeat {
            pendingRescan = false
            do {
                _ = try await scanner.scanAll()
                await reloadFromDatabase()
                for cachedGameID in Array(hasSaveLocationsByGameID.keys) {
                    await refreshSaveLocationStatus(forGameID: cachedGameID)
                }
            } catch {
                self.errorMessage = "Library scan failed: \(error.localizedDescription)"
            }
        } while pendingRescan

        isScanning = false
        startBackgroundArtworkHydrationIfNeeded()
    }

    private var currentArtworkProviderSignature: String {
        let enabled = ArtworkProviderConfig.reconciled(artworkProviderConfigs)
            .filter(\.isEnabled)
            .map { cfg -> String in
                let credReady = hasCredentials(for: cfg.providerID) ? "1" : "0"
                return "\(cfg.providerID.rawValue):\(credReady)"
            }
        return enabled.joined(separator: "|")
    }

    private func persistArtworkCheckedSignatures() {
        UserDefaults.standard.set(artworkCheckedSignatureByGameID, forKey: Self.artworkCheckedSignaturesKey)
    }

    /// Gently fetches missing covers (Steam CDN, Libretro Thumbnails, ScreenScraper if signed in)
    /// into local `ArtworkCache/` after a library scan finishes — zero idle polling and ZERO
    /// redundant re-fetching across app restarts! Only re-checks when a new game appears, a new
    /// artwork provider is enabled/signed in, or the user explicitly triggers a refresh.
    func startBackgroundArtworkHydrationIfNeeded(forceRetryAttempted: Bool = false) {
        guard let artworkManager else { return }
        if suppressAutoHydrationAfterClear && !forceRetryAttempted {
            return
        }
        if forceRetryAttempted {
            artworkCheckedSignatureByGameID.removeAll()
            persistArtworkCheckedSignatures()
            suppressAutoHydrationAfterClear = false
        }
        let providerSig = currentArtworkProviderSignature
        let cacheRoot = paths.artworkCacheDirectory
        let candidates = games.filter { game in
            // Check local disk cache FIRST: if a cover record exists and its cached file is intact, skip it.
            // If the local cache file was deleted/evicted on disk, re-fetch even if previously marked checked!
            if let cover = game.artwork[.cover] {
                if let rel = cover.localCachePath, !rel.isEmpty {
                    let abs = cacheRoot.appendingPathComponent(rel).path
                    if FileManager.default.fileExists(atPath: abs) { return false }
                }
                if let src = cover.sourceURL, src.hasPrefix("/"),
                   FileManager.default.fileExists(atPath: src) {
                    return false
                }
                return true
            }
            if !forceRetryAttempted && artworkCheckedSignatureByGameID[game.id] == providerSig {
                return false
            }
            return true
        }
        .sorted { lhs, rhs in
            let lPrio = (lhs.combinedPlaytimeSeconds > 0 ? 4 : 0) + (lhs.game.isFavorite ? 2 : 0) + (lhs.game.source == .steam ? 1 : 0)
            let rPrio = (rhs.combinedPlaytimeSeconds > 0 ? 4 : 0) + (rhs.game.isFavorite ? 2 : 0) + (rhs.game.source == .steam ? 1 : 0)
            if lPrio != rPrio { return lPrio > rPrio }
            return lhs.game.title.localizedCaseInsensitiveCompare(rhs.game.title) == .orderedAscending
        }
        guard !candidates.isEmpty else { return }

        backgroundArtworkTask?.cancel()
        let configs = artworkProviderConfigs
        backgroundArtworkTask = Task { [weak self] in
            guard let self else { return }
            let total = candidates.count
            var completed = 0
            var updatedSinceReload = 0
            self.backgroundArtworkProgressText = "Fetching cover art (0/\(total))…"

            // Fast single-slot `.cover` hydration in batches of 4; hero/logo/icon hydrate lazily when opening Game Details.
            let batchSize = 4
            var idx = 0
            while idx < candidates.count {
                if Task.isCancelled { break }
                let end = min(idx + batchSize, candidates.count)
                let slice = Array(candidates[idx..<end])
                idx = end

                let outcomes = await withTaskGroup(of: (String, ArtworkManager.CoverHydrationOutcome).self) { group in
                    for item in slice {
                        group.addTask {
                            let outcome = await artworkManager.scrapeCoverOnly(for: item, configs: configs)
                            return (item.id, outcome)
                        }
                    }
                    var results: [(String, ArtworkManager.CoverHydrationOutcome)] = []
                    for await pair in group {
                        results.append(pair)
                    }
                    return results
                }

                guard !Task.isCancelled else { break }
                var updatedCount = 0
                var signaturesChanged = false
                for (gameID, outcome) in outcomes {
                    switch outcome {
                    case .updated:
                        updatedCount += 1
                        self.artworkCheckedSignatureByGameID[gameID] = providerSig
                        signaturesChanged = true
                    case .definitiveNotFound:
                        self.artworkCheckedSignatureByGameID[gameID] = providerSig
                        signaturesChanged = true
                    case .transientFailure:
                        // Offline, timeout, rate-limit, or 5xx: leave unchecked so next launch retries automatically!
                        break
                    }
                }
                if signaturesChanged {
                    self.persistArtworkCheckedSignatures()
                }

                completed += slice.count
                updatedSinceReload += updatedCount
                self.backgroundArtworkProgressText = "Fetching cover art (\(completed)/\(total))…"
                if updatedSinceReload >= 12 {
                    updatedSinceReload = 0
                    await self.reloadFromDatabase()
                }
            }

            if updatedSinceReload > 0 {
                await self.reloadFromDatabase()
            }
            self.backgroundArtworkProgressText = nil
            await self.refreshArtworkCacheUsage()
        }
    }

    func addFolder(url: URL, kind: LibraryFolderKind, systemHint: PlatformSystem? = nil) async {
        guard let repository else { return }
        let folder = LibraryFolder(path: url.path, kind: kind, systemHint: systemHint)
        do {
            try await repository.addLibraryFolder(folder)
            await reloadFromDatabase()
            await scanLibrary()
        } catch {
            self.errorMessage = "Could not add folder: \(error.localizedDescription)"
        }
    }

    func removeFolder(id: String) async {
        guard let repository else { return }
        // Preserve installations still covered by auto-detected Steam libraries even if a user
        // manually added and then removed an overlapping Steam path (computed off the main actor).
        let autoSteamCommons = await Task.detached(priority: .utility) {
            SteamLibraryScanner().discoverLibraryRoots().flatMap {
                SteamLibraryScanner.normalizedSteamCommonPaths(for: $0.path)
            }
        }.value
        do {
            try await repository.removeLibraryFolder(id: id, protectedRoots: autoSteamCommons)
            await reloadFromDatabase()
            await scanLibrary()
        } catch {
            self.errorMessage = "Could not remove folder: \(error.localizedDescription)"
        }
    }

    func toggleFavorite(gameID: String) async {
        guard let repository, let current = games.first(where: { $0.id == gameID }) else { return }
        do {
            try await repository.setFavorite(gameID: gameID, isFavorite: !current.game.isFavorite)
            await reloadFromDatabase()
        } catch {
            self.errorMessage = "Could not update favorite: \(error.localizedDescription)"
        }
    }

    func hideGame(gameID: String) async {
        guard let repository else { return }
        do {
            try await repository.hideGame(gameID: gameID)
            if selectedGameID == gameID {
                selectedGameID = nil
            }
            if openGameID == gameID {
                openGameID = nil
            }
            await reloadFromDatabase()
        } catch {
            self.errorMessage = "Could not remove game from library: \(error.localizedDescription)"
        }
    }

    /// Atomically saves per-game overrides and machine-local installation paths.
    /// Returns an error message string if persistence failed, or `nil` on success.
    func saveOverride(
        _ override: GameOverride,
        installationID: String?,
        customExecutablePath: String?,
        winePrefixPath: String?
    ) async -> String? {
        guard let repository else {
            return "Your library isn't available."
        }
        do {
            try await repository.saveOverrideAndLocalPaths(
                override,
                installationID: installationID,
                customExecutablePath: customExecutablePath,
                winePrefixPath: winePrefixPath
            )
            await reloadFromDatabase()
            await refreshSaveLocationStatus(forGameID: override.gameID)
            return nil
        } catch {
            let msg = "Could not save options: \(error.localizedDescription)"
            self.errorMessage = msg
            return msg
        }
    }

    /// Atomically resets per-game overrides and clears machine-local installation paths.
    /// Returns an error message string if persistence failed, or `nil` on success.
    func clearOverride(gameID: String, installationID: String?) async -> String? {
        guard let repository else {
            return "Your library isn't available."
        }
        do {
            try await repository.clearOverrideAndLocalPaths(
                gameID: gameID,
                installationID: installationID
            )
            await reloadFromDatabase()
            await refreshSaveLocationStatus(forGameID: gameID)
            return nil
        } catch {
            let msg = "Could not reset options: \(error.localizedDescription)"
            self.errorMessage = msg
            return msg
        }
    }

    // MARK: - Artwork Providers, Credentials & Cache

    /// Loads a remote candidate preview strictly through `ArtworkManager`'s guarded HTTPS client
    /// (redirect downgrade blocking + byte cap) and downsamples it via `CGImageSource` off-main-thread.
    func loadRemotePreviewImage(from url: URL, maxPixelSize: Int = 480) async -> NSImage? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        let cacheKey = "remote-preview|\(url.absoluteString)|\(maxPixelSize)"
        if let cached = LocalImageCache.shared.cachedImage(forKey: cacheKey) {
            return cached
        }
        guard let artworkManager else { return nil }
        do {
            let data = try await artworkManager.fetchPreviewImageData(from: url, maxBytes: 6 * 1024 * 1024)
            return await LocalImageCache.shared.decodeDownsampledThumbnail(
                from: data,
                cacheKey: cacheKey,
                maxPixelSize: maxPixelSize
            )
        } catch {
            return nil
        }
    }

    func fetchArtworkCandidates(for game: LibraryGame, slot: ArtworkSlot) async -> ArtworkFetchReport {
        guard let artworkManager else {
            return ArtworkFetchReport(candidates: [], providerErrors: [:])
        }
        return await artworkManager.fetchCandidates(for: game, slot: slot, configs: artworkProviderConfigs)
    }

    func applyArtworkCandidate(_ candidate: ArtworkCandidate, for game: LibraryGame, isUserOverride: Bool = true) async -> String? {
        guard let artworkManager else { return "Artwork manager is unavailable." }
        do {
            _ = try await artworkManager.applyCandidate(candidate, for: game, isUserOverride: isUserOverride)
            await reloadFromDatabase()
            await refreshArtworkCacheUsage()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func applyCustomArtworkFile(url: URL, for game: LibraryGame, slot: ArtworkSlot) async -> String? {
        guard let artworkManager else { return "Artwork manager is unavailable." }
        do {
            _ = try await artworkManager.applyCustomLocalImage(at: url, for: game, slot: slot)
            await reloadFromDatabase()
            await refreshArtworkCacheUsage()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func resetArtworkSlot(_ slot: ArtworkSlot, for game: LibraryGame) async -> String? {
        guard let artworkManager else { return "Artwork manager is unavailable." }
        do {
            _ = try await artworkManager.resetSlot(slot, for: game, configs: artworkProviderConfigs)
            await reloadFromDatabase()
            await refreshArtworkCacheUsage()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func scrapeArtwork(for game: LibraryGame) async -> ArtworkScrapeSummary? {
        guard let artworkManager else { return nil }
        isScrapingArtwork = true
        defer { isScrapingArtwork = false }
        let summary = await artworkManager.scrapeAllSlots(for: game, configs: artworkProviderConfigs, overwriteNonUser: true)
        await reloadFromDatabase()
        await refreshArtworkCacheUsage()
        return summary
    }

    func toggleArtworkProvider(_ id: ArtworkProviderID, enabled: Bool) {
        var next = artworkProviderConfigs
        if let idx = next.firstIndex(where: { $0.providerID == id }) {
            next[idx].isEnabled = enabled
            artworkProviderConfigs = next
        }
    }

    func moveArtworkProvider(_ id: ArtworkProviderID, offset: Int) {
        var next = artworkProviderConfigs
        guard let idx = next.firstIndex(where: { $0.providerID == id }), offset != 0 else { return }
        let showScreenScraper = hasBundledScreenScraperDevCreds || screenScraperUsername != nil
        let step = offset > 0 ? 1 : -1
        var dest = idx + step
        while next.indices.contains(dest) && next[dest].providerID == .screenScraper && !showScreenScraper {
            dest += step
        }
        guard next.indices.contains(dest), dest != idx else { return }
        let item = next.remove(at: idx)
        next.insert(item, at: dest)
        artworkProviderConfigs = next
    }

    func hasCredentials(for providerID: ArtworkProviderID) -> Bool {
        _ = credentialsRevision
        return providerCredentialStatus[providerID] ?? !providerID.requiresCredentials
    }

    private static func computeCredentialStatus(using store: any SecretStore) -> [ArtworkProviderID: Bool] {
        var map: [ArtworkProviderID: Bool] = [:]
        for id in ArtworkProviderID.allCases {
            switch id {
            case .local, .steamCDN, .libretroThumbnails, .userCustom:
                map[id] = true
            case .retroAchievements:
                map[id] = store.hasSecret(forAccount: KeychainAccount.retroAchievementsUsername)
                    && (store.hasSecret(forAccount: KeychainAccount.retroAchievementsToken)
                        || store.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey))
            case .steamGridDB:
                map[id] = store.hasSecret(forAccount: KeychainAccount.steamGridDBAPIKey)
            case .screenScraper:
                map[id] = store.hasSecret(forAccount: KeychainAccount.screenScraperUsername)
                    && store.hasSecret(forAccount: KeychainAccount.screenScraperPassword)
                    && ScreenScraperDeveloperCredentials.resolve(secrets: store) != nil
            case .igdb:
                map[id] = store.hasSecret(forAccount: KeychainAccount.igdbClientID)
                    && store.hasSecret(forAccount: KeychainAccount.igdbClientSecret)
            }
        }
        return map
    }

    /// Validates ALL fields upfront before writing any item to Keychain, and rolls back prior items
    /// if a Keychain write fails partway through so partial credentials are never left behind.
    func saveSecrets(_ entries: [(account: String, value: String)]) -> String? {
        var cleaned: [(account: String, value: String)] = []
        cleaned.reserveCapacity(entries.count)
        for entry in entries {
            let trimmed = entry.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return "All required credential fields must be filled in."
            }
            cleaned.append((entry.account, trimmed))
        }
        var previousValues: [(account: String, value: String?)] = []
        var writtenAccounts: [String] = []
        do {
            // Read all prior values BEFORE writing anything so a Keychain read error aborts cleanly
            // instead of treating an unreadable item as absent during rollback.
            for item in cleaned {
                let prior = try secretStore.secret(forAccount: item.account)
                previousValues.append((item.account, prior))
            }
            for item in cleaned {
                try secretStore.setSecret(item.value, forAccount: item.account)
                writtenAccounts.append(item.account)
            }
            refreshCredentialState()
            if cleaned.contains(where: { $0.account == KeychainAccount.steamWebAPIKey }) {
                Task { await refreshAchievementsFromDB() }
            }
            return nil
        } catch {
            // Roll back any already-written items in this batch to preserve all-or-nothing semantics.
            for (account, prior) in previousValues where writtenAccounts.contains(account) {
                if let prior {
                    try? secretStore.setSecret(prior, forAccount: account)
                } else {
                    try? secretStore.deleteSecret(forAccount: account)
                }
            }
            refreshCredentialState()
            return error.localizedDescription
        }
    }

    private func refreshCredentialState() {
        providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
        hasSteamWebAPIKey = secretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
        hasSteamQRSession = secretStore.hasSecret(forAccount: KeychainAccount.steamAccessToken)
            || secretStore.hasSecret(forAccount: KeychainAccount.steamRefreshToken)
        steamAccountName = try? secretStore.secret(forAccount: KeychainAccount.steamAccountName)
        screenScraperUsername = try? secretStore.secret(forAccount: KeychainAccount.screenScraperUsername)
        credentialsRevision += 1
    }

    func beginSteamQRLogin() async throws -> SteamQRChallenge {
        try await steamClient.beginQRAuthSession()
    }

    func pollSteamQRLogin(challenge: SteamQRChallenge) async throws -> SteamQRPollOutcome {
        try await steamClient.pollQRAuthSession(challenge: challenge)
    }

    /// Persists Steam QR tokens to Keychain atomically via `SteamCredentialCoordinator` and returns an
    /// error string if Keychain storage fails (so callers never falsely display "Signed in!" or mix accounts).
    @discardableResult
    func completeSteamQRLogin(tokens: SteamAuthTokens) async -> String? {
        let previousSteamID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try steamCredentialCoordinator.saveQRSession(
                steamID64: tokens.steamID64,
                accountName: tokens.accountName,
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken
            )
        } catch {
            refreshCredentialState()
            return "Couldn't save your Steam sign-in. Try again."
        }
        let switchedAccount = !previousSteamID.isEmpty && previousSteamID != tokens.steamID64
        steamID64 = tokens.steamID64
        steamSessionExpired = false
        if switchedAccount {
            achievementsAccountEpoch += 1
            gameAchievementsByGameID.removeAll()
            gameAchievementErrorByGameID.removeAll()
            achievementSummariesByGameID.removeAll()
            achievementFeed.removeAll()
            achievementKPIs = AchievementKPIs()
        }
        refreshCredentialState()
        Task { [weak self] in
            guard let self else { return }
            _ = await self.syncOwnedSteamGames()
            await self.syncAllAchievements()
            if self.hasCompletedOnboarding && self.autoInstallMissingRuntimes {
                await self.autoInstallMissingDependenciesInBackground(for: [], includeWindowsSteam: true)
            }
        }
        return nil
    }

    /// Saves a manual Steam Web API key cleanly via `SteamCredentialCoordinator`, clearing any stale QR
    /// tokens atomically under the same lock that serializes background token refreshes.
    @discardableResult
    func completeSteamAPIKeyLogin(steamID64 newSteamID: String, apiKey: String) -> String? {
        let trimmedID = newSteamID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try steamCredentialCoordinator.saveWebAPIKeySession(steamID64: trimmedID, apiKey: trimmedKey)
        } catch {
            refreshCredentialState()
            return error.localizedDescription
        }
        let previousSteamID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        steamID64 = trimmedID
        steamSessionExpired = false
        if !previousSteamID.isEmpty && previousSteamID != trimmedID {
            achievementsAccountEpoch += 1
            gameAchievementsByGameID.removeAll()
            gameAchievementErrorByGameID.removeAll()
            achievementSummariesByGameID.removeAll()
            achievementFeed.removeAll()
            achievementKPIs = AchievementKPIs()
        }
        refreshCredentialState()
        Task { [weak self] in
            guard let self else { return }
            _ = await self.syncOwnedSteamGames()
            await self.syncAllAchievements()
        }
        return nil
    }

    @discardableResult
    func signOutSteam() -> String? {
        let signedOutAccountID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        var signOutErrorMessage: String?
        do {
            try steamCredentialCoordinator.signOutSteam()
        } catch {
            signOutErrorMessage = "Couldn't remove all Steam sign-in data. Try signing out again."
        }
        refreshCredentialState()
        if let signOutErrorMessage {
            errorMessage = signOutErrorMessage
            // If any Steam secret still remains in Keychain, do not falsely pretend sign-out succeeded.
            if hasSteamQRSession || hasSteamWebAPIKey {
                return signOutErrorMessage
            }
        }
        steamID64 = ""
        steamSessionExpired = false
        achievementsAccountEpoch += 1
        gameAchievementsByGameID.removeAll()
        gameAchievementErrorByGameID.removeAll()
        achievementSummariesByGameID.removeAll()
        achievementFeed.removeAll()
        achievementKPIs = AchievementKPIs()
        refreshCredentialState()
        Task { [weak self] in
            guard let self else { return }
            if let repository = self.repository {
                try? await repository.clearUninstalledOwnedSteamGames(
                    forAccountID: signedOutAccountID.isEmpty ? nil : signedOutAccountID
                )
            }
            await self.reloadFromDatabase()
            await self.refreshAchievementsFromDB()
        }
        return signOutErrorMessage
    }

    func signInScreenScraper(
        username: String,
        password: String,
        customDevID: String? = nil,
        customDevPassword: String? = nil
    ) async -> String? {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPass = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty, !trimmedPass.isEmpty else {
            return "Enter both your ScreenScraper username and password."
        }

        let trimmedDevID = customDevID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDevPass = customDevPassword?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveDevPair: ScreenScraperDeveloperCredentials.Pair?
        if let trimmedDevID, let trimmedDevPass, !trimmedDevID.isEmpty, !trimmedDevPass.isEmpty {
            effectiveDevPair = ScreenScraperDeveloperCredentials.Pair(
                devID: trimmedDevID,
                devPassword: trimmedDevPass,
                isBundled: false
            )
        } else {
            effectiveDevPair = ScreenScraperDeveloperCredentials.resolve(secrets: secretStore)
        }

        // Verify BEFORE writing Keychain so a failed retry NEVER destroys previously working credentials,
        // and self-builds without developer keys report an honest error instead of falsely saying "Connected".
        let verification = await ScreenScraperArtworkProvider.verifyAccount(
            username: trimmedUser,
            password: trimmedPass,
            devCredentials: effectiveDevPair
        )
        switch verification {
        case .verified:
            break
        case .invalidCredentials:
            return "ScreenScraper rejected that username or password."
        case .missingDeveloperCredentials:
            return "ScreenScraper isn't enabled in this build yet."
        case let .unreachable(reason):
            return reason
        }

        var pairs: [(account: String, value: String)] = [
            (KeychainAccount.screenScraperUsername, trimmedUser),
            (KeychainAccount.screenScraperPassword, trimmedPass),
        ]
        if let trimmedDevID, let trimmedDevPass, !trimmedDevID.isEmpty, !trimmedDevPass.isEmpty {
            pairs.append((KeychainAccount.screenScraperDevID, trimmedDevID))
            pairs.append((KeychainAccount.screenScraperDevPassword, trimmedDevPass))
        }
        if let err = saveSecrets(pairs) {
            return err
        }
        toggleArtworkProvider(.screenScraper, enabled: true)
        refreshCredentialState()
        startBackgroundArtworkHydrationIfNeeded(forceRetryAttempted: true)
        return nil
    }

    func deleteSecrets(forAccounts accounts: [String]) -> String? {
        var failed = false
        for account in accounts {
            do {
                try secretStore.deleteSecret(forAccount: account)
            } catch {
                failed = true
            }
        }
        refreshCredentialState()
        if accounts.contains(KeychainAccount.steamWebAPIKey)
            || accounts.contains(KeychainAccount.steamAccessToken)
            || accounts.contains(KeychainAccount.steamRefreshToken) {
            Task { await refreshAchievementsFromDB() }
        }
        return failed ? "Couldn't remove saved sign-in data." : nil
    }

    // MARK: - Execution Engine, Runtimes & Steam Sync

    func activeSession(for gameID: String) -> ActiveSessionState? {
        activeSessionsByGameID[gameID]
    }

    func resolvedRunnerID(for system: PlatformSystem) -> RunnerID {
        switch system {
        case .macOS: return .nativeMacOS
        case .windows: return .windowsProton
        default:
            if let preferred = preferredEmulatorBySystem[system],
               EmulatorSuggestionCatalog.isSupported(preferred, for: system) {
                return preferred
            }
            let options = EmulatorSuggestionCatalog.options(for: system)
            if let installedOption = options.first(where: { isEmulatorInstalled($0.suggestion.runnerID) }) {
                return installedOption.suggestion.runnerID
            }
            return EmulatorSuggestionCatalog.recommendedRunnerID(for: system)
        }
    }

    func resolvedRunnerID(for game: LibraryGame) -> RunnerID {
        if let explicit = game.override?.runnerID {
            return explicit
        }
        if let inst = preferredInstallation(for: game) {
            switch inst.buildVariant {
            case .macOS: return .nativeMacOS
            case .windows: return .windowsProton
            case .rom: break
            }
        }
        if let profileRunner = profileStore.mergedProfile(for: game.game)?.runnerID {
            return profileRunner
        }
        return resolvedRunnerID(for: game.game.platformSystem)
    }

    func preferredEmulator(for system: PlatformSystem) -> RunnerID? {
        preferredEmulatorBySystem[system]
    }

    func setPreferredEmulator(_ runnerID: RunnerID?, for system: PlatformSystem) {
        if let runnerID, EmulatorSuggestionCatalog.isSupported(runnerID, for: system) {
            preferredEmulatorBySystem[system] = runnerID
        } else {
            preferredEmulatorBySystem.removeValue(forKey: system)
        }
        let encoded = Dictionary(
            uniqueKeysWithValues: preferredEmulatorBySystem.map { ($0.key.rawValue, $0.value.rawValue) }
        )
        UserDefaults.standard.set(encoded, forKey: Self.preferredEmulatorsKey)
    }

    func setRunnerOverride(_ runnerID: RunnerID?, for game: LibraryGame) async -> String? {
        let existing = game.override
        return await saveOverride(
            GameOverride(
                id: existing?.id ?? UUID().uuidString.lowercased(),
                syncID: existing?.syncID ?? UUID().uuidString.lowercased(),
                gameID: game.id,
                preferredBuild: existing?.preferredBuild,
                runnerID: runnerID,
                displayPolicy: existing?.displayPolicy,
                launchArgs: existing?.launchArgs ?? [],
                envVars: existing?.envVars ?? [:],
                customSavePaths: existing?.customSavePaths ?? []
            ),
            installationID: nil, customExecutablePath: nil, winePrefixPath: nil
        )
    }

    func emulatorOptions(for system: PlatformSystem) -> [ConsoleEmulatorOption] {
        EmulatorSuggestionCatalog.options(for: system)
    }

    func isEmulatorInstalled(_ runnerID: RunnerID) -> Bool {
        runtimeSummaries.first(where: { $0.runnerID == runnerID })?.status.isReady ?? false
    }

    func effectiveDisplayPolicy(for game: LibraryGame) -> DisplayPolicy {
        game.override?.displayPolicy ?? defaultDisplayPolicy(for: game)
    }

    /// How a game opens without a choice of its own: as its compatibility profile recommends, or as Settings says.
    func defaultDisplayPolicy(for game: LibraryGame) -> DisplayPolicy {
        profileStore.mergedProfile(for: game.game)?.displayPolicy ?? globalDisplayPolicy
    }

    /// Selects the active installation honoring per-game override, game preference, and compatibility profile `preferredBuild`.
    func preferredInstallation(for libraryGame: LibraryGame) -> GameInstallation? {
        guard libraryGame.installations.count > 1 else {
            return libraryGame.primaryInstallation
        }
        if libraryGame.override?.preferredBuild != nil || libraryGame.game.preferredBuild != .auto {
            return libraryGame.primaryInstallation
        }
        if let profilePref = profileStore.mergedProfile(for: libraryGame.game)?.preferredBuild,
           profilePref != .auto,
           let match = libraryGame.installation(for: profilePref) {
            return match
        }
        return libraryGame.primaryInstallation
    }

    func resolvedDisplayPolicy(for game: LibraryGame) -> ResolvedDisplayPolicy {
        DisplayPolicyEngine.resolve(
            requested: effectiveDisplayPolicy(for: game),
            runnerID: resolvedRunnerID(for: game),
            windowControl: presentationSettings.canControlWindows
        )
    }

    func refreshActiveSessions() async {
        if let sessionMonitor {
            let live = await sessionMonitor.currentActiveSessions()
            activeSessionsByGameID = Dictionary(
                live.map { ($0.gameID, $0) },
                uniquingKeysWith: { existing, _ in existing }
            )
            pendingRecoveryLockedGameIDs = await sessionMonitor.pendingRecoveryLockedGameIDs()
            presentation.update(activeSessions: live)
        }
        await refreshSharedLockedGameIDs()
    }

    func flushSessionTimestampsForTermination() async {
        await sessionMonitor?.flushActiveSessionTimestamps()
    }

    var currentAppRuntimeSettings: AppRuntimeSettings {
        AppRuntimeSettings(
            paths: paths,
            globalDisplayPolicy: globalDisplayPolicy,
            screenMetrics: WorkspaceSessionBridgeImpl.currentMainScreenMetrics(),
            windowControlEnabled: presentationSettings.canControlWindows,
            retroAchievementsHardcore: retroAchievementsHardcore
        )
    }

    func refreshRuntimes() async {
        guard let runtimeManager else { return }
        runtimeSummaries = await runtimeManager.inspectAllRuntimes()
        installedRetroArchCores = Set(await runtimeManager.installedRetroArchCoreNames())
        depotDownloaderStatus = await runtimeManager.resolveDepotDownloaderBinary()
        await refreshRuntimeConfigurationReports()
    }

    func refreshRuntimeConfigurationReports() async {
        let summaries = runtimeSummaries
        let depotStatus = depotDownloaderStatus
        let settings = currentAppRuntimeSettings
        let configService = runtimeConfigService
        let reports = await Task.detached(priority: .utility) {
            configService.describeAll(
                summaries: summaries,
                depotDownloaderStatus: depotStatus,
                settings: settings
            )
        }.value
        runtimeConfigurationsByID = reports
    }

    /// Coalesces rapid setting changes into a single serialized background pass so concurrent
    /// INI/CFG/JSON merges never race each other or recreate deleted data during uninstall/storage switches.
    func scheduleManagedRuntimeReconfiguration() {
        guard runtimeManager != nil else { return }
        runtimeReconfigPending = true
        guard runtimeReconfigTask == nil else { return }
        runtimeReconfigTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.runtimeReconfigTask = nil }
            while self.runtimeReconfigPending {
                self.runtimeReconfigPending = false
                if self.isChangingRuntimeLocation {
                    break
                }
                await self.applyManagedRuntimeConfigurations()
            }
        }
    }

    func applyManagedRuntimeConfigurations(bypassLocationChangeGuard: Bool = false) async {
        guard runtimeManager != nil, (bypassLocationChangeGuard || !isChangingRuntimeLocation) else { return }
        let settings = currentAppRuntimeSettings
        let summaries = runtimeSummaries
        let depotStatus = depotDownloaderStatus
        let configService = runtimeConfigService
        let updated = await Task.detached(priority: .utility) {
            configService.applyToConfiguredRuntimes(
                summaries: summaries,
                depotDownloaderStatus: depotStatus,
                settings: settings
            )
        }.value
        runtimeConfigurationsByID = updated
    }

    func syncOutdatedManagedRuntimeConfigurations() async {
        let hasOutdated = runtimeConfigurationsByID.values.contains { $0.needsReconfiguration }
        if hasOutdated {
            await applyManagedRuntimeConfigurations()
        }
    }

    @discardableResult
    func reapplyRuntimeConfiguration(id: String) async -> String {
        guard !isChangingRuntimeLocation else {
            return "Wait for the storage location change to finish before configuring runtimes."
        }
        guard paths.isStorageRootAvailable else {
            return "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
        }
        let label = Self.friendlyRuntimeName(for: id)
        let managedID = RuntimeRegistry.canonicalManagedID(for: id)
        let status: RuntimeStatus?
        if id == "depotdownloader-arm64" {
            status = depotDownloaderStatus
        } else {
            status = runtimeSummaries.first { $0.runnerID.rawValue == id }?.status
        }
        let installedPath: String?
        let installedVersion: String?
        let installedSource: RuntimeSource?
        if case let .ready(ver, path, src, _) = status {
            installedPath = path
            installedVersion = ver
            installedSource = src
        } else {
            installedPath = nil
            installedVersion = nil
            installedSource = nil
        }
        let settings = currentAppRuntimeSettings
        let configService = runtimeConfigService
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try configService.apply(
                    runtimeID: managedID,
                    settings: settings,
                    installedRuntimePath: installedPath,
                    installedVersion: installedVersion,
                    installedSource: installedSource
                )
            }.value
            lastInstallConfigurationErrorByID.removeValue(forKey: id)
            lastInstallConfigurationErrorByID.removeValue(forKey: managedID)
            await refreshRuntimeConfigurationReports()
            return "Applied configuration for \(label)."
        } catch {
            let msg = "Couldn't configure \(label): \(error.localizedDescription)"
            lastInstallConfigurationErrorByID[id] = PendingRuntimeConfigRetry(
                storageRootPath: paths.dataRoot.standardizedFileURL.path,
                installedPath: installedPath,
                source: installedSource,
                message: error.localizedDescription
            )
            errorMessage = msg
            return msg
        }
    }

    @discardableResult
    func removeOrphanedManagedRuntimeData(id: String) async -> String {
        guard !isChangingRuntimeLocation else {
            return "Wait for the storage location change to finish."
        }
        guard activeSessionsByGameID.isEmpty else {
            return "Quit running games before removing emulator data."
        }
        let label = Self.friendlyRuntimeName(for: id)
        let managedID = RuntimeRegistry.canonicalManagedID(for: id)
        let protectedPaths = await protectedManagedDataPaths()
        do {
            try runtimeConfigService.removeManagedData(
                runtimeID: managedID,
                paths: paths,
                protectedPaths: protectedPaths
            )
            await refreshRuntimeConfigurationReports()
            return "Removed managed data for \(label)."
        } catch {
            let msg = "Couldn't remove managed data for \(label): \(error.localizedDescription)"
            errorMessage = msg
            return msg
        }
    }

    private func protectedManagedDataPaths() async -> [URL] {
        var protected: [URL] = []
        if let vaultRoot = await saveVaultManager?.currentVaultRoot() {
            protected.append(vaultRoot)
        }
        if let customVault = customSaveVaultPath, !customVault.isEmpty {
            protected.append(URL(fileURLWithPath: customVault, isDirectory: true))
        }
        return protected
    }

    func refreshStorageLocationUsage() async {
        storageUsageGeneration += 1
        let gen = storageUsageGeneration
        let currentPaths = paths
        let vaultRoot = await saveVaultManager?.currentVaultRoot() ?? currentPaths.defaultSaveVaultDirectory
        let usage = await Task.detached(priority: .utility) {
            StorageLocationUsage.measure(paths: currentPaths, saveVaultRoot: vaultRoot)
        }.value
        guard gen == storageUsageGeneration else { return }
        storageLocationUsage = usage
    }

    func rollbackRuntime(runtimeID: String) async -> String {
        guard !isChangingRuntimeLocation else {
            return "Wait for runtime location change to finish before rolling back."
        }
        guard let runtimeManager else { return "Runtime manager is unavailable." }
        let runnerKey = Self.runnerKey(forCatalogID: runtimeID)
        guard inFlightRuntimeInstallTasks[runnerKey] == nil && inFlightRuntimeInstallTasks[runtimeID] == nil else {
            return "Wait for \(Self.friendlyRuntimeName(for: runtimeID)) to finish installing before rolling back."
        }
        let label = Self.friendlyRuntimeName(for: runtimeID)
        do {
            let target = try await runtimeManager.rollback(runtimeID: runtimeID)
            await refreshRuntimes()
            await refreshSingleRuntimeUpdateInfo(id: runnerKey)
            return "Rolled back \(label) to version \(target)."
        } catch {
            return error.localizedDescription
        }
    }

    private enum LaunchExecutionResult {
        case launched
        case needsExecutableSelection(AmbiguousExecutablePrompt)
        case failed(String)
        case cancelled
    }

    /// Launches a game through its resolved `GameRunner` and `ProcessSessionMonitor`.
    /// When the game's runtime or RetroArch core isn't installed yet, opens the live "Preparing to Play"
    /// preparation UI to download, verify, install everything, and then launch automatically.
    /// Returns a human-readable error/status note if launch could not proceed, or `nil` on success.
    func launchGame(_ libraryGame: LibraryGame, autoConfirmPreparation: Bool = false) async -> String? {
        guard !isChangingRuntimeLocation else {
            return "Wait for the storage location change to finish before launching games."
        }
        guard !launchingGameIDs.contains(libraryGame.id) else { return nil }
        guard installingGameID != libraryGame.id else { return nil }
        guard activeLaunchPreparation == nil else { return nil }
        guard let runnerRegistry, let sessionMonitor else {
            return "Lar Games couldn't open your library. Quit and reopen the app."
        }
        guard let installation = preferredInstallation(for: libraryGame) else {
            return await presentInstallSheet(for: libraryGame)
        }
        if shouldAskForWindowControl(launching: libraryGame) {
            windowControlPromptGame = libraryGame
            return nil
        }

        // Reserve launch slot BEFORE the first `await` to eliminate double-click reentrancy races.
        launchingGameIDs.insert(libraryGame.id)
        var handoffToPreparation = false
        defer {
            if !handoffToPreparation {
                launchingGameIDs.remove(libraryGame.id)
            }
        }

        let mergedProfile = profileStore.mergedProfile(for: libraryGame.game)
        let preferredSystemRunner = preferredEmulatorBySystem[libraryGame.game.platformSystem]
            ?? (libraryGame.game.platformSystem.isEmulated ? resolvedRunnerID(for: libraryGame.game.platformSystem) : nil)
        guard let runner = runnerRegistry.resolveRunner(
            for: libraryGame.game,
            installation: installation,
            override: libraryGame.override,
            profile: mergedProfile,
            preferredSystemRunnerID: preferredSystemRunner
        ) else {
            return "No compatible runner found for \(libraryGame.game.platformSystem.displayName)."
        }

        let portableDriveDisconnected = paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable
        if portableDriveDisconnected && runner.id != .nativeMacOS {
            return "Your App Storage Location isn't available. Reconnect the drive or choose another location in Settings → Storage."
        }
        if !portableDriveDisconnected && runner.id != .nativeMacOS {
            let status = await runner.runtimeStatus()
            let steps = await buildLaunchPreparationSteps(
                for: libraryGame,
                runner: runner,
                status: status
            )

            if !steps.isEmpty {
                let emulatorOptions = libraryGame.game.platformSystem.isEmulated
                    ? EmulatorSuggestionCatalog.options(for: libraryGame.game.platformSystem)
                    : []
                // All emulator runtimes are user-chosen suggestions: ALWAYS present the choice/confirmation
                // sheet before downloading an emulator so the user picks which option they want.
                let startImmediately = !runner.id.isEmulator && (autoConfirmPreparation || autoInstallMissingRuntimes)
                handoffToPreparation = true
                launchingGameIDs.remove(libraryGame.id)
                presentLaunchPreparation(
                    game: libraryGame,
                    installation: installation,
                    runner: runner,
                    mergedProfile: mergedProfile,
                    steps: steps,
                    availableEmulators: emulatorOptions,
                    startImmediately: startImmediately
                )
                return nil
            }
        }

        let result = await executePreparedLaunch(
            libraryGame: libraryGame,
            installation: installation,
            runner: runner,
            mergedProfile: mergedProfile,
            sessionMonitor: sessionMonitor
        )
        switch result {
        case .launched, .cancelled:
            return nil
        case let .needsExecutableSelection(prompt):
            ambiguousExecutablePrompt = prompt
            return nil
        case let .failed(msg):
            return msg
        }
    }

    private func buildLaunchPreparationSteps(
        for libraryGame: LibraryGame,
        runner: any GameRunner,
        status: RuntimeStatus
    ) async -> [LaunchPreparationStep] {
        var steps: [LaunchPreparationStep] = []
        let canInstallInApp: Bool = {
            if runner.id.isEmulator { return true }
            if runner.id == .windowsProton { return hostCapabilities.supportsWindowsARM64Runtime }
            return false
        }()

        if !status.isReady, canInstallInApp {
            if case .unsupportedHost = status {
                // Unsupported macOS version — let direct launch surface the clear host error.
            } else {
                let rtID = runner.id.rawValue
                let friendlyName = Self.friendlyRuntimeName(for: rtID)
                let subtitle: String
                if let suggestion = EmulatorSuggestionCatalog.suggestion(for: runner.id),
                   case .externalReleasesPage = suggestion.upstreamSource {
                    subtitle = "Opens \(friendlyName)'s official releases page so you can place it in /Applications."
                } else {
                    subtitle = "Downloads, verifies, and installs \(friendlyName) inside Lar Games."
                }
                steps.append(LaunchPreparationStep(
                    id: "runtime:\(rtID)",
                    title: "Install \(friendlyName)",
                    subtitle: subtitle,
                    kind: .runtime(id: rtID),
                    status: .pending
                ))
            }
        }

        if runner.id == .retroArch,
           let coreFilename = RetroArchRunner.coreFilename(for: libraryGame.game.platformSystem) {
            let resolvedCore = await runtimeManager?.resolveRetroArchCorePath(coreName: coreFilename)
            if resolvedCore == nil {
                let coreTitle = Self.friendlyCoreName(for: coreFilename)
                steps.append(LaunchPreparationStep(
                    id: "core:\(coreFilename)",
                    title: "Install \(coreTitle)",
                    subtitle: "Emulator core for \(libraryGame.game.platformSystem.displayName).",
                    kind: .retroArchCore(system: libraryGame.game.platformSystem, coreFilename: coreFilename),
                    status: .pending
                ))
            }
        }

        guard !steps.isEmpty else { return [] }
        let displayName = effectiveDisplayPolicy(for: libraryGame).title
        steps.append(LaunchPreparationStep(
            id: "launch:\(libraryGame.id)",
            title: "Launch \(libraryGame.game.title)",
            subtitle: "Opens in \(displayName) mode.",
            kind: .launch,
            status: .pending
        ))
        return steps
    }

    private func presentLaunchPreparation(
        game: LibraryGame,
        installation: GameInstallation,
        runner: any GameRunner,
        mergedProfile: CompatibilityProfile?,
        steps: [LaunchPreparationStep],
        availableEmulators: [ConsoleEmulatorOption] = [],
        startImmediately: Bool
    ) {
        activeLaunchPreparationTask?.cancel()
        activeLaunchPreparationInstallKeys.removeAll()
        let prepID = UUID()
        pendingLaunchPrepExecution = (prepID, game, installation, runner, mergedProfile, steps)
        activeLaunchPreparation = GameLaunchPreparation(
            id: prepID,
            game: game,
            steps: steps,
            phase: startImmediately ? .preparing : .awaitingConfirmation,
            availableEmulators: availableEmulators,
            selectedRunnerID: runner.id,
            manualDownloadURL: nil
        )
        if startImmediately {
            runLaunchPreparation(prepID: prepID)
        }
    }

    /// Switches the chosen suggested emulator inside the Preparing to Play sheet before downloading/launching.
    func selectLaunchPreparationEmulator(_ runnerID: RunnerID) {
        guard var current = activeLaunchPreparation,
              let pending = pendingLaunchPrepExecution,
              current.id == pending.prepID,
              current.phase == .awaitingConfirmation || current.phase == .cancelled || current.phase.isFailed,
              let newRunner = runnerRegistry?.runner(for: runnerID)
        else { return }

        current.selectedRunnerID = runnerID
        current.manualDownloadURL = nil
        current.phase = .awaitingConfirmation
        let prepID = current.id
        activeLaunchPreparation = current

        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await newRunner.runtimeStatus()
            var steps = await self.buildLaunchPreparationSteps(
                for: pending.game,
                runner: newRunner,
                status: status
            )
            if steps.isEmpty {
                let displayName = self.effectiveDisplayPolicy(for: pending.game).title
                steps = [
                    LaunchPreparationStep(
                        id: "launch:\(pending.game.id)",
                        title: "Launch \(pending.game.game.title)",
                        subtitle: "Opens with \(newRunner.displayName) in \(displayName) mode.",
                        kind: .launch,
                        status: .pending
                    ),
                ]
            }
            guard var latest = self.activeLaunchPreparation, latest.id == prepID else { return }
            latest.steps = steps
            latest.selectedRunnerID = runnerID
            self.activeLaunchPreparation = latest
            self.pendingLaunchPrepExecution = (
                prepID,
                pending.game,
                pending.installation,
                newRunner,
                pending.mergedProfile,
                steps
            )
        }
    }

    func confirmAndStartLaunchPreparation() {
        guard let pending = pendingLaunchPrepExecution,
              activeLaunchPreparation?.id == pending.prepID,
              activeLaunchPreparation?.phase == .awaitingConfirmation else { return }
        if pending.runner.id.isEmulator {
            setPreferredEmulator(pending.runner.id, for: pending.game.game.platformSystem)
            if pending.game.override?.runnerID != nil && pending.game.override?.runnerID != pending.runner.id {
                Task { _ = await setRunnerOverride(pending.runner.id, for: pending.game) }
            }
        }
        setPreparationPhase(prepID: pending.prepID, phase: .preparing)
        runLaunchPreparation(prepID: pending.prepID)
    }

    private func runLaunchPreparation(prepID: UUID) {
        guard let pending = pendingLaunchPrepExecution, pending.prepID == prepID else { return }
        let game = pending.game
        let installation = pending.installation
        let runner = pending.runner
        let mergedProfile = pending.mergedProfile
        let steps = pending.steps

        activeLaunchPreparationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeLaunchPreparation?.id == prepID {
                    self.activeLaunchPreparationInstallKeys.removeAll()
                }
            }

            for idx in steps.indices {
                guard !Task.isCancelled, self.activeLaunchPreparation?.id == prepID else { return }
                let step = steps[idx]

                switch step.kind {
                case let .runtime(runtimeID):
                    self.activeLaunchPreparationInstallKeys.insert(runtimeID)
                    let initialProg = self.activeRuntimeInstalls[runtimeID] ?? RuntimeInstallProgress(
                        runtimeID: runtimeID,
                        displayName: Self.friendlyRuntimeName(for: runtimeID),
                        message: "Checking latest release…",
                        fractionCompleted: nil,
                        stage: "Checking",
                        operation: .install
                    )
                    self.updatePreparationStep(prepID: prepID, index: idx, status: .active(initialProg))

                    let subID = self.subscribeRuntimeProgress(for: runtimeID) { [weak self] prog in
                        self?.updatePreparationStep(prepID: prepID, index: idx, status: .active(prog))
                    }
                    let msg = await self.installOrUpdateRuntime(id: runtimeID, suppressGlobalError: true)
                    self.unsubscribeRuntimeProgress(for: runtimeID, token: subID)
                    if self.activeLaunchPreparation?.id == prepID {
                        self.activeLaunchPreparationInstallKeys.remove(runtimeID)
                    }

                    guard !Task.isCancelled, self.activeLaunchPreparation?.id == prepID else { return }
                    if let cfgRetry = self.lastInstallConfigurationErrorByID[runtimeID] {
                        let failMsg = "Installed \(Self.friendlyRuntimeName(for: runtimeID)), but configuration failed: \(cfgRetry.message)"
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .failed(failMsg))
                        self.setPreparationPhase(prepID: prepID, phase: .failed(stepKind: step.kind, message: failMsg))
                        return
                    }
                    let postStatus = await runner.runtimeStatus()
                    if postStatus.isReady {
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .completed)
                    } else {
                        if case let .manualRecommendation(_, pageURL, _) = self.runtimeUpdatesByID[runtimeID]?.state {
                            if var current = self.activeLaunchPreparation, current.id == prepID {
                                current.manualDownloadURL = pageURL
                                self.activeLaunchPreparation = current
                            }
                        } else if let fallbackURL = EmulatorSuggestionCatalog.suggestion(for: runner.id)?.releasesPageURL {
                            if var current = self.activeLaunchPreparation, current.id == prepID {
                                current.manualDownloadURL = fallbackURL
                                self.activeLaunchPreparation = current
                            }
                        }
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .failed(msg))
                        self.setPreparationPhase(prepID: prepID, phase: .failed(stepKind: step.kind, message: msg))
                        return
                    }

                case let .retroArchCore(system, coreFilename):
                    let key = "retroarch-core:\(coreFilename)"
                    self.activeLaunchPreparationInstallKeys.insert(key)
                    let initialProg = self.activeRuntimeInstalls[key] ?? RuntimeInstallProgress(
                        runtimeID: key,
                        displayName: Self.friendlyCoreName(for: coreFilename),
                        message: "Preparing \(system.displayName) core…",
                        fractionCompleted: nil,
                        stage: "Downloading",
                        operation: .coreInstall
                    )
                    self.updatePreparationStep(prepID: prepID, index: idx, status: .active(initialProg))

                    let subID = self.subscribeRuntimeProgress(for: key) { [weak self] prog in
                        self?.updatePreparationStep(prepID: prepID, index: idx, status: .active(prog))
                    }
                    let msg = await self.ensureRetroArchCoreInstalled(for: system, suppressGlobalError: true)
                    self.unsubscribeRuntimeProgress(for: key, token: subID)
                    if self.activeLaunchPreparation?.id == prepID {
                        self.activeLaunchPreparationInstallKeys.remove(key)
                    }

                    guard !Task.isCancelled, self.activeLaunchPreparation?.id == prepID else { return }
                    let corePresent = await self.runtimeManager?.resolveRetroArchCorePath(coreName: coreFilename) != nil
                    if corePresent {
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .completed)
                    } else {
                        let err = msg ?? "Could not install the \(system.displayName) core."
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .failed(err))
                        self.setPreparationPhase(prepID: prepID, phase: .failed(stepKind: step.kind, message: err))
                        return
                    }

                case .launch:
                    self.setPreparationPhase(prepID: prepID, phase: .launching)
                    self.updatePreparationStep(prepID: prepID, index: idx, status: .active(nil))
                    guard let sessionMonitor = self.sessionMonitor else {
                        let err = "Lar Games couldn't open your library. Quit and reopen the app."
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .failed(err))
                        self.setPreparationPhase(prepID: prepID, phase: .failed(stepKind: .launch, message: err))
                        return
                    }
                    self.launchingGameIDs.insert(game.id)
                    let launchResult = await self.executePreparedLaunch(
                        libraryGame: game,
                        installation: installation,
                        runner: runner,
                        mergedProfile: mergedProfile,
                        sessionMonitor: sessionMonitor
                    )
                    self.launchingGameIDs.remove(game.id)
                    guard !Task.isCancelled, self.activeLaunchPreparation?.id == prepID else { return }

                    switch launchResult {
                    case .launched:
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .completed)
                        self.setPreparationPhase(prepID: prepID, phase: .completed)
                        self.pendingLaunchPrepExecution = nil
                        try? await Task.sleep(for: .milliseconds(700))
                        if self.activeLaunchPreparation?.id == prepID {
                            self.activeLaunchPreparation = nil
                        }
                    case let .needsExecutableSelection(prompt):
                        // Dismiss preparation sheet first so SwiftUI cleanly presents the executable picker (zero sheet collision).
                        self.pendingLaunchPrepExecution = nil
                        self.activeLaunchPreparation = nil
                        try? await Task.sleep(for: .milliseconds(160))
                        self.ambiguousExecutablePrompt = prompt
                        return
                    case .cancelled:
                        self.pendingLaunchPrepExecution = nil
                        self.activeLaunchPreparation = nil
                        return
                    case let .failed(launchErr):
                        self.updatePreparationStep(prepID: prepID, index: idx, status: .failed(launchErr))
                        self.setPreparationPhase(prepID: prepID, phase: .failed(stepKind: .launch, message: launchErr))
                        return
                    }
                }
            }
        }
    }

    private func updatePreparationStep(prepID: UUID, index: Int, status: LaunchPreparationStepStatus) {
        guard var current = activeLaunchPreparation, current.id == prepID,
              index >= 0 && index < current.steps.count else { return }
        current.steps[index].status = status
        activeLaunchPreparation = current
    }

    private func setPreparationPhase(prepID: UUID, phase: LaunchPreparationPhase) {
        guard var current = activeLaunchPreparation, current.id == prepID else { return }
        current.phase = phase
        activeLaunchPreparation = current
    }

    func cancelLaunchPreparation() {
        // Once irreversible process dispatch is underway (`.launching`), do not pretend to cancel.
        if activeLaunchPreparation?.phase == .launching {
            return
        }
        activeLaunchPreparationTask?.cancel()
        activeLaunchPreparationTask = nil
        pendingLaunchPrepExecution = nil
        let keysToCancel = activeLaunchPreparationInstallKeys
        activeLaunchPreparationInstallKeys.removeAll()
        for key in keysToCancel {
            cancelRuntimeInstall(id: key)
        }
        activeLaunchPreparation = nil
    }

    func retryLaunchPreparation() {
        guard let game = activeLaunchPreparation?.game else { return }
        activeLaunchPreparationTask?.cancel()
        activeLaunchPreparationTask = nil
        pendingLaunchPrepExecution = nil
        activeLaunchPreparation = nil
        Task {
            // Explicit user retry always starts immediately without mutating user preferences. With everything installed by
            // now it launches without the sheet, so the game's page says why it couldn't.
            guard let note = await launchGame(game, autoConfirmPreparation: true) else { return }
            launchNotesByGameID[game.id] = note
            if !isCouchModeActive { open(game) }
        }
    }

    private func executePreparedLaunch(
        libraryGame: LibraryGame,
        installation: GameInstallation,
        runner: any GameRunner,
        mergedProfile: CompatibilityProfile?,
        sessionMonitor: ProcessSessionMonitor
    ) async -> LaunchExecutionResult {
        if Task.isCancelled { return .cancelled }

        // If a prior Install/Reinstall promoted THIS exact runtime (matching storage root, path, and source)
        // but failed post-install configuration, retry configuration BEFORE launching so neither Play nor
        // Preparing-to-Play Retry (including RetroArch core-only retry) can launch unconfigured, while
        // never silently opting an unrelated `/Applications` installation into isolation!
        let runnerKey = runner.id.rawValue
        let managedKey = runner.id.managedRuntimeID ?? runnerKey
        if let pending = lastInstallConfigurationErrorByID[runnerKey] ?? lastInstallConfigurationErrorByID[managedKey] {
            let currentRoot = paths.dataRoot.standardizedFileURL.path
            let currentStatus = await runner.runtimeStatus()
            let matchesPending: Bool
            if case let .ready(_, livePath, liveSource, _) = currentStatus {
                let pathMatches: Bool = {
                    guard let p = pending.installedPath else { return true }
                    if livePath == p { return true }
                    if liveSource == .managed {
                        let prefix = p.hasSuffix("/") ? p : p + "/"
                        return livePath.hasPrefix(prefix)
                    }
                    return false
                }()
                matchesPending = pending.storageRootPath == currentRoot
                    && (pending.source == nil || pending.source == liveSource)
                    && pathMatches
            } else {
                matchesPending = false
            }
            if matchesPending {
                let retryMsg = await reapplyRuntimeConfiguration(id: runnerKey)
                if lastInstallConfigurationErrorByID[runnerKey] != nil || lastInstallConfigurationErrorByID[managedKey] != nil {
                    return .failed(retryMsg)
                }
            } else {
                lastInstallConfigurationErrorByID.removeValue(forKey: runnerKey)
                lastInstallConfigurationErrorByID.removeValue(forKey: managedKey)
            }
        }

        presentation.prepare(game: libraryGame, cacheRoot: paths.artworkCacheDirectory)
        defer { presentation.endPreparing() }
        let requestedPolicy = effectiveDisplayPolicy(for: libraryGame)
        let credentialHandoff: RunnerCredentialHandoff?
        if runner.id == .retroArch, let achievementsService {
            credentialHandoff = await achievementsService.buildRetroArchCredentialHandoff(
                hardcoreEnabled: retroAchievementsHardcore
            )
        } else {
            credentialHandoff = nil
        }
        if Task.isCancelled { return .cancelled }

        do {
            var plan = try await runner.prepareLaunch(
                game: libraryGame.game,
                installation: installation,
                displayPolicy: requestedPolicy,
                profile: mergedProfile,
                override: libraryGame.override,
                credentialHandoff: credentialHandoff
            )
            if Task.isCancelled {
                if let ephem = plan.ephemeralSessionDirectory {
                    try? FileManager.default.removeItem(at: ephem)
                }
                return .cancelled
            }
            // Merge Ludusavi filesystem roots into LaunchPlan's protectedSaveRoots so cross-game locks
            // protect shared Ludusavi save paths as well as runner-declared paths!
            let fullSavePlan = await resolveSavePlan(for: libraryGame)
            if Task.isCancelled {
                if let ephem = plan.ephemeralSessionDirectory {
                    try? FileManager.default.removeItem(at: ephem)
                }
                return .cancelled
            }
            let mergedRoots = Array(Set(plan.protectedSaveRoots + fullSavePlan.specs.map(\.path))).sorted()
            if mergedRoots != plan.protectedSaveRoots {
                plan = LaunchPlan(
                    sessionID: plan.sessionID,
                    gameID: plan.gameID,
                    installationID: plan.installationID,
                    runnerID: plan.runnerID,
                    action: plan.action,
                    completionStrategy: plan.completionStrategy,
                    requestedDisplayPolicy: plan.requestedDisplayPolicy,
                    effectiveDisplayPolicy: plan.effectiveDisplayPolicy,
                    displayPolicySupport: plan.displayPolicySupport,
                    displayPolicyNote: plan.displayPolicyNote,
                    pinnedRuntimePath: plan.pinnedRuntimePath,
                    ephemeralSessionDirectory: plan.ephemeralSessionDirectory,
                    protectedSaveRoots: mergedRoots,
                    winePrefixPath: plan.winePrefixPath,
                    trackedExecutablePath: plan.trackedExecutablePath,
                    trackedBundleID: plan.trackedBundleID,
                    candidateExecutables: plan.candidateExecutables
                )
            }
            stoppedGameIDs.remove(libraryGame.id)
            presentation.begin(plan: plan, game: libraryGame, cacheRoot: paths.artworkCacheDirectory)
            do {
                _ = try await sessionMonitor.launch(plan: plan)
            } catch {
                presentation.launchFailed(sessionID: plan.sessionID)
                throw error
            }
            await refreshActiveSessions()
            presentation.launched(sessionID: plan.sessionID)
            return .launched
        } catch let RunnerError.ambiguousExecutable(candidates) {
            return .needsExecutableSelection(AmbiguousExecutablePrompt(
                game: libraryGame,
                installation: installation,
                candidates: candidates
            ))
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func makeRunnerRegistry(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths,
        hostCapabilities: HostCapabilities,
        profileStore: CompatibilityProfileStore,
        presentationSettings: PresentationSettings
    ) -> RunnerRegistry {
        RunnerRegistry(
            runtimeManager: runtimeManager,
            paths: paths,
            hostCapabilities: hostCapabilities,
            profileStore: profileStore,
            screenMetricsProvider: {
                await MainActor.run {
                    WorkspaceSessionBridgeImpl.currentMainScreenMetrics()
                }
            },
            windowControlProvider: {
                await MainActor.run {
                    presentationSettings.refreshPermission()
                    return presentationSettings.canControlWindows
                }
            }
        )
    }

    /// Asks once, before the first game that needs it. Never in Couch Mode, where a controller can't answer.
    private func shouldAskForWindowControl(launching game: LibraryGame) -> Bool {
        presentationSettings.refreshPermission()
        let policy = effectiveDisplayPolicy(for: game)
        // RetroArch places its own borderless window below the menu bar.
        let needsNoHelp = policy == .desktopWindow
            || (policy == .fullscreenWithMenuBar && resolvedRunnerID(for: game) == .retroArch)
        return presentationSettings.windowControl
            && !presentationSettings.isWindowControlGranted
            && !presentationSettings.hasAskedForWindowControl
            && !isCouchModeActive
            && !needsNoHelp
    }

    /// Allowing opens the macOS prompt, so the game waits for the next Play. Declining starts it right away.
    func answerWindowControlPrompt(for game: LibraryGame, allow: Bool) {
        windowControlPromptGame = nil
        presentationSettings.hasAskedForWindowControl = true
        if allow {
            WindowControlPermission.request()
        } else {
            Task { _ = await launchGame(game) }
        }
    }

    func confirmAmbiguousExecutable(prompt: AmbiguousExecutablePrompt, chosenPath: String) async {
        ambiguousExecutablePrompt = nil
        guard let repository else { return }
        do {
            try await repository.setCustomExecutablePath(installationID: prompt.installation.id, path: chosenPath)
            await reloadFromDatabase()
            if let refreshed = games.first(where: { $0.id == prompt.game.id }) {
                launchNotesByGameID[refreshed.id] = await launchGame(refreshed)
            }
        } catch {
            self.errorMessage = "Could not save chosen executable: \(error.localizedDescription)"
        }
    }

    func stopGame(_ gameID: String) async {
        stoppedGameIDs.insert(gameID)
        await sessionMonitor?.stopSession(gameID: gameID)
        await refreshActiveSessions()
    }

    func cancelLaunch(_ gameID: String, confirmAbort: Bool) async {
        await sessionMonitor?.cancelLaunchingUI(gameID: gameID, confirmAbortedByUser: confirmAbort)
        await refreshActiveSessions()
    }

    /// Why another game can't be installed now: one installs at a time, as a second would cancel the first.
    private var otherInstallNote: String? {
        installingGameID.map {
            "\(game(id: $0)?.game.title ?? "Another game") is still installing. Install this one when it’s done."
        }
    }

    func presentInstallSheet(for libraryGame: LibraryGame) async -> String? {
        if let note = otherInstallNote { return note }
        guard let appID = libraryGame.game.steamAppID else {
            return "Add local ROM or standalone macOS folders in Settings → Folders."
        }

        var supportedBuilds = libraryGame.game.supportedBuilds
        var isOfflineOrUnknown = false
        if supportedBuilds.isEmpty {
            if let support = try? await steamClient.fetchPlatformAvailability(appID: appID),
               !support.buildVariants.isEmpty {
                supportedBuilds = support.buildVariants
                try? await repository?.updateSupportedBuilds(gameID: libraryGame.id, builds: supportedBuilds)
                await reloadFromDatabase()
            } else {
                isOfflineOrUnknown = true
            }
        }

        let mergedProfile = profileStore.mergedProfile(for: libraryGame.game)
        let preferred = libraryGame.override?.preferredBuild
            ?? (libraryGame.game.preferredBuild != .auto ? libraryGame.game.preferredBuild : nil)
            ?? mergedProfile?.preferredBuild
            ?? .auto

        let defaultBuild: BuildVariant = {
            if !supportedBuilds.isEmpty {
                switch preferred {
                case .windows:
                    return supportedBuilds.contains(.windows) ? .windows : (supportedBuilds.first ?? .windows)
                case .macOS:
                    return supportedBuilds.contains(.macOS) ? .macOS : (supportedBuilds.first ?? .windows)
                case .auto:
                    if supportedBuilds.contains(.macOS) { return .macOS }
                    return supportedBuilds.contains(.windows) ? .windows : (supportedBuilds.first ?? .windows)
                }
            }
            switch preferred {
            case .windows: return .windows
            case .macOS: return .macOS
            case .auto: return .windows
            }
        }()

        // Another install may have begun while this one's versions were looked up.
        if let note = otherInstallNote { return note }
        installTerminalLines = []
        activeInstallPhase = .idle
        activeInstallSheet = InstallSheetContext(
            game: libraryGame,
            availableBuilds: supportedBuilds,
            defaultBuild: defaultBuild,
            isOfflineOrUnknown: isOfflineOrUnknown
        )
        return nil
    }

    func dismissInstallStatusBanner(for gameID: String) {
        let outcome = installStatusBannerByGameID.removeValue(forKey: gameID)
        if outcome == errorMessage { errorMessage = nil }
    }

    func startInstall(for libraryGame: LibraryGame, buildVariant: BuildVariant) {
        guard !isChangingRuntimeLocation else {
            let msg = "Wait for the storage location change to finish before installing games."
            installStatusBannerByGameID[libraryGame.id] = msg
            errorMessage = msg
            return
        }
        activeInstallTask?.cancel()
        runningInstall = activeInstallSheet
        let attemptID = UUID()
        activeInstallID = attemptID
        installingGameID = libraryGame.id
        activeInstallPhase = .running(attemptID)
        installTerminalLines = []
        installStatusBannerByGameID.removeValue(forKey: libraryGame.id)
        installProgressByGameID[libraryGame.id] = "Preparing installation…"
        installProgressFractionByGameID[libraryGame.id] = 0.05

        activeInstallTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.performInstall(libraryGame, preferredBuild: buildVariant, attemptID: attemptID)
            guard self.activeInstallID == attemptID else { return }
            self.installProgressByGameID.removeValue(forKey: libraryGame.id)
            self.installProgressFractionByGameID.removeValue(forKey: libraryGame.id)
            self.installingGameID = nil
            self.runningInstall = nil
            switch result {
            case let .succeeded(msg):
                self.activeInstallPhase = .succeeded(msg)
                self.installStatusBannerByGameID[libraryGame.id] = msg
            case let .failed(msg):
                self.activeInstallPhase = .failed(msg)
                self.installStatusBannerByGameID[libraryGame.id] = msg
            case .cancelled:
                self.activeInstallPhase = .cancelled
                self.installStatusBannerByGameID[libraryGame.id] = "Installation cancelled."
            }
        }
    }

    func cancelActiveInstall() {
        let cancelledID = activeInstallID
        activeInstallTask?.cancel()
        activeInstallTask = nil
        activeInstallID = nil
        if let ownedID = activeInstallOwnedDepotAttemptID, ownedID == cancelledID {
            activeInstallOwnedDepotAttemptID = nil
            cancelRuntimeInstall(id: "depotdownloader-arm64")
        }
        if let id = installingGameID {
            installProgressByGameID.removeValue(forKey: id)
            installProgressFractionByGameID.removeValue(forKey: id)
            installStatusBannerByGameID[id] = "Installation cancelled."
        }
        installingGameID = nil
        runningInstall = nil
        activeInstallPhase = .cancelled
    }

    private enum InstallExecutionResult {
        case succeeded(String)
        case failed(String)
        case cancelled
    }

    private func performInstall(
        _ libraryGame: LibraryGame,
        preferredBuild: BuildVariant?,
        attemptID: UUID
    ) async -> InstallExecutionResult {
        guard let runnerRegistry, let repository else {
            return .failed("Lar Games couldn't open your library. Quit and reopen the app.")
        }
        guard let appID = libraryGame.game.steamAppID else {
            return .failed("Add local ROM or standalone macOS folders in Settings → Folders.")
        }
        if Task.isCancelled { return .cancelled }

        // Lazily check Valve Store platform availability if not already populated (never swallow cancellation!).
        var supportedBuilds = libraryGame.game.supportedBuilds
        if supportedBuilds.isEmpty {
            do {
                if let support = try await steamClient.fetchPlatformAvailability(appID: appID) {
                    if Task.isCancelled { return .cancelled }
                    supportedBuilds = support.buildVariants
                    try? await repository.updateSupportedBuilds(gameID: libraryGame.id, builds: supportedBuilds)
                    await reloadFromDatabase()
                }
            } catch is CancellationError {
                return .cancelled
            } catch {
                if Task.isCancelled { return .cancelled }
            }
        }
        if Task.isCancelled { return .cancelled }

        let mergedProfile = profileStore.mergedProfile(for: libraryGame.game)
        let preferred = libraryGame.override?.preferredBuild
            ?? (libraryGame.game.preferredBuild != .auto ? libraryGame.game.preferredBuild : nil)
            ?? mergedProfile?.preferredBuild
            ?? .auto

        let targetVariant: BuildVariant
        if let preferredBuild {
            targetVariant = preferredBuild
        } else if preferred == .windows {
            targetVariant = .windows
        } else if preferred == .macOS {
            targetVariant = .macOS
        } else if supportedBuilds.contains(.macOS) {
            targetVariant = .macOS
        } else {
            targetVariant = .windows
        }

        let runnerID: RunnerID = (targetVariant == .macOS) ? .nativeMacOS : .windowsProton
        guard let runner = runnerRegistry.runner(for: runnerID) else {
            return .failed("\(runnerID.displayName) isn't available.")
        }

        let gameID = libraryGame.id

        // If installing a Windows game and the download helper isn't ready yet, install it with live progress as Step 1!
        if targetVariant == .windows && !depotDownloaderStatus.isReady {
            installProgressByGameID[gameID] = "Setting up Windows Steam Downloader…"
            installProgressFractionByGameID[gameID] = 0.04
            let startedByUs = (inFlightRuntimeInstallTasks["depotdownloader-arm64"] == nil)
            if startedByUs { activeInstallOwnedDepotAttemptID = attemptID }
            defer {
                if startedByUs && activeInstallOwnedDepotAttemptID == attemptID {
                    activeInstallOwnedDepotAttemptID = nil
                }
            }
            let subToken = subscribeRuntimeProgress(for: "depotdownloader-arm64") { [weak self] prog in
                guard let self, self.activeInstallID == attemptID else { return }
                self.installProgressByGameID[gameID] = prog.message
                if let frac = prog.fractionCompleted {
                    self.installProgressFractionByGameID[gameID] = frac * 0.20
                }
            }
            let setupMsg = await installOrUpdateRuntime(id: "depotdownloader-arm64", suppressGlobalError: true)
            unsubscribeRuntimeProgress(for: "depotdownloader-arm64", token: subToken)
            if Task.isCancelled { return .cancelled }
            guard depotDownloaderStatus.isReady else {
                return .failed(setupMsg)
            }
        }

        do {
            try Task.checkCancellation()
            let outcome = try await runner.install(
                request: InstallRequest(game: libraryGame.game, preferredBuild: targetVariant)
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.activeInstallID == attemptID else { return }
                    self.installProgressByGameID[gameID] = Self.friendlyInstallMessage(progress.message)
                    if let frac = progress.fractionCompleted {
                        self.installProgressFractionByGameID[gameID] = frac
                    } else if let parsed = Self.parseInstallPercentage(from: progress.terminalLine ?? progress.message) {
                        self.installProgressFractionByGameID[gameID] = parsed
                    }
                    if let line = progress.terminalLine {
                        self.installTerminalLines.append(line)
                        if self.installTerminalLines.count > 400 {
                            self.installTerminalLines.removeFirst(self.installTerminalLines.count - 400)
                        }
                    }
                }
            }

            if Task.isCancelled { return .cancelled }

            switch outcome {
            case let .installed(installation):
                try await repository.upsertManagedInstallation(installation)
                await reloadFromDatabase()
                await refreshSaveLocationStatus(forGameID: libraryGame.id)
                if installation.buildVariant == .windows {
                    let windowsStatus = runtimeSummaries.first(where: { $0.runnerID == .windowsProton })?.status
                    switch windowsStatus {
                    case .ready:
                        return .succeeded("Installed \(libraryGame.game.title). Ready to play.")
                    case .unsupportedHost:
                        return .succeeded("Installed \(libraryGame.game.title). Playing Windows games requires macOS 27 or later on Apple silicon.")
                    case .invalidSignature:
                        return .succeeded("Installed \(libraryGame.game.title). Reinstall Protium in Runtimes & Updates to play.")
                    case .missing, nil:
                        return .succeeded("Installed \(libraryGame.game.title). Install Protium in Runtimes & Updates to play.")
                    }
                }
                return .succeeded("Installed \(libraryGame.game.title). Ready to play.")
            case let .handedOffToSteam(handedAppID):
                if Task.isCancelled { return .cancelled }
                guard let url = URL(string: "steam://install/\(handedAppID)"),
                      await workspaceBridge.openURL(url)
                else {
                    return .failed("Couldn't open Steam. Make sure Steam is installed and try again.")
                }
                return .succeeded("Opened Steam to install \(libraryGame.game.title). Rescan your library once Steam finishes.")
            case .cancelled:
                return .cancelled
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            let msg = error.localizedDescription
            self.errorMessage = msg
            return .failed(msg)
        }
    }

    func syncOwnedSteamGames() async -> String {
        guard let repository else { return "Your library isn't available." }
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return "Sign in to Steam first." }

        let epoch = achievementsAccountEpoch
        let credential: SteamAuthCredential
        if let achievementsService {
            switch await achievementsService.resolveSteamCredentialResult(steamID64: trimmedID) {
            case let .available(cred):
                guard epoch == achievementsAccountEpoch else { return "Steam account changed during sync." }
                steamSessionExpired = false
                credential = cred
            case .sessionExpired:
                guard epoch == achievementsAccountEpoch else { return "Steam account changed during sync." }
                steamSessionExpired = true
                return "Your Steam session expired. Sign in again with a QR code to sync your library."
            case let .temporarilyUnavailable(reason):
                return reason
            case .notSignedIn:
                return "Sign in to Steam to browse your library."
            }
        } else if let apiKey = try? secretStore.secret(forAccount: KeychainAccount.steamWebAPIKey), !apiKey.isEmpty {
            credential = .webAPIKey(apiKey)
        } else {
            return "Sign in to Steam to browse your library."
        }

        isSyncingSteamOwned = true
        defer { isSyncingSteamOwned = false }
        do {
            let owned = try await steamClient.fetchOwnedGames(steamID64: trimmedID, credential: credential)
            // Discard result if user signed out or switched accounts while the network request was in flight!
            guard epoch == achievementsAccountEpoch else { return "Steam sync cancelled (account changed)." }
            try await repository.upsertOwnedSteamGames(owned, accountID: trimmedID)
            guard epoch == achievementsAccountEpoch else { return "Steam sync cancelled (account changed)." }
            await reloadFromDatabase()
            return "Synced \(owned.count) Steam \(owned.count == 1 ? "game" : "games")."
        } catch SteamAuthError.expired {
            guard epoch == achievementsAccountEpoch else { return "Steam sync cancelled (account changed)." }
            let msg: String
            if case .webAPIKey = credential {
                msg = "Your Steam Web API key was rejected. Sign out in Settings → Accounts, then reconnect through Advanced."
            } else {
                steamSessionExpired = true
                msg = "Your Steam session expired. Sign in again with a QR code."
            }
            self.errorMessage = msg
            return msg
        } catch {
            let msg = "Steam sync failed: \(error.localizedDescription)"
            self.errorMessage = msg
            return msg
        }
    }

    /// Gently probes `supportedBuilds` (macOS vs Windows) for uninstalled Steam games whose platform support
    /// is still unknown, throttled via `SteamWebAPIClient.fetchPlatformAvailability`, so Steam Library filters
    /// become accurate without hammering Valve's Store API.
    func probeSteamPlatformSupportIfNeeded(maxCount: Int = 20) {
        guard let repository else { return }
        let candidates = games.filter {
            $0.game.source == .steam
                && !$0.isInstalled
                && $0.game.supportedBuilds.isEmpty
                && $0.game.steamAppID != nil
                && !steamPlatformProbedAppIDs.contains($0.game.steamAppID!)
        }
        .sorted { lhs, rhs in
            if lhs.combinedPlaytimeSeconds != rhs.combinedPlaytimeSeconds {
                return lhs.combinedPlaytimeSeconds > rhs.combinedPlaytimeSeconds
            }
            return lhs.game.title.localizedCaseInsensitiveCompare(rhs.game.title) == .orderedAscending
        }
        .prefix(maxCount)

        guard !candidates.isEmpty else { return }
        let slice = Array(candidates)
        steamPlatformProbeTask?.cancel()
        steamPlatformProbeGeneration += 1
        let generation = steamPlatformProbeGeneration
        steamPlatformProbeTask = Task { [weak self] in
            guard let self else { return }
            self.isProbingSteamPlatforms = true
            defer {
                if self.steamPlatformProbeGeneration == generation {
                    self.isProbingSteamPlatforms = false
                }
            }
            var anyUpdated = false
            for item in slice {
                if Task.isCancelled { break }
                guard let appID = item.game.steamAppID else { continue }
                do {
                    if let support = try await self.steamClient.fetchPlatformAvailability(appID: appID) {
                        self.steamPlatformProbedAppIDs.insert(appID)
                        let builds = support.buildVariants
                        if !builds.isEmpty {
                            self.steamPlatformUnavailableAppIDs.remove(appID)
                            try? await repository.updateSupportedBuilds(gameID: item.id, builds: builds)
                            anyUpdated = true
                        } else {
                            self.steamPlatformUnavailableAppIDs.insert(appID)
                        }
                    } else {
                        // Store API succeeded but returned no Store listing (e.g., delisted/unlisted app).
                        self.steamPlatformProbedAppIDs.insert(appID)
                        self.steamPlatformUnavailableAppIDs.insert(appID)
                    }
                } catch {
                    // Transient network/rate-limit error: leave unprobed so "Check More" can retry cleanly.
                    continue
                }
            }
            if anyUpdated && !Task.isCancelled && self.steamPlatformProbeGeneration == generation {
                await self.reloadFromDatabase()
            }
        }
    }

    // MARK: - Live Runtime Update Checker, Uninstall/Reinstall & Background Auto-Installer

    private func subscribeRuntimeProgress(
        for key: String,
        handler: @escaping @MainActor (RuntimeInstallProgress) -> Void
    ) -> UUID {
        let token = UUID()
        runtimeProgressSubscribers[key, default: [:]][token] = handler
        return token
    }

    private func unsubscribeRuntimeProgress(for key: String, token: UUID) {
        runtimeProgressSubscribers[key]?.removeValue(forKey: token)
        if runtimeProgressSubscribers[key]?.isEmpty == true {
            runtimeProgressSubscribers.removeValue(forKey: key)
        }
    }

    private func beginInstallProgress(key: String) -> Int {
        let next = (activeRuntimeInstallGenerations[key] ?? 0) + 1
        activeRuntimeInstallGenerations[key] = next
        return next
    }

    private func publishInstallProgress(key: String, generation: Int, progress: RuntimeInstallProgress) {
        guard activeRuntimeInstallGenerations[key] == generation else { return }
        activeRuntimeInstalls[key] = progress
        if let subs = runtimeProgressSubscribers[key] {
            for handler in subs.values {
                handler(progress)
            }
        }
    }

    private func endInstallProgress(key: String, generation: Int) {
        guard activeRuntimeInstallGenerations[key] == generation else { return }
        activeRuntimeInstallGenerations[key] = generation + 1
        activeRuntimeInstalls.removeValue(forKey: key)
    }

    private func finishInFlightRuntimeTask(key: String, generation: Int) {
        if inFlightRuntimeInstallTasks[key]?.generation == generation {
            inFlightRuntimeInstallTasks.removeValue(forKey: key)
        }
        endInstallProgress(key: key, generation: generation)
    }

    func cancelRuntimeInstall(id: String) {
        let nextGen = (activeRuntimeInstallGenerations[id] ?? 0) + 1
        activeRuntimeInstallGenerations[id] = nextGen
        activeRuntimeInstalls.removeValue(forKey: id)
        if let entry = inFlightRuntimeInstallTasks.removeValue(forKey: id) {
            entry.task.cancel()
        }
    }

    private func persistUserUninstalledRuntimes() {
        UserDefaults.standard.set(Array(userUninstalledRuntimeIDs).sorted(), forKey: Self.userUninstalledRuntimesKey)
    }

    private func catalogRuntimeID(for id: String) -> String {
        if let runner = RunnerID(rawValue: id), let managed = runner.managedRuntimeID {
            return managed
        }
        return id
    }

    private static func runnerKey(forCatalogID catalogID: String) -> String {
        RuntimeRegistry.uiKey(forManagedID: catalogID)
    }

    func checkAllRuntimeAndAppUpdates() async {
        guard let runtimeUpdateService, !isCheckingRuntimeUpdates else { return }
        isCheckingRuntimeUpdates = true
        defer { isCheckingRuntimeUpdates = false }
        await refreshRuntimes()
        let updates = await runtimeUpdateService.checkAllUpdates(
            appVersion: appVersionString,
            summaries: runtimeSummaries,
            depotDownloaderStatus: depotDownloaderStatus
        )
        runtimeUpdatesByID = updates
        lastRuntimeUpdateCheckAt = Date()
    }

    /// Returns all managed runtime IDs that currently have an in-app update available.
    var updatableRuntimeIDs: [String] {
        var ordered: [String] = [
            RunnerID.windowsProton.rawValue,
            "depotdownloader-arm64",
        ]
        ordered.append(contentsOf: EmulatorSuggestionCatalog.allSuggestions.map(\.runnerID.rawValue))
        return ordered.filter { id in
            guard let info = runtimeUpdatesByID[id] else { return false }
            if case .updateAvailable(_, .some, _, _) = info.state {
                return true
            }
            return false
        }
    }

    /// Emulators are strictly opt-in suggestions (never bulk auto-installed).
    var missingInstallableRuntimeIDs: [String] {
        []
    }

    func installAllMissingRuntimes() async -> String {
        let targets = missingInstallableRuntimeIDs
        guard !targets.isEmpty else { return "All runtimes are already installed." }
        var installedCount = 0
        var lastError: String?
        for id in targets {
            let result = await installOrUpdateRuntime(id: id)
            if result.hasPrefix("Installed") || result.hasPrefix("Updated") {
                installedCount += 1
            } else if !result.hasPrefix("Cancelled") {
                lastError = result
            }
        }
        if installedCount == targets.count {
            return installedCount == 1 ? "Installed 1 runtime." : "Installed \(installedCount) runtimes."
        }
        return lastError ?? "Installed \(installedCount) of \(targets.count) runtimes."
    }

    func updateAllAvailableRuntimes() async -> String {
        let targets = updatableRuntimeIDs
        guard !targets.isEmpty else { return "All runtimes are already up to date." }
        var updatedCount = 0
        var lastError: String?
        for id in targets {
            let result = await installOrUpdateRuntime(id: id)
            if result.hasPrefix("Updated") || result.hasPrefix("Installed") {
                updatedCount += 1
            } else if !result.hasPrefix("Cancelled") {
                lastError = result
            }
        }
        if updatedCount == targets.count {
            return updatedCount == 1 ? "Updated 1 runtime." : "Updated \(updatedCount) runtimes."
        }
        return lastError ?? "Updated \(updatedCount) of \(targets.count) runtimes."
    }

    func installOrUpdateRuntime(id: String, suppressGlobalError: Bool = false) async -> String {
        if isChangingRuntimeLocation {
            let msg = "Wait for runtime location change to finish before installing runtimes."
            if !suppressGlobalError { self.errorMessage = msg }
            return msg
        }
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            let msg = "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
            if !suppressGlobalError { self.errorMessage = msg }
            return msg
        }
        if let existingEntry = inFlightRuntimeInstallTasks[id] {
            return await existingEntry.task.value
        }
        if userUninstalledRuntimeIDs.remove(id) != nil {
            persistUserUninstalledRuntimes()
        }
        let label = Self.friendlyRuntimeName(for: id)
        let gen = beginInstallProgress(key: id)
        let initialOp: RuntimeInstallOperation = {
            if case .updateAvailable = runtimeUpdatesByID[id]?.state { return .update }
            return .install
        }()
        publishInstallProgress(
            key: id,
            generation: gen,
            progress: RuntimeInstallProgress(
                runtimeID: id,
                displayName: label,
                message: "Checking latest release for \(label)…",
                fractionCompleted: nil,
                stage: "Checking",
                operation: initialOp
            )
        )

        let task = Task<String, Never> { @MainActor [weak self] in
            guard let self else { return "Runtime updater is unavailable." }
            defer { self.finishInFlightRuntimeTask(key: id, generation: gen) }
            guard let runtimeUpdateService = self.runtimeUpdateService,
                  let runtimeManager = self.runtimeManager else {
                return "Runtime updater is unavailable."
            }
            if self.runtimeUpdatesByID[id] == nil || self.runtimeUpdatesByID[id]?.state.canAutoInstallOrUpdate != true {
                await self.refreshRuntimes()
                await self.refreshSingleRuntimeUpdateInfo(id: id)
            }
            if Task.isCancelled { return "Cancelled." }
            guard let info = self.runtimeUpdatesByID[id] else {
                return "Could not find release info for \(label)."
            }
            let targetVersion: String
            let targetURL: URL
            let expectedSHA256: String?
            let operation: RuntimeInstallOperation
            switch info.state {
            case let .installAvailable(ver, url?, _, sha):
                targetVersion = ver
                targetURL = url
                expectedSHA256 = sha
                operation = .install
            case let .updateAvailable(ver, url?, _, sha):
                targetVersion = ver
                targetURL = url
                expectedSHA256 = sha
                operation = .update
            case let .upToDate(ver):
                return "\(info.displayName) is already up to date (\(ver))."
            case let .checkFailed(reason):
                if !suppressGlobalError { self.errorMessage = reason }
                return reason
            case let .manualRecommendation(_, _, note):
                // Never auto-open external browser URLs; report verification error cleanly inside the app.
                if !suppressGlobalError { self.errorMessage = note }
                return note
            default:
                let msg = "No verifiable in-app release is available for \(info.displayName) right now."
                if !suppressGlobalError { self.errorMessage = msg }
                return msg
            }

            let catalogID = self.catalogRuntimeID(for: id)

            do {
                let outcome = try await runtimeUpdateService.installManagedRuntime(
                    id: catalogID,
                    version: targetVersion,
                    downloadURL: targetURL,
                    expectedSHA256: expectedSHA256,
                    operation: operation,
                    appSettingsProvider: { [weak self] in
                        await MainActor.run {
                            self?.currentAppRuntimeSettings ?? AppRuntimeSettings()
                        }
                    }
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.publishInstallProgress(key: id, generation: gen, progress: progress)
                    }
                }
                if let cfgErr = outcome.configurationError {
                    let livePath = await runtimeManager.resolvedAppBundlePath(inside: outcome.installedDirectory)
                        ?? outcome.installedDirectory.path
                    self.lastInstallConfigurationErrorByID[id] = PendingRuntimeConfigRetry(
                        storageRootPath: self.paths.dataRoot.standardizedFileURL.path,
                        installedPath: livePath,
                        source: .managed,
                        message: cfgErr
                    )
                } else {
                    self.lastInstallConfigurationErrorByID.removeValue(forKey: id)
                    self.lastInstallConfigurationErrorByID.removeValue(forKey: catalogID)
                }
                if Task.isCancelled {
                    // Promotion already completed before cancellation arrived — still refresh UI state!
                    await self.refreshRuntimes()
                    await self.refreshSingleRuntimeUpdateInfo(id: id)
                    if let cfgErr = outcome.configurationError {
                        return "\(operation.completedVerb) \(info.displayName) \(targetVersion), but configuration failed: \(cfgErr)"
                    }
                    return "\(operation.completedVerb) \(info.displayName) \(targetVersion)."
                }
                // Keep `current` and `previous` for 1-click rollback, pruning older versions to reclaim disk space.
                try? await runtimeManager.pruneVersionsOlderThanPrevious(runtimeID: catalogID)
                await self.refreshRuntimes()
                await self.refreshSingleRuntimeUpdateInfo(id: id)
                self.finishInFlightRuntimeTask(key: id, generation: gen)
                if let cfgErr = outcome.configurationError {
                    let msg = "\(operation.completedVerb) \(info.displayName) \(targetVersion), but configuration failed: \(cfgErr)"
                    if !suppressGlobalError { self.errorMessage = msg }
                    return msg
                }
                return "\(operation.completedVerb) and configured \(info.displayName) \(targetVersion)."
            } catch is CancellationError {
                return "Cancelled \(operation.activeVerb.lowercased()) \(info.displayName)."
            } catch {
                let msg = "Failed to \(operation == .update ? "update" : "install") \(info.displayName): \(error.localizedDescription)"
                if !suppressGlobalError { self.errorMessage = msg }
                return msg
            }
        }
        inFlightRuntimeInstallTasks[id] = (generation: gen, task: task)
        return await task.value
    }

    /// Uninstalls a Lar-managed runtime (`depotdownloader-arm64`, `proton-arm64`, `retroarch`, `ppsspp`, `dolphin`, `switch-metal`, etc.).
    /// Never touches system `/Applications/*.app` installs and refuses while pinned by a running game session.
    /// Pass `removeManagedData: true` to also delete `<StorageRoot>/EmulatorData/<id>/`, leaving zero files behind.
    func uninstallRuntime(id: String, removeManagedData: Bool = false) async -> String {
        let label = Self.friendlyRuntimeName(for: id)
        guard !isChangingRuntimeLocation else {
            return "Wait for storage location change to finish before uninstalling."
        }
        guard inFlightRuntimeInstallTasks[id] == nil else {
            return "Wait for \(label) to finish installing before uninstalling."
        }
        guard let runtimeManager else {
            return "Runtime manager is unavailable."
        }
        let catalogID = catalogRuntimeID(for: id)
        // Wait for any serialized background reconfiguration to finish before deleting managed data.
        if let pendingReconfig = runtimeReconfigTask {
            await pendingReconfig.value
        }
        let protectedPaths = await protectedManagedDataPaths()
        do {
            try await runtimeManager.uninstallManagedRuntime(
                runtimeID: catalogID,
                removeManagedData: removeManagedData,
                protectedPaths: protectedPaths
            )
            userUninstalledRuntimeIDs.insert(id)
            persistUserUninstalledRuntimes()
            lastInstallConfigurationErrorByID.removeValue(forKey: id)
            lastInstallConfigurationErrorByID.removeValue(forKey: catalogID)
            await refreshRuntimes()
            await refreshSingleRuntimeUpdateInfo(id: id)
            return removeManagedData
                ? "Uninstalled \(label) and removed its managed data."
                : "Uninstalled \(label)."
        } catch {
            let msg = "Could not uninstall \(label): \(error.localizedDescription)"
            errorMessage = msg
            return msg
        }
    }

    /// Performs a safe, atomic A-to-Z reinstall of a Lar-managed runtime:
    /// resolves upstream release metadata, downloads and verifies the replacement FIRST,
    /// atomically swaps it into place (never deleting the working copy if offline/rate-limited/verification fails),
    /// and prunes stale managed versions only after the fresh install succeeds.
    func reinstallRuntime(id: String) async -> String {
        guard id != RunnerID.nativeMacOS.rawValue else {
            return "Native macOS is built into your Mac."
        }
        if isChangingRuntimeLocation {
            let msg = "Wait for runtime location change to finish before reinstalling runtimes."
            self.errorMessage = msg
            return msg
        }
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            let msg = "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
            self.errorMessage = msg
            return msg
        }
        if let existingEntry = inFlightRuntimeInstallTasks[id] {
            return await existingEntry.task.value
        }
        if userUninstalledRuntimeIDs.remove(id) != nil {
            persistUserUninstalledRuntimes()
        }
        let label = Self.friendlyRuntimeName(for: id)
        let gen = beginInstallProgress(key: id)
        publishInstallProgress(
            key: id,
            generation: gen,
            progress: RuntimeInstallProgress(
                runtimeID: id,
                displayName: label,
                message: "Checking latest release for \(label)…",
                fractionCompleted: nil,
                stage: "Checking",
                operation: .reinstall
            )
        )
        let task = Task<String, Never> { @MainActor [weak self] in
            guard let self else { return "Runtime updater is unavailable." }
            defer { self.finishInFlightRuntimeTask(key: id, generation: gen) }
            guard let runtimeUpdateService = self.runtimeUpdateService,
                  let runtimeManager = self.runtimeManager else {
                return "Runtime updater is unavailable."
            }

            let catalogID = self.catalogRuntimeID(for: id)

            // Query upstream release metadata treating the runtime as absent so we always get the verified download URL + SHA-256.
            let freshInfo: RuntimeUpdateInfo?
            switch id {
            case "depotdownloader-arm64":
                freshInfo = await runtimeUpdateService.checkDepotDownloaderUpdate(status: .missing(guidance: ""))
            case RunnerID.windowsProton.rawValue:
                freshInfo = await runtimeUpdateService.checkProtiumUpdate(status: nil)
            default:
                if let runnerID = RunnerID(rawValue: id), runnerID.isEmulator {
                    freshInfo = await runtimeUpdateService.checkEmulatorUpdate(for: runnerID, status: nil)
                } else {
                    freshInfo = nil
                }
            }
            if Task.isCancelled { return "Cancelled." }

            guard let freshInfo,
                  case let .installAvailable(targetVersion, targetURL?, _, expectedSHA256) = freshInfo.state else {
                let reason: String
                if case let .checkFailed(err) = freshInfo?.state {
                    reason = err
                } else if case let .manualRecommendation(_, _, note) = freshInfo?.state {
                    reason = note
                } else {
                    reason = "Could not find a verified release for \(label). Your existing copy was kept intact."
                }
                self.errorMessage = reason
                return reason
            }

            do {
                let outcome = try await runtimeUpdateService.installManagedRuntime(
                    id: catalogID,
                    version: targetVersion,
                    downloadURL: targetURL,
                    expectedSHA256: expectedSHA256,
                    operation: .reinstall,
                    appSettingsProvider: { [weak self] in
                        await MainActor.run {
                            self?.currentAppRuntimeSettings ?? AppRuntimeSettings()
                        }
                    }
                ) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.publishInstallProgress(key: id, generation: gen, progress: progress)
                    }
                }
                if let cfgErr = outcome.configurationError {
                    let livePath = await runtimeManager.resolvedAppBundlePath(inside: outcome.installedDirectory)
                        ?? outcome.installedDirectory.path
                    self.lastInstallConfigurationErrorByID[id] = PendingRuntimeConfigRetry(
                        storageRootPath: self.paths.dataRoot.standardizedFileURL.path,
                        installedPath: livePath,
                        source: .managed,
                        message: cfgErr
                    )
                } else {
                    self.lastInstallConfigurationErrorByID.removeValue(forKey: id)
                    self.lastInstallConfigurationErrorByID.removeValue(forKey: catalogID)
                }
                if Task.isCancelled {
                    // Promotion already succeeded before late cancellation — refresh UI state without pruning.
                    await self.refreshRuntimes()
                    await self.refreshSingleRuntimeUpdateInfo(id: id)
                    if let cfgErr = outcome.configurationError {
                        return "Reinstalled \(freshInfo.displayName) \(targetVersion), but configuration failed: \(cfgErr)"
                    }
                    return "Reinstalled \(freshInfo.displayName) \(targetVersion)."
                }
                // Only prune stale managed versions AFTER the fresh verified copy is live and not cancelled!
                try? await runtimeManager.pruneStaleManagedVersions(runtimeID: catalogID, keeping: targetVersion)
                await self.refreshRuntimes()
                await self.refreshSingleRuntimeUpdateInfo(id: id)
                self.finishInFlightRuntimeTask(key: id, generation: gen)
                if let cfgErr = outcome.configurationError {
                    let msg = "Reinstalled \(freshInfo.displayName) \(targetVersion), but configuration failed: \(cfgErr)"
                    self.errorMessage = msg
                    return msg
                }
                return "Reinstalled and configured \(freshInfo.displayName) \(targetVersion)."
            } catch is CancellationError {
                return "Cancelled reinstalling \(freshInfo.displayName)."
            } catch {
                let msg = "Reinstall failed (existing runtime preserved): \(error.localizedDescription)"
                self.errorMessage = msg
                return msg
            }
        }
        inFlightRuntimeInstallTasks[id] = (generation: gen, task: task)
        return await task.value
    }

    /// Updates the unified App Storage Location (e.g. an external SSD `/Volumes/MySSD/LarGames`
    /// or `nil` for "This Mac") live without needing an app restart.
    ///
    /// Validates the target folder, copies Save Vault (when following App Storage Location; explicit
    /// custom vaults stay put) and user custom artwork overrides atomically (rolling back Save Vault
    /// to its captured previous root if any subsequent guard fails), updates Artwork Cache,
    /// RuntimeManager, RunnerRegistry, and SavePathResolver, and re-applies modular configurations
    /// for any already-configured runtimes found in the new storage location.
    @discardableResult
    func setStorageRoot(
        _ path: String?,
        allowSwitchWithoutCopyingWhenOldUnavailable: Bool = false
    ) async -> String? {
        guard !isChangingRuntimeLocation else {
            return "A storage location change is already in progress."
        }
        guard activeSessionsByGameID.isEmpty && launchingGameIDs.isEmpty else {
            let msg = "Quit any running or launching game before changing the storage location."
            self.errorMessage = msg
            return msg
        }
        guard inFlightRuntimeInstallTasks.isEmpty && activeLaunchPreparation == nil && installingGameID == nil else {
            let msg = "Wait for active downloads to finish before changing the storage location."
            self.errorMessage = msg
            return msg
        }
        guard !isPerformingSaveVaultOp else {
            let msg = "Wait for Save Vault operations to finish before changing the storage location."
            self.errorMessage = msg
            return msg
        }

        isChangingRuntimeLocation = true
        defer { isChangingRuntimeLocation = false }

        // Wait for any in-flight background reconfiguration pass to finish before switching storage roots.
        if let pendingReconfig = runtimeReconfigTask {
            await pendingReconfig.value
        }

        let oldPaths = paths
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newURL = (trimmed?.isEmpty == false) ? URL(fileURLWithPath: trimmed!, isDirectory: true) : nil
        let newPaths = oldPaths.withStorageRoot(newURL)

        if oldPaths.dataRoot.standardizedFileURL == newPaths.dataRoot.standardizedFileURL,
           oldPaths.isUsingCustomStorageRoot == newPaths.isUsingCustomStorageRoot {
            return nil
        }

        // Validate destination root upfront (mounted, writable, real directory, non-symlink).
        do {
            try ConfigFileWriter.ensureStorageAvailable(newPaths)
            try ConfigFileWriter.validateStorageRootCandidate(newPaths.dataRoot)
        } catch {
            let msg = error.localizedDescription
            self.errorMessage = msg
            return msg
        }

        let oldStorageAvailable = oldPaths.isStorageRootAvailable
        if !oldStorageAvailable && !allowSwitchWithoutCopyingWhenOldUnavailable {
            let msg = "Your previous storage drive isn't connected, so existing Save Vault snapshots and custom artwork can't be copied. Reconnect the drive, or use Switch Without Copying in Settings → Storage."
            self.errorMessage = msg
            return msg
        }

        // Cancel background artwork hydration before migrating custom overrides & switching cache root.
        backgroundArtworkTask?.cancel()
        backgroundArtworkProgressText = nil

        // Migrate user-chosen custom artwork overrides when the old storage volume is available.
        if oldStorageAvailable {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try ArtworkDiskCache.migrateCustomOverrides(
                        from: oldPaths.artworkCacheDirectory,
                        to: newPaths.artworkCacheDirectory,
                        oldAnchor: oldPaths.dataRoot,
                        newAnchor: newPaths.dataRoot
                    )
                }.value
            } catch {
                let msg = "Couldn't copy custom artwork overrides to the new storage location: \(error.localizedDescription). Storage location wasn't changed."
                self.errorMessage = msg
                return msg
            }
        }

        // Move Save Vault when it follows App Storage Location (customSaveVaultPath == nil), OR when the
        // user explicitly confirmed "Switch Without Copying" after losing a drive AND their explicit vault
        // also points at an unmounted volume (e.g. legacy Setup Assistant "Keep Save Vault there too").
        let explicitVaultOnUnmountedVolume: Bool = {
            guard allowSwitchWithoutCopyingWhenOldUnavailable,
                  let customVault = customSaveVaultPath, !customVault.isEmpty
            else { return false }
            return !DurableFileIO.isTargetVolumeMounted(forPath: customVault)
        }()
        let shouldMigrateSaveVault = (customSaveVaultPath == nil || customSaveVaultPath?.isEmpty == true)
            || explicitVaultOnUnmountedVolume

        var migratedSaveVault = false
        var previousVaultRoot: URL?
        if shouldMigrateSaveVault, let saveVaultManager {
            isPerformingSaveVaultOp = true
            previousVaultRoot = await saveVaultManager.currentVaultRoot()
            let migrationError: String?
            do {
                _ = try await saveVaultManager.migrateVaultRoot(
                    to: newPaths.defaultSaveVaultDirectory,
                    allowEmptyStartWhenSourceUnavailable: allowSwitchWithoutCopyingWhenOldUnavailable
                )
                migratedSaveVault = true
                migrationError = nil
            } catch {
                migrationError = error.localizedDescription
            }

            if let migrationError {
                isPerformingSaveVaultOp = false
                let msg = "Couldn't copy Save Vault to the new storage location: \(migrationError). Storage location wasn't changed."
                self.errorMessage = msg
                return msg
            }
        }

        // Re-verify invariants before committing; if anything unexpectedly became active, roll Save Vault back
        // to its exact captured previous root while still holding `isPerformingSaveVaultOp`!
        guard activeSessionsByGameID.isEmpty
                && launchingGameIDs.isEmpty
                && inFlightRuntimeInstallTasks.isEmpty
                && activeLaunchPreparation == nil
                && installingGameID == nil
        else {
            if migratedSaveVault, let saveVaultManager, let previousVaultRoot {
                _ = try? await saveVaultManager.migrateVaultRoot(
                    to: previousVaultRoot,
                    allowEmptyStartWhenSourceUnavailable: allowSwitchWithoutCopyingWhenOldUnavailable
                )
            }
            if shouldMigrateSaveVault {
                isPerformingSaveVaultOp = false
            }
            let msg = "Wait for active games and downloads to finish before changing the storage location."
            self.errorMessage = msg
            return msg
        }

        if shouldMigrateSaveVault {
            isPerformingSaveVaultOp = false
        }

        // Commit storage root atomically (and rescue an explicit vault whose lost volume was switched off).
        if explicitVaultOnUnmountedVolume && migratedSaveVault {
            customSaveVaultPath = nil
        }
        self.paths = newPaths
        self.storageRootPath = newURL?.path
        self.lastInstallConfigurationErrorByID.removeAll()

        // Reset automated artwork hydration tracking so covers cleanly re-hydrate in the new cache root.
        artworkCheckedSignatureByGameID.removeAll()
        detailArtworkHydratedGameIDs.removeAll()
        persistArtworkCheckedSignatures()

        if let repository {
            let cache = ArtworkDiskCache(
                rootDirectory: newPaths.artworkCacheDirectory,
                storageAnchorRoot: newPaths.dataRoot
            )
            self.artworkManager = ArtworkManager(repository: repository, cache: cache, secrets: secretStore)
        }

        if let runtimeManager {
            await runtimeManager.updatePaths(newPaths)
            let registry = Self.makeRunnerRegistry(
                runtimeManager: runtimeManager,
                paths: newPaths,
                hostCapabilities: hostCapabilities,
                profileStore: profileStore,
                presentationSettings: presentationSettings
            )
            self.runnerRegistry = registry
            self.savePathResolver = SavePathResolver(
                runnerRegistry: registry,
                manifestStore: .bundled(),
                paths: newPaths
            )
        }

        await refreshRuntimes()
        await applyManagedRuntimeConfigurations(bypassLocationChangeGuard: true)
        await retryPendingVaultPromotions()
        await refreshSaveVaultSummary()
        await refreshArtworkCacheUsage()
        await refreshStorageLocationUsage()
        startBackgroundArtworkHydrationIfNeeded()
        await checkAllRuntimeAndAppUpdates()
        return nil
    }

    @discardableResult
    func setCustomRuntimesRoot(_ path: String?, alsoMoveSaveVault: Bool = true) async -> String? {
        let previousCustomVault = customSaveVaultPath
        if !alsoMoveSaveVault, customSaveVaultPath == nil, let path, !path.isEmpty {
            // Preserve local Mac Save Vault explicitly if caller opted out of moving it.
            customSaveVaultPath = paths.defaultSaveVaultDirectory.path
        }
        let error = await setStorageRoot(path)
        if error != nil {
            customSaveVaultPath = previousCustomVault
        }
        return error
    }

    func inspectPortableFolder(at url: URL) -> PortableDriveInspection {
        RuntimeManager.inspectPortableFolder(at: url)
    }

    /// Returns exact runtime, version, core, and storage details used to launch `game` for `GameDetailView`.
    func runtimeDetails(for game: LibraryGame) -> GameRuntimeDetails {
        let runnerID = resolvedRunnerID(for: game)
        let summary = runtimeSummaries.first { $0.runnerID == runnerID }
        let status = summary?.status ?? .missing(guidance: "")

        let runtimeName: String = {
            if let path = status.resolvedPath, runnerID == .switchMetal {
                let appName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if !appName.isEmpty { return appName }
            }
            return runnerID.displayName
        }()

        let coreFilename: String? = (runnerID == .retroArch) ? RetroArchRunner.coreFilename(for: game.game.platformSystem) : nil
        let coreDisplayName: String? = coreFilename.map(Self.friendlyCoreName(for:))
        let isCoreInstalled: Bool = coreFilename.map { installedRetroArchCores.contains($0) } ?? true

        let version: String?
        let locationLabel: String
        let locationPath: String?
        switch status {
        case let .ready(ver, path, source, _):
            let trimmedVer = ver.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPlaceholder = trimmedVer.isEmpty
                || trimmedVer.caseInsensitiveCompare("managed") == .orderedSame
                || trimmedVer.caseInsensitiveCompare("installed") == .orderedSame
                || trimmedVer.caseInsensitiveCompare("protium signed") == .orderedSame
            version = isPlaceholder ? nil : trimmedVer
            locationPath = (runnerID == .nativeMacOS) ? nil : path
            switch source {
            case .builtin:
                locationLabel = "Built-in"
            case .managed:
                locationLabel = paths.isUsingCustomRuntimesRoot ? "Custom Location" : "Managed by Lar Games"
            case .systemApplication:
                locationLabel = "/Applications"
            case .externalProtium:
                locationLabel = "Protium"
            }
        case .missing:
            version = nil
            locationPath = nil
            locationLabel = "Not Installed"
        case .invalidSignature:
            version = nil
            locationPath = nil
            locationLabel = "Verification Failed"
        case .unsupportedHost:
            version = nil
            locationPath = nil
            locationLabel = "Unsupported on This Mac"
        }

        let autoInstallID: String? = {
            if runnerID.isEmulator { return runnerID.rawValue }
            if runnerID == .windowsProton {
                return hostCapabilities.supportsWindowsARM64Runtime ? runnerID.rawValue : nil
            }
            return nil
        }()

        return GameRuntimeDetails(
            runnerID: runnerID,
            runtimeName: runtimeName,
            version: version,
            coreDisplayName: coreDisplayName,
            coreFilename: coreFilename,
            isCoreInstalled: isCoreInstalled,
            locationLabel: locationLabel,
            locationPath: locationPath,
            status: status,
            autoInstallRuntimeID: autoInstallID
        )
    }

    static func friendlyRuntimeName(for id: String) -> String {
        switch id {
        case "depotdownloader-arm64": return "Windows Steam Downloader"
        case RunnerID.windowsProton.rawValue, "proton-arm64": return "Windows Runtime (Protium)"
        case RunnerID.nativeMacOS.rawValue: return "Native macOS"
        default:
            if let runner = RunnerID(rawValue: id) {
                return runner.displayName
            }
            return id
        }
    }

    static func friendlyCoreName(for coreFilename: String) -> String {
        switch coreFilename {
        case "gambatte_libretro.dylib": return "Gambatte (GB / GBC)"
        case "mgba_libretro.dylib": return "mGBA (Game Boy Advance)"
        case "mednafen_vb_libretro.dylib": return "Beetle VB (Virtual Boy)"
        case "snes9x_libretro.dylib": return "Snes9x (SNES)"
        case "mesen_libretro.dylib": return "Mesen (NES)"
        case "mupen64plus_next_libretro.dylib": return "Mupen64Plus-Next (N64)"
        case "dolphin_libretro.dylib": return "Dolphin Core (GameCube / Wii)"
        case "melondsds_libretro.dylib": return "melonDS DS (Nintendo DS)"
        case "azahar_libretro.dylib": return "Azahar Core (Nintendo 3DS)"
        case "swanstation_libretro.dylib": return "SwanStation (PlayStation)"
        case "ppsspp_libretro.dylib": return "PPSSPP Core (PSP)"
        case "mednafen_saturn_libretro.dylib": return "Beetle Saturn"
        case "flycast_libretro.dylib": return "Flycast (Dreamcast)"
        case "genesis_plus_gx_libretro.dylib": return "Genesis Plus GX"
        case "picodrive_libretro.dylib": return "PicoDrive (Sega 32X)"
        case "mednafen_pce_fast_libretro.dylib": return "Beetle PCE Fast"
        case "stella_libretro.dylib": return "Stella (Atari 2600)"
        case "prosystem_libretro.dylib": return "ProSystem (Atari 7800)"
        case "mednafen_lynx_libretro.dylib": return "Beetle Lynx (Atari Lynx)"
        case "fbneo_libretro.dylib": return "FinalBurn Neo (Arcade / Neo Geo)"
        case "mednafen_ngp_libretro.dylib": return "Beetle NeoPop"
        case "mednafen_wswan_libretro.dylib": return "Beetle Cygne (WonderSwan)"
        default:
            return coreFilename.replacingOccurrences(of: "_libretro.dylib", with: "")
        }
    }

    private static func friendlyInstallMessage(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("opening steam") || lower.contains("starting download") {
            return raw
        }
        if lower.hasPrefix("downloading ") {
            return "Downloading game files…"
        }
        if lower.contains("steam mobile app") || lower.contains("steam guard") || lower.contains("qr confirmation") || lower.contains("qr code") {
            return "Scan the QR code with the Steam Mobile App to start downloading…"
        }
        if lower.contains("pre-allocat") || lower.contains("allocating") {
            return "Preparing disk space for game files…"
        }
        if lower.contains("validat") || lower.contains("verify") {
            return "Verifying downloaded game files…"
        }
        return "Downloading game files…"
    }

    private static func parseInstallPercentage(from line: String) -> Double? {
        // Matches patterns like `42.5%` or `42.50%` emitted during download progress.
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d{1,2})?)%"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line),
              let pct = Double(line[range]),
              pct >= 0 && pct <= 100
        else { return nil }
        return pct / 100.0
    }

    func refreshSingleRuntimeUpdateInfo(id: String) async {
        guard let runtimeUpdateService else { return }
        let updated: RuntimeUpdateInfo?
        switch id {
        case "depotdownloader-arm64":
            updated = await runtimeUpdateService.checkDepotDownloaderUpdate(status: depotDownloaderStatus)
        case RunnerID.windowsProton.rawValue:
            updated = await runtimeUpdateService.checkProtiumUpdate(status: runtimeSummaries.first { $0.runnerID == .windowsProton }?.status)
        default:
            if let runnerID = RunnerID(rawValue: id), runnerID.isEmulator {
                let status = runtimeSummaries.first { $0.runnerID == runnerID }?.status
                updated = await runtimeUpdateService.checkEmulatorUpdate(for: runnerID, status: status)
            } else {
                updated = nil
            }
        }
        if let updated {
            runtimeUpdatesByID[id] = updated
        }
    }

    @discardableResult
    func ensureRetroArchCoreInstalled(for system: PlatformSystem, suppressGlobalError: Bool = false) async -> String? {
        if isChangingRuntimeLocation {
            let msg = "Wait for runtime location change to finish before installing emulator cores."
            if !suppressGlobalError { self.errorMessage = msg }
            return msg
        }
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            let msg = "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
            if !suppressGlobalError { self.errorMessage = msg }
            return msg
        }
        guard let coreFilename = RetroArchRunner.coreFilename(for: system) else { return nil }
        let coreLabel = Self.friendlyCoreName(for: coreFilename)
        let key = "retroarch-core:\(coreFilename)"
        if let existingEntry = inFlightRuntimeInstallTasks[key] {
            return await existingEntry.task.value
        }
        let gen = beginInstallProgress(key: key)
        publishInstallProgress(
            key: key,
            generation: gen,
            progress: RuntimeInstallProgress(
                runtimeID: key,
                displayName: coreLabel,
                message: "Connecting to download \(coreLabel)…",
                fractionCompleted: nil,
                stage: "Downloading",
                operation: .coreInstall
            )
        )
        let task = Task<String, Never> { @MainActor [weak self] in
            guard let self else { return "" }
            defer { self.finishInFlightRuntimeTask(key: key, generation: gen) }
            guard let runtimeUpdateService = self.runtimeUpdateService else { return "" }
            do {
                _ = try await runtimeUpdateService.ensureRetroArchCore(for: system) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.publishInstallProgress(key: key, generation: gen, progress: progress)
                    }
                }
                await self.refreshRuntimes()
                self.finishInFlightRuntimeTask(key: key, generation: gen)
                return "Installed \(coreLabel)."
            } catch is CancellationError {
                return "Cancelled installing \(coreLabel)."
            } catch {
                let msg = "Failed to install \(coreLabel): \(error.localizedDescription)"
                if !suppressGlobalError { self.errorMessage = msg }
                return msg
            }
        }
        inFlightRuntimeInstallTasks[key] = (generation: gen, task: task)
        return await task.value
    }

    /// Prepares non-emulator PC tools (`depotdownloader-arm64` and `windows-proton`) when Windows Steam
    /// games are present. Emulators are NEVER auto-installed in the background — they are strictly
    /// user-chosen suggestions installed only after the user selects an option.
    func autoInstallMissingDependenciesInBackground(
        for systems: Set<PlatformSystem>,
        includeWindowsSteam: Bool
    ) async {
        guard runtimeUpdateService != nil else { return }
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            return
        }
        await refreshRuntimes()

        if includeWindowsSteam && !depotDownloaderStatus.isReady && !userUninstalledRuntimeIDs.contains("depotdownloader-arm64") {
            await refreshSingleRuntimeUpdateInfo(id: "depotdownloader-arm64")
            if case .installAvailable(_, .some, _, _) = runtimeUpdatesByID["depotdownloader-arm64"]?.state {
                _ = await installOrUpdateRuntime(id: "depotdownloader-arm64")
            }
        }
        if systems.contains(.windows) && hostCapabilities.supportsWindowsARM64Runtime && !userUninstalledRuntimeIDs.contains(RunnerID.windowsProton.rawValue) {
            let protonReady = runtimeSummaries.first { $0.runnerID == .windowsProton }?.status.isReady ?? false
            if !protonReady {
                await refreshSingleRuntimeUpdateInfo(id: RunnerID.windowsProton.rawValue)
                if case .installAvailable(_, .some, _, _) = runtimeUpdatesByID[RunnerID.windowsProton.rawValue]?.state {
                    _ = await installOrUpdateRuntime(id: RunnerID.windowsProton.rawValue)
                }
            }
        }

        await refreshRuntimes()
    }

    func refreshArtworkCacheUsage() async {
        guard let artworkManager else { return }
        let usage = await artworkManager.cacheDiskUsage()
        artworkAutomatedCacheBytes = usage.automatedBytes
        artworkCustomOverrideBytes = usage.customOverrideBytes
        unhydratedRemoteArtworkCount = await artworkManager.unhydratedRemoteArtworkCount()
    }

    @discardableResult
    func clearArtworkCache() async -> Bool {
        guard let artworkManager else { return false }
        backgroundArtworkTask?.cancel()
        backgroundArtworkProgressText = nil
        suppressAutoHydrationAfterClear = true
        artworkCheckedSignatureByGameID.removeAll()
        detailArtworkHydratedGameIDs.removeAll()
        persistArtworkCheckedSignatures()
        do {
            try await artworkManager.clearAutomatedCache()
            await reloadFromDatabase()
            await refreshArtworkCacheUsage()
            return true
        } catch {
            self.errorMessage = "Could not clear artwork cache: \(error.localizedDescription)"
            return false
        }
    }

    func hydrateClearedRemoteArtwork() async -> Int {
        guard let artworkManager else { return 0 }
        suppressAutoHydrationAfterClear = false
        artworkCheckedSignatureByGameID.removeAll()
        detailArtworkHydratedGameIDs.removeAll()
        persistArtworkCheckedSignatures()
        isHydratingArtwork = true
        defer { isHydratingArtwork = false }
        let restored = await artworkManager.hydrateClearedRemoteArtwork()
        await reloadFromDatabase()
        await refreshArtworkCacheUsage()
        return restored
    }

    func dismissError() {
        errorMessage = nil
    }

    // MARK: - Unified Achievements Actions

    func refreshAchievementsFromDB() async {
        let epoch = achievementsAccountEpoch
        if let achievementsService {
            raSession = await achievementsService.currentRetroAchievementsSession()
        }
        guard epoch == achievementsAccountEpoch else { return }
        guard let repository else { return }
        let steamAcct = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        let raAcct = raSession?.username
        let activeSteam: String? = (isSteamConnected && !steamAcct.isEmpty) ? steamAcct : nil
        if activeSteam == nil && raAcct == nil {
            self.achievementFeed = []
            self.achievementKPIs = AchievementKPIs()
            self.achievementSummariesByGameID = [:]
            self.gameAchievementsByGameID = [:]
            return
        }
        do {
            async let feed = repository.fetchUnifiedAchievementFeed(
                limit: 500,
                steamAccountID: activeSteam,
                raAccountID: raAcct
            )
            async let kpis = repository.fetchAchievementKPIs(
                steamAccountID: activeSteam,
                raAccountID: raAcct
            )
            async let summaries = repository.fetchAchievementSummariesByGameID(
                steamAccountID: activeSteam,
                raAccountID: raAcct
            )
            let loadedFeed = try await feed
            let loadedKPIs = try await kpis
            let loadedSummaries = try await summaries
            guard epoch == achievementsAccountEpoch else { return }
            self.achievementFeed = loadedFeed
            self.achievementKPIs = loadedKPIs
            self.achievementSummariesByGameID = loadedSummaries
        } catch {
            self.achievementStatusMessage = "Could not load achievements: \(error.localizedDescription)"
        }
    }

    func loginRetroAchievements(username: String, password: String, webAPIKey: String?) async -> String? {
        guard let achievementsService else {
            return "Lar Games couldn't open your library. Quit and reopen the app."
        }
        do {
            let info = try await achievementsService.loginRetroAchievements(
                username: username,
                password: password,
                webAPIKey: webAPIKey
            )
            raSession = info
            refreshCredentialState()
            achievementStatusMessage = "Signed in to RetroAchievements as \(info.username). Syncing achievements…"
            await refreshAchievementsFromDB()
            Task { [weak self] in
                await self?.syncAllAchievements()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func saveRetroAchievementsWebAPIKey(_ apiKey: String) async -> String? {
        guard let achievementsService else {
            return "Lar Games couldn't open your library. Quit and reopen the app."
        }
        do {
            try await achievementsService.saveRetroAchievementsWebAPIKey(apiKey)
            raSession = await achievementsService.currentRetroAchievementsSession()
            providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
            credentialsRevision += 1
            achievementStatusMessage = apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Removed RetroAchievements Web API key."
                : "Saved RetroAchievements Web API key."
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func signOutRetroAchievements() {
        achievementsAccountEpoch += 1
        gameAchievementsByGameID.removeAll()
        gameAchievementErrorByGameID.removeAll()
        Task {
            guard let achievementsService else { return }
            try? await achievementsService.signOutRetroAchievements()
            raSession = nil
            providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
            credentialsRevision += 1
            achievementStatusMessage = "Signed out of RetroAchievements."
            await refreshAchievementsFromDB()
        }
    }

    func syncAllAchievements() async {
        guard let achievementsService else { return }
        if isSyncingAchievements {
            needsResyncAchievements = true
            return
        }
        isSyncingAchievements = true
        defer { isSyncingAchievements = false }

        repeat {
            needsResyncAchievements = false
            let epoch = achievementsAccountEpoch
            let trimmedSteam = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSteam.isEmpty && hasSteamQRSession {
                switch await achievementsService.resolveSteamCredentialResult(steamID64: trimmedSteam) {
                case .sessionExpired:
                    if epoch == achievementsAccountEpoch {
                        steamSessionExpired = true
                    }
                case .available:
                    if epoch == achievementsAccountEpoch {
                        steamSessionExpired = false
                    }
                case .temporarilyUnavailable, .notSignedIn:
                    break
                }
            }
            let summary = await achievementsService.syncAll(games: games, steamID64: steamID64)
            guard epoch == achievementsAccountEpoch else {
                continue
            }
            await reloadFromDatabase()
            await refreshAchievementsFromDB()
            var parts: [String] = []
            if summary.steamGamesSynced > 0 {
                parts.append("\(summary.steamGamesSynced) Steam \(summary.steamGamesSynced == 1 ? "game" : "games")")
            }
            if summary.raGamesSynced > 0 {
                parts.append("\(summary.raGamesSynced) RetroAchievements \(summary.raGamesSynced == 1 ? "game" : "games")")
            }
            if parts.isEmpty {
                achievementStatusMessage = summary.warnings.first ?? "Sync finished with no new achievements."
            } else {
                let achWord = summary.totalAchievementsUpserted == 1 ? "achievement" : "achievements"
                let matched = summary.promotedROMsCount > 0 ? " (\(summary.promotedROMsCount) \(summary.promotedROMsCount == 1 ? "ROM" : "ROMs") matched)" : ""
                achievementStatusMessage = "Synced \(summary.totalAchievementsUpserted) \(achWord) across \(parts.joined(separator: " and "))\(matched)."
            }
        } while needsResyncAchievements
    }

    // MARK: - Safe Unified Save Vault Actions

    func refreshSaveVaultSummary() async {
        if let saveVaultManager {
            saveVaultStats = await saveVaultManager.vaultStats()
            pendingLocalUndos = await saveVaultManager.pendingLocalUndos()
            corruptedRecoveryJournalCount = await saveVaultManager.corruptedJournalCount()
        }
        if let sessionMonitor {
            pendingRecoveryLockedGameIDs = await sessionMonitor.pendingRecoveryLockedGameIDs()
            globalVaultRecoveryBarrier = await sessionMonitor.globalVaultRecoveryBarrier()
        }
        await refreshSharedLockedGameIDs()
        guard let repository else { return }
        if let counts = try? await repository.fetchSaveSnapshotCountsByGameID() {
            saveSnapshotCountsByGameID = counts
        }
        if let saveVaultManager {
            var undoMap: [String: Bool] = [:]
            for game in games {
                if await saveVaultManager.hasUnconsumedUndo(for: game.id) {
                    undoMap[game.id] = true
                }
            }
            undoAvailableByGameID = undoMap
        }
    }

    private func refreshSharedLockedGameIDs() async {
        guard let sessionMonitor else { return }
        // Only inspect when at least one session or pending recovery lock is active (zero work when idle!)
        guard !activeSessionsByGameID.isEmpty || !pendingRecoveryLockedGameIDs.isEmpty else {
            sharedLockedGameIDs = []
            sharedPendingRecoveryGameIDs = []
            return
        }
        var locked: Set<String> = []
        var pendingShared: Set<String> = []
        for game in games where activeSessionsByGameID[game.id] == nil && !pendingRecoveryLockedGameIDs.contains(game.id) {
            let plan = await resolveSavePlan(for: game)
            for spec in plan.specs where spec.isolation == .sharedDirectory {
                if await sessionMonitor.isSaveContainerPendingRecovery(spec.path) {
                    pendingShared.insert(game.id)
                    locked.insert(game.id)
                    break
                } else if await sessionMonitor.isSaveContainerLocked(spec.path) {
                    locked.insert(game.id)
                    break
                }
            }
        }
        sharedLockedGameIDs = locked
        sharedPendingRecoveryGameIDs = pendingShared
    }

    private func refreshSaveLocationStatus(forGameID gameID: String) async {
        guard let updated = games.first(where: { $0.id == gameID }) else { return }
        let savePlan = await resolveSavePlan(for: updated)
        hasSaveLocationsByGameID[gameID] = !savePlan.specs.isEmpty
    }

    func inspectSaveRootsOffMain(for plan: ResolvedSavePlan) async -> [SaveRootStatusViewModel] {
        let specs = plan.specs
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            return specs.map { spec in
                let mounted = DurableFileIO.isTargetVolumeMounted(forPath: spec.path)
                let exists = mounted && fm.fileExists(atPath: spec.path)
                return SaveRootStatusViewModel(
                    id: spec.id,
                    rootID: spec.rootID,
                    path: spec.path,
                    isolation: spec.isolation,
                    isUnscopedShared: spec.isolation == .sharedDirectory && spec.globPatterns.isEmpty,
                    isMounted: mounted,
                    existsOnDisk: exists,
                    note: spec.note
                )
            }
        }.value
    }

    func resolveSavePlan(for libraryGame: LibraryGame) async -> ResolvedSavePlan {
        if let previewPlan = previewSavePlansByGameID[libraryGame.id] {
            return previewPlan
        }
        guard let savePathResolver else {
            return ResolvedSavePlan(gameID: libraryGame.id, specs: [])
        }
        let inst = preferredInstallation(for: libraryGame)
        let profile = profileStore.mergedProfile(for: libraryGame.game)
        let preferredSystemRunner = preferredEmulatorBySystem[libraryGame.game.platformSystem]
            ?? (libraryGame.game.platformSystem.isEmulated ? resolvedRunnerID(for: libraryGame.game.platformSystem) : nil)
        return await savePathResolver.resolve(
            for: libraryGame.game,
            installation: inst,
            override: libraryGame.override,
            profile: profile,
            preferredSystemRunnerID: preferredSystemRunner
        )
    }

    func loadSaveSnapshots(for gameID: String) async {
        guard let repository else { return }
        if let snaps = try? await repository.fetchSaveSnapshots(gameID: gameID) {
            saveSnapshotsByGameID[gameID] = snaps
        }
        if let saveVaultManager {
            undoAvailableByGameID[gameID] = await saveVaultManager.hasUnconsumedUndo(for: gameID)
        }
    }

    func createManualSaveSnapshot(for libraryGame: LibraryGame, note: String? = nil) async {
        guard let saveVaultManager, !isPerformingSaveVaultOp else { return }
        isPerformingSaveVaultOp = true
        defer { isPerformingSaveVaultOp = false }
        let plan = await resolveSavePlan(for: libraryGame)
        do {
            let outcome = try await saveVaultManager.createSnapshot(
                gameID: libraryGame.id,
                savePlan: plan,
                trigger: .manual,
                note: note,
                settleMilliseconds: 200
            )
            switch outcome {
            case let .created(record):
                let fWord = record.fileCount == 1 ? "file" : "files"
                saveVaultStatusMessage = "Saved snapshot of \(record.fileCount) \(fWord) (\(Self.formatByteCount(record.totalBytes))) for \(libraryGame.game.title)."
            case .unchanged:
                saveVaultStatusMessage = "Saves for \(libraryGame.game.title) are unchanged since the latest snapshot."
            }
            await loadSaveSnapshots(for: libraryGame.id)
            await refreshSaveVaultSummary()
        } catch {
            saveVaultStatusMessage = error.localizedDescription
        }
    }

    func restoreSaveSnapshot(_ snapshot: SaveSnapshotRecord, for libraryGame: LibraryGame) async {
        guard let saveVaultManager, !isPerformingSaveVaultOp else { return }
        isPerformingSaveVaultOp = true
        defer { isPerformingSaveVaultOp = false }
        let plan = await resolveSavePlan(for: libraryGame)
        do {
            let outcome = try await saveVaultManager.restoreSnapshot(snapshot, approvedSavePlan: plan)
            if snapshot.trigger == .preRestore {
                if outcome.restoredFileCount == 0 && outcome.prunedFileCount == 0 {
                    saveVaultStatusMessage = "No files were reverted for \(libraryGame.game.title) (live saves were already modified or absent). Undo remains available."
                } else {
                    saveVaultStatusMessage = "Undid restore for \(libraryGame.game.title): \(outcome.restoredFileCount) restored, \(outcome.prunedFileCount) removed."
                }
            } else {
                let fWord = outcome.restoredFileCount == 1 ? "file" : "files"
                let promoNote = outcome.promotedToVault
                    ? "A backup of your previous saves was added to Save Vault."
                    : "Save Vault is offline — your previous saves are backed up locally and Undo is ready."
                saveVaultStatusMessage = "Restored \(outcome.restoredFileCount) \(fWord) for \(libraryGame.game.title). \(promoNote)"
            }
            await loadSaveSnapshots(for: libraryGame.id)
            await refreshSaveVaultSummary()
        } catch {
            saveVaultStatusMessage = error.localizedDescription
            await refreshSaveVaultSummary()
        }
    }

    func undoLastRestore(for libraryGame: LibraryGame) async {
        guard let saveVaultManager, !isPerformingSaveVaultOp else { return }
        isPerformingSaveVaultOp = true
        defer { isPerformingSaveVaultOp = false }
        let plan = await resolveSavePlan(for: libraryGame)
        do {
            let outcome = try await saveVaultManager.undoLastRestore(
                for: libraryGame.id,
                gameTitle: libraryGame.game.title,
                approvedSavePlan: plan
            )
            if outcome.undoSnapshotID == nil && outcome.restoredFileCount == 0 && outcome.deletedCreatedFileCount == 0 {
                let cCount = outcome.preservedConflictPaths.count
                if cCount > 0 {
                    let fWord = cCount == 1 ? "file" : "files"
                    saveVaultStatusMessage = "No files were reverted for \(libraryGame.game.title) (preserved \(cCount) modified \(fWord)). Undo remains available."
                } else {
                    saveVaultStatusMessage = "No files were reverted for \(libraryGame.game.title) (no matching files remained to restore or remove). Undo remains available."
                }
            } else {
                let cCount = outcome.preservedConflictPaths.count
                let fWord = cCount == 1 ? "file" : "files"
                let conflictNote = cCount == 0
                    ? ""
                    : " Preserved \(cCount) \(fWord) modified since restore."
                saveVaultStatusMessage = "Undid last restore for \(libraryGame.game.title): \(outcome.restoredFileCount) restored, \(outcome.deletedCreatedFileCount) removed.\(conflictNote)"
            }
            await loadSaveSnapshots(for: libraryGame.id)
            await refreshSaveVaultSummary()
        } catch {
            saveVaultStatusMessage = error.localizedDescription
            await refreshSaveVaultSummary()
        }
    }

    @discardableResult
    func setCustomSaveVaultPath(_ path: String) async -> Bool {
        guard let saveVaultManager else {
            saveVaultStatusMessage = "Save Vault is unavailable."
            return false
        }
        guard !isChangingRuntimeLocation else {
            saveVaultStatusMessage = "Wait for the storage location change to finish before moving Save Vault."
            return false
        }
        guard !isPerformingSaveVaultOp else {
            saveVaultStatusMessage = "Another Save Vault operation is currently in progress."
            return false
        }
        let targetURL = URL(fileURLWithPath: path, isDirectory: true)
        let targetCanon = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
        let forbiddenContainers = [paths.emulatorDataRootDirectory, paths.runtimesDirectory]
        for forbidden in forbiddenContainers {
            let forbCanon = forbidden.resolvingSymlinksInPath().standardizedFileURL.path
            let forbPrefix = forbCanon.hasSuffix("/") ? forbCanon : forbCanon + "/"
            if targetCanon == forbCanon || targetCanon.hasPrefix(forbPrefix) {
                saveVaultStatusMessage = "Save Vault cannot be placed inside \(forbidden.lastPathComponent). Choose a separate folder."
                return false
            }
        }
        isPerformingSaveVaultOp = true
        defer { isPerformingSaveVaultOp = false }
        do {
            let migrated = try await saveVaultManager.migrateVaultRoot(to: targetURL)
            customSaveVaultPath = path
            await retryPendingVaultPromotions()
            await refreshSaveVaultSummary()
            saveVaultStatusMessage = migrated > 0
                ? "Save Vault now uses \(path). Your snapshots were copied there."
                : "Save Vault location updated to \(path)."
            return true
        } catch {
            saveVaultStatusMessage = error.localizedDescription
            return false
        }
    }

    func useICloudSaveVault() async {
        let iCloudBase = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/Lar Games Vault", isDirectory: true)
        _ = await setCustomSaveVaultPath(iCloudBase.path)
    }

    @discardableResult
    func useDefaultLocalSaveVault() async -> Bool {
        guard let saveVaultManager else {
            saveVaultStatusMessage = "Save Vault is unavailable."
            return false
        }
        guard !isChangingRuntimeLocation else {
            saveVaultStatusMessage = "Wait for the storage location change to finish before moving Save Vault."
            return false
        }
        guard !isPerformingSaveVaultOp else {
            saveVaultStatusMessage = "Another Save Vault operation is currently in progress."
            return false
        }
        isPerformingSaveVaultOp = true
        defer { isPerformingSaveVaultOp = false }
        do {
            let migrated = try await saveVaultManager.migrateVaultRoot(to: paths.defaultSaveVaultDirectory)
            customSaveVaultPath = nil
            await retryPendingVaultPromotions()
            await refreshSaveVaultSummary()
            let locationLabel = paths.isUsingCustomStorageRoot ? "your App Storage Location" : "This Mac"
            saveVaultStatusMessage = migrated > 0
                ? "Save Vault now uses \(locationLabel). Your snapshots were copied there."
                : "Save Vault now uses \(locationLabel)."
            return true
        } catch {
            saveVaultStatusMessage = error.localizedDescription
            return false
        }
    }

    func retryPendingVaultPromotions() async {
        guard let saveVaultManager else { return }
        let report = await saveVaultManager.reconcilePendingRecoveriesOnStartup()
        if report.promotedPendingCount > 0 {
            let plural = report.promotedPendingCount == 1 ? "backup" : "backups"
            saveVaultStatusMessage = "Synced \(report.promotedPendingCount) pending pre-restore \(plural) to Save Vault."
        }
        await refreshSaveVaultSummary()
        saveVaultRefreshToken += 1
    }

    /// Lazily hydrates hero, logo, and icon artwork the first time a user opens `GameDetailView`
    /// for a game whose startup scan only cached its `.cover`. Never overwrites user artwork overrides.
    private func hydrateDetailArtworkIfNeeded(for libraryGame: LibraryGame) {
        guard let artworkManager, !suppressAutoHydrationAfterClear else { return }
        guard !detailArtworkHydratedGameIDs.contains(libraryGame.id) else { return }
        let cacheRoot = paths.artworkCacheDirectory
        func hasCachedSlot(_ slot: ArtworkSlot) -> Bool {
            guard let rec = libraryGame.artwork[slot] else { return false }
            if let rel = rec.localCachePath, !rel.isEmpty {
                return FileManager.default.fileExists(atPath: cacheRoot.appendingPathComponent(rel).path)
            }
            if let src = rec.sourceURL, src.hasPrefix("/") {
                return FileManager.default.fileExists(atPath: src)
            }
            return false
        }
        let needsHero = !hasCachedSlot(.hero)
        let needsLogo = !hasCachedSlot(.logo)
        guard needsHero || needsLogo else {
            detailArtworkHydratedGameIDs.insert(libraryGame.id)
            return
        }
        detailArtworkHydratedGameIDs.insert(libraryGame.id)
        let configs = artworkProviderConfigs
        Task { [weak self] in
            guard let self else { return }
            let report = await artworkManager.scrapeAllSlots(for: libraryGame, configs: configs, overwriteNonUser: false)
            if !report.updatedSlots.isEmpty {
                await self.reloadFromDatabase()
                await self.refreshArtworkCacheUsage()
            } else if !report.failedProviders.isEmpty {
                // Allow retry later if any provider failed transiently (e.g. offline/timeout/5xx).
                self.detailArtworkHydratedGameIDs.remove(libraryGame.id)
            }
        }
    }

    /// Loads per-game achievements & session history for `GameDetailView`, triggering an on-demand
    /// achievement fetch if the user is signed in and this game has not been synced yet, plus lazy
    /// hero/logo artwork hydration when opening Game Details for the first time.
    func loadGameDetailsData(for libraryGame: LibraryGame, forceSyncAchievements: Bool = false) async {
        guard let repository else { return }
        hydrateDetailArtworkIfNeeded(for: libraryGame)
        let epoch = achievementsAccountEpoch
        let steamAcct = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeSteam: String? = (isSteamConnected && !steamAcct.isEmpty) ? steamAcct : nil
        let raAcct = raSession?.username

        if let sessions = try? await repository.fetchPlaySessions(gameID: libraryGame.id) {
            gameSessionsByGameID[libraryGame.id] = sessions
        }
        let savePlan = await resolveSavePlan(for: libraryGame)
        hasSaveLocationsByGameID[libraryGame.id] = !savePlan.specs.isEmpty
        if activeSteam != nil || raAcct != nil {
            if let existing = try? await repository.fetchAchievements(
                forGameID: libraryGame.id,
                steamAccountID: activeSteam,
                raAccountID: raAcct
            ) {
                guard epoch == achievementsAccountEpoch else { return }
                gameAchievementsByGameID[libraryGame.id] = existing
                let shouldFetch: Bool = forceSyncAchievements || existing.isEmpty
                let canSyncThisGame = (libraryGame.game.source == .steam && activeSteam != nil)
                    || (libraryGame.game.source == .rom && raAcct != nil && RetroAchievementsHasher.supports(system: libraryGame.game.platformSystem))
                if shouldFetch && canSyncThisGame, let achievementsService, !syncingSingleGameIDs.contains(libraryGame.id) {
                    syncingSingleGameIDs.insert(libraryGame.id)
                    defer { syncingSingleGameIDs.remove(libraryGame.id) }
                    gameAchievementErrorByGameID.removeValue(forKey: libraryGame.id)
                    let outcome = await achievementsService.syncSingleGameDetailed(libraryGame, steamID64: steamID64)
                    guard epoch == achievementsAccountEpoch else { return }
                    if outcome.sessionExpired {
                        steamSessionExpired = true
                    }
                    if let errMsg = outcome.errorMessage {
                        gameAchievementErrorByGameID[libraryGame.id] = errMsg
                    }
                    if let updated = try? await repository.fetchAchievements(
                        forGameID: libraryGame.id,
                        steamAccountID: activeSteam,
                        raAccountID: raAcct
                    ) {
                        guard epoch == achievementsAccountEpoch else { return }
                        gameAchievementsByGameID[libraryGame.id] = updated
                    }
                    await refreshAchievementsFromDB()
                }
            }
        } else {
            gameAchievementsByGameID[libraryGame.id] = []
        }
    }

    private func handleSessionFinished(_ session: PlaySessionRecord) async {
        let showedWindow = presentation.ended(sessionID: session.id)
        let wasStopped = stoppedGameIDs.remove(session.gameID) != nil
        if !showedWindow, !wasStopped, session.durationSeconds < 30,
           let title = games.first(where: { $0.id == session.gameID })?.game.title {
            errorMessage = "\(title) closed before it opened. Try again, or check its settings in Game Options."
        }
        await reloadFromDatabase()
        await capturePostExitSnapshot(for: session)
        if let updatedGame = games.first(where: { $0.id == session.gameID }) {
            await loadGameDetailsData(for: updatedGame, forceSyncAchievements: true)
        }
    }

    private func capturePostExitSnapshot(for session: PlaySessionRecord) async {
        guard let saveVaultManager,
              let libraryGame = games.first(where: { $0.id == session.gameID }) else { return }
        let plan = await resolveSavePlan(for: libraryGame)
        guard !plan.specs.isEmpty else { return }
        do {
            _ = try await saveVaultManager.createSnapshot(
                gameID: libraryGame.id,
                savePlan: plan,
                trigger: .postExit,
                note: nil,
                settleMilliseconds: 500
            )
            await loadSaveSnapshots(for: libraryGame.id)
            await refreshSaveVaultSummary()
            saveVaultRefreshToken += 1
        } catch {
            saveVaultStatusMessage = "Automatic save snapshot for \(libraryGame.game.title) failed: \(error.localizedDescription)"
        }
    }

    /// What the selected page shows, so a view can tell when that changed.
    var libraryQuery: LibraryQuery {
        LibraryQuery(
            section: selectedSection, filter: filterMode, sort: sortMode,
            text: selectedSection == .search ? searchText.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            revision: library.revision
        )
    }

    var filteredGames: [LibraryGame] {
        let query = libraryQuery
        if let cached = filteredGamesCache, cached.key == query { return cached.games }
        let games = library.games(matching: query)
        filteredGamesCache = (query, games)
        return games
    }

    var selectedGame: LibraryGame? {
        selectedGameID.flatMap(game(id:))
    }

    static func formatPlaytime(seconds: Int) -> String {
        guard seconds > 0 else { return "Unplayed" }
        if seconds < 60 {
            return "< 1m"
        }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    static func formatSessionDuration(seconds: Int) -> String {
        guard seconds > 0 else { return "0s" }
        if seconds < 60 {
            return "\(seconds)s"
        }
        return formatPlaytime(seconds: seconds)
    }

    static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

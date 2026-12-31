import AppKit
import Foundation
import LarGamesCore
import Observation

enum SidebarSection: Hashable, Identifiable {
    case allGames
    case recentlyPlayed
    case favorites
    case platform(PlatformSystem)
    case achievements
    case saveVault
    case runtimes

    var id: String {
        switch self {
        case .allGames: return "all"
        case .recentlyPlayed: return "recent"
        case .favorites: return "favorites"
        case let .platform(sys): return "platform:\(sys.rawValue)"
        case .achievements: return "achievements"
        case .saveVault: return "saveVault"
        case .runtimes: return "runtimes"
        }
    }

    var title: String {
        switch self {
        case .allGames: return "All Games"
        case .recentlyPlayed: return "Recently Played"
        case .favorites: return "Favorites"
        case let .platform(sys): return sys.displayName
        case .achievements: return "Achievements"
        case .saveVault: return "Save Vault"
        case .runtimes: return "Runtimes & Updates"
        }
    }

    var systemImage: String {
        switch self {
        case .allGames: return "square.grid.2x2"
        case .recentlyPlayed: return "clock"
        case .favorites: return "star"
        case let .platform(sys): return sys.sfSymbolName
        case .achievements: return "trophy"
        case .saveVault: return "externaldrive.badge.checkmark"
        case .runtimes: return "shippingbox"
        }
    }
}

enum LibraryFilterMode: String, CaseIterable, Identifiable {
    case all = "All"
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
        case .nintendoSwitch: return "gamecontroller"
        case .psp, .gameBoy, .gameBoyColor, .gameBoyAdvance, .nds, .n3ds, .gameGear, .neoGeoPocket:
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

@MainActor
@Observable
final class AppState {
    private static let displayPolicyKey = "works.lar.games.globalDisplayPolicy"
    private static let gridAspectModeKey = "works.lar.games.gridAspectMode"
    private static let artworkProvidersKey = "works.lar.games.artworkProviders"
    private static let customConsoleArtFolderKey = "works.lar.games.customConsoleArtFolder"
    private static let steamID64Key = "works.lar.games.steamID64"

    let paths: LarGamesPaths
    let hostCapabilities: HostCapabilities
    private let secretStore: any SecretStore
    private let workspaceBridge: any WorkspaceSessionBridge
    private let profileStore: CompatibilityProfileStore
    private var repository: LibraryRepository?
    private var scanner: LibraryScannerCoordinator?
    private var artworkManager: ArtworkManager?
    private var runtimeManager: RuntimeManager?
    private var runnerRegistry: RunnerRegistry?
    private var sessionMonitor: ProcessSessionMonitor?
    private let steamClient: SteamWebAPIClient
    private var pendingRescan = false

    var games: [LibraryGame] = []
    var folders: [LibraryFolder] = []
    var selectedSection: SidebarSection = .allGames
    var selectedGameID: String?
    var searchText: String = ""
    var filterMode: LibraryFilterMode = .all
    var sortMode: LibrarySortMode = .title
    var isScanning: Bool = false
    var isScrapingArtwork: Bool = false
    var isHydratingArtwork: Bool = false
    var isRefreshingRuntimes: Bool = false
    var isSyncingSteamOwned: Bool = false
    var lastScanSummary: LibraryScanSummary?
    var statusMessage: String?
    var errorMessage: String?
    var isCouchModeActive: Bool = false
    var artworkAutomatedCacheBytes: Int64 = 0
    var artworkCustomOverrideBytes: Int64 = 0
    var unhydratedRemoteArtworkCount: Int = 0
    var artworkCacheBytes: Int64 { artworkAutomatedCacheBytes + artworkCustomOverrideBytes }
    /// Live runtime verification summaries for `RuntimesView`.
    var runtimeSummaries: [DetectedRuntimeSummary] = []
    var depotDownloaderStatus: RuntimeStatus = .missing(guidance: "Install managed arm64 DepotDownloader to download Windows Steam depots directly.")
    /// Live active/launching sessions keyed by `gameID`.
    var activeSessionsByGameID: [String: ActiveSessionState] = [:]
    /// Games currently preparing a launch (disables double-click reentrancy).
    var launchingGameIDs: Set<String> = []
    /// Live install status text keyed by `gameID` (STRICTLY while an install is actively running).
    var installProgressByGameID: [String: String] = [:]
    /// Dismissible post-install outcome notice keyed by `gameID` (never disables Play/Install!).
    var installStatusBannerByGameID: [String: String] = [:]
    /// Active interactive install sheet & streaming terminal/QR lines.
    var activeInstallSheet: InstallSheetContext?
    var installingGameID: String?
    var activeInstallID: UUID?
    var activeInstallPhase: InstallAttemptPhase = .idle
    var installTerminalLines: [String] = []
    private var activeInstallTask: Task<Void, Never>?
    /// Set when a launch finds multiple candidate executables so the user can choose once.
    var ambiguousExecutablePrompt: AmbiguousExecutablePrompt?
    /// Cached in-memory credential presence map so SwiftUI `body` never queries Keychain synchronously.
    var providerCredentialStatus: [ArtworkProviderID: Bool] = [:]
    var hasSteamWebAPIKey: Bool = false
    /// Incremented whenever Keychain credentials change so Settings UI refreshes cleanly.
    var credentialsRevision: Int = 0

    var steamID64: String {
        didSet {
            let trimmed = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: Self.steamID64Key)
            } else {
                UserDefaults.standard.set(trimmed, forKey: Self.steamID64Key)
            }
        }
    }

    var globalDisplayPolicy: DisplayPolicy {
        didSet {
            UserDefaults.standard.set(globalDisplayPolicy.rawValue, forKey: Self.displayPolicyKey)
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

    var customConsoleArtFolderPath: String? {
        didSet {
            if let path = customConsoleArtFolderPath, !path.isEmpty {
                UserDefaults.standard.set(path, forKey: Self.customConsoleArtFolderKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.customConsoleArtFolderKey)
            }
        }
    }

    init(paths: LarGamesPaths = .defaultLocal(), secretStore: any SecretStore = KeychainStore()) {
        self.paths = paths
        self.hostCapabilities = .current
        self.secretStore = secretStore
        self.workspaceBridge = WorkspaceSessionBridgeImpl()
        self.profileStore = CompatibilityProfileStore(userOverridesURL: paths.compatibilityOverridesURL)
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
        let savedSteamID = UserDefaults.standard.string(forKey: Self.steamID64Key) ?? ""

        self.globalDisplayPolicy = savedPolicy
        self.gridAspectMode = savedAspect
        self.artworkProviderConfigs = savedConfigs
        self.customConsoleArtFolderPath = savedConsoleArt
        self.steamID64 = savedSteamID
        self.providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
        self.hasSteamWebAPIKey = secretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)

        let rtManager = RuntimeManager(paths: paths, hostCapabilities: hostCapabilities)
        self.runtimeManager = rtManager
        self.runnerRegistry = RunnerRegistry(
            runtimeManager: rtManager,
            paths: paths,
            hostCapabilities: hostCapabilities,
            profileStore: profileStore,
            screenMetricsProvider: {
                await MainActor.run {
                    WorkspaceSessionBridgeImpl.currentMainScreenMetrics()
                }
            }
        )

        do {
            let db = try SQLiteDatabase(path: paths.databaseURL.path)
            let repo = LibraryRepository(database: db)
            self.repository = repo
            self.scanner = LibraryScannerCoordinator(repository: repo)
            let cache = ArtworkDiskCache(rootDirectory: paths.artworkCacheDirectory)
            self.artworkManager = ArtworkManager(repository: repo, cache: cache, secrets: secretStore)
            self.sessionMonitor = ProcessSessionMonitor(
                repository: repo,
                runtimeManager: rtManager,
                paths: paths,
                workspace: workspaceBridge,
                onSessionChange: { [weak self] in
                    Task { @MainActor [weak self] in
                        await self?.refreshActiveSessions()
                        await self?.reloadFromDatabase()
                    }
                }
            )
        } catch {
            self.errorMessage = "Could not open local library database: \(error.localizedDescription)"
        }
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
        previewActiveSessions: [ActiveSessionState] = []
    ) {
        self.paths = .defaultLocal()
        self.hostCapabilities = previewHostCapabilities
        let memStore = InMemorySecretStore(initial: previewSecrets)
        self.secretStore = memStore
        self.workspaceBridge = HeadlessWorkspaceBridge()
        self.profileStore = CompatibilityProfileStore()
        self.steamClient = SteamWebAPIClient()
        self.repository = nil
        self.scanner = nil
        self.artworkManager = nil
        self.runtimeManager = nil
        self.runnerRegistry = nil
        self.sessionMonitor = nil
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
        self.providerCredentialStatus = Self.computeCredentialStatus(using: memStore)
        self.hasSteamWebAPIKey = memStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
        self.runtimeSummaries = previewRuntimeSummaries
        self.depotDownloaderStatus = previewDepotDownloaderStatus
        self.activeSessionsByGameID = Dictionary(uniqueKeysWithValues: previewActiveSessions.map { ($0.gameID, $0) })
    }

    func bootstrap() async {
        // Reconcile any unfinished sessions BEFORE admitting launches!
        await sessionMonitor?.startupReconcile()
        await refreshActiveSessions()
        await reloadFromDatabase()
        await refreshArtworkCacheUsage()
        await refreshRuntimes()
        await scanLibrary()
    }

    func reloadFromDatabase() async {
        guard let repository else { return }
        do {
            async let loadedGames = repository.fetchLibraryGames()
            async let loadedFolders = repository.fetchLibraryFolders()
            self.games = try await loadedGames
            self.folders = try await loadedFolders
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
                let summary = try await scanner.scanAll()
                self.lastScanSummary = summary
                await reloadFromDatabase()
            } catch {
                self.errorMessage = "Library scan failed: \(error.localizedDescription)"
            }
        } while pendingRescan

        isScanning = false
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
            return "Local library database is unavailable."
        }
        do {
            try await repository.saveOverrideAndLocalPaths(
                override,
                installationID: installationID,
                customExecutablePath: customExecutablePath,
                winePrefixPath: winePrefixPath
            )
            await reloadFromDatabase()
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
            return "Local library database is unavailable."
        }
        do {
            try await repository.clearOverrideAndLocalPaths(
                gameID: gameID,
                installationID: installationID
            )
            await reloadFromDatabase()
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
        guard let idx = next.firstIndex(where: { $0.providerID == id }) else { return }
        let dest = min(max(idx + offset, 0), next.count - 1)
        guard dest != idx else { return }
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
                    && store.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
            case .steamGridDB:
                map[id] = store.hasSecret(forAccount: KeychainAccount.steamGridDBAPIKey)
            case .screenScraper:
                map[id] = store.hasSecret(forAccount: KeychainAccount.screenScraperDevID)
                    && store.hasSecret(forAccount: KeychainAccount.screenScraperDevPassword)
                    && store.hasSecret(forAccount: KeychainAccount.screenScraperUsername)
                    && store.hasSecret(forAccount: KeychainAccount.screenScraperPassword)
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
            providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
            hasSteamWebAPIKey = secretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
            credentialsRevision += 1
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
            providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
            hasSteamWebAPIKey = secretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
            credentialsRevision += 1
            return error.localizedDescription
        }
    }

    func saveSecret(_ value: String, forAccount account: String) -> String? {
        saveSecrets([(account: account, value: value)])
    }

    func deleteSecrets(forAccounts accounts: [String]) -> String? {
        do {
            for account in accounts {
                try secretStore.deleteSecret(forAccount: account)
            }
            providerCredentialStatus = Self.computeCredentialStatus(using: secretStore)
            hasSteamWebAPIKey = secretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
            credentialsRevision += 1
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: - Execution Engine, Runtimes & Steam Sync

    func activeSession(for gameID: String) -> ActiveSessionState? {
        activeSessionsByGameID[gameID]
    }

    func resolvedRunnerID(for game: LibraryGame) -> RunnerID {
        if let explicit = game.override?.runnerID {
            return explicit
        }
        if let inst = game.primaryInstallation {
            switch inst.buildVariant {
            case .macOS: return .nativeMacOS
            case .windows: return .windowsProton
            case .rom: break
            }
        }
        if let profileRunner = profileStore.mergedProfile(for: game.game)?.runnerID {
            return profileRunner
        }
        switch game.game.platformSystem {
        case .macOS: return .nativeMacOS
        case .windows: return .windowsProton
        case .psp: return .ppsspp
        case .gameCube, .wii: return .dolphin
        case .nintendoSwitch: return .switchMetal
        default: return .retroArch
        }
    }

    func effectiveDisplayPolicy(for game: LibraryGame) -> DisplayPolicy {
        if let overridePolicy = game.override?.displayPolicy {
            return overridePolicy
        }
        if let profilePolicy = profileStore.mergedProfile(for: game.game)?.displayPolicy {
            return profilePolicy
        }
        return globalDisplayPolicy
    }

    func displayPolicySourceCaption(for game: LibraryGame) -> String {
        if game.override?.displayPolicy != nil {
            return "Per-game override"
        }
        if profileStore.mergedProfile(for: game.game)?.displayPolicy != nil {
            return "Compatibility profile"
        }
        return "Global default"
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
           profilePref != .auto {
            let targetVariant: BuildVariant = (profilePref == .macOS) ? .macOS : .windows
            if let match = libraryGame.installations.first(where: { $0.buildVariant == targetVariant }) {
                return match
            }
        }
        return libraryGame.primaryInstallation
    }

    func resolvedDisplayPolicy(for game: LibraryGame) -> ResolvedDisplayPolicy {
        DisplayPolicyEngine.resolve(
            requested: effectiveDisplayPolicy(for: game),
            runnerID: resolvedRunnerID(for: game)
        )
    }

    func refreshActiveSessions() async {
        guard let sessionMonitor else { return }
        let live = await sessionMonitor.currentActiveSessions()
        activeSessionsByGameID = Dictionary(
            live.map { ($0.gameID, $0) },
            uniquingKeysWith: { existing, _ in existing }
        )
    }

    func flushSessionTimestampsForTermination() async {
        await sessionMonitor?.flushActiveSessionTimestamps()
    }

    func refreshRuntimes() async {
        guard let runtimeManager else { return }
        isRefreshingRuntimes = true
        defer { isRefreshingRuntimes = false }
        runtimeSummaries = await runtimeManager.inspectAllRuntimes()
        depotDownloaderStatus = await runtimeManager.resolveDepotDownloaderBinary()
    }

    func rollbackRuntime(runtimeID: String) async -> String {
        guard let runtimeManager else { return "Runtime manager is unavailable." }
        do {
            let target = try await runtimeManager.rollback(runtimeID: runtimeID)
            await refreshRuntimes()
            return "Rolled back \(runtimeID) to version \(target)."
        } catch {
            return error.localizedDescription
        }
    }

    /// Launches a game through its resolved `GameRunner` and `ProcessSessionMonitor`.
    /// Returns a human-readable error/status note if launch could not proceed, or `nil` on success.
    func launchGame(_ libraryGame: LibraryGame) async -> String? {
        guard !launchingGameIDs.contains(libraryGame.id) else { return nil }
        guard installingGameID != libraryGame.id else { return nil }
        guard let runnerRegistry, let sessionMonitor else {
            return "Launch engine is unavailable in preview mode."
        }
        guard let installation = preferredInstallation(for: libraryGame) else {
            return await presentInstallSheet(for: libraryGame)
        }

        launchingGameIDs.insert(libraryGame.id)
        defer { launchingGameIDs.remove(libraryGame.id) }

        let mergedProfile = profileStore.mergedProfile(for: libraryGame.game)
        guard let runner = runnerRegistry.resolveRunner(
            for: libraryGame.game,
            installation: installation,
            override: libraryGame.override,
            profile: mergedProfile
        ) else {
            return "No compatible runner found for \(libraryGame.game.platformSystem.displayName)."
        }

        let requestedPolicy = effectiveDisplayPolicy(for: libraryGame)

        do {
            let plan = try await runner.prepareLaunch(
                game: libraryGame.game,
                installation: installation,
                displayPolicy: requestedPolicy,
                profile: mergedProfile,
                override: libraryGame.override,
                credentialHandoff: nil
            )
            _ = try await sessionMonitor.launch(plan: plan)
            await refreshActiveSessions()
            return nil
        } catch let RunnerError.ambiguousExecutable(candidates) {
            ambiguousExecutablePrompt = AmbiguousExecutablePrompt(
                game: libraryGame,
                installation: installation,
                candidates: candidates
            )
            return nil
        } catch {
            let msg = error.localizedDescription
            self.errorMessage = msg
            return msg
        }
    }

    func confirmAmbiguousExecutable(prompt: AmbiguousExecutablePrompt, chosenPath: String) async {
        ambiguousExecutablePrompt = nil
        guard let repository else { return }
        do {
            try await repository.setCustomExecutablePath(installationID: prompt.installation.id, path: chosenPath)
            await reloadFromDatabase()
            if let refreshed = games.first(where: { $0.id == prompt.game.id }) {
                _ = await launchGame(refreshed)
            }
        } catch {
            self.errorMessage = "Could not save chosen executable: \(error.localizedDescription)"
        }
    }

    func stopGame(_ gameID: String) async {
        await sessionMonitor?.stopSession(gameID: gameID)
        await refreshActiveSessions()
    }

    func cancelLaunch(_ gameID: String, confirmAbort: Bool) async {
        await sessionMonitor?.cancelLaunchingUI(gameID: gameID, confirmAbortedByUser: confirmAbort)
        await refreshActiveSessions()
    }

    func presentInstallSheet(for libraryGame: LibraryGame) async -> String? {
        guard let appID = libraryGame.game.steamAppID else {
            return "Add local ROM or standalone macOS folders in Settings → Library."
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
            switch preferred {
            case .windows:
                return .windows
            case .macOS:
                return .macOS
            case .auto:
                if supportedBuilds.contains(.macOS) { return .macOS }
                return .windows
            }
        }()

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
        installStatusBannerByGameID.removeValue(forKey: gameID)
    }

    func startInstall(for libraryGame: LibraryGame, buildVariant: BuildVariant) {
        activeInstallTask?.cancel()
        let attemptID = UUID()
        activeInstallID = attemptID
        installingGameID = libraryGame.id
        activeInstallPhase = .running(attemptID)
        installTerminalLines = []
        installStatusBannerByGameID.removeValue(forKey: libraryGame.id)
        installProgressByGameID[libraryGame.id] = "Preparing installation…"

        activeInstallTask = Task { [weak self] in
            guard let self else { return }
            let result = await self.performInstall(libraryGame, preferredBuild: buildVariant, attemptID: attemptID)
            guard self.activeInstallID == attemptID else { return }
            self.installProgressByGameID.removeValue(forKey: libraryGame.id)
            self.installingGameID = nil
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
        activeInstallTask?.cancel()
        activeInstallTask = nil
        activeInstallID = nil
        if let id = installingGameID {
            installProgressByGameID.removeValue(forKey: id)
            installStatusBannerByGameID[id] = "Installation cancelled."
        }
        installingGameID = nil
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
            return .failed("Installation is unavailable in preview mode.")
        }
        guard let appID = libraryGame.game.steamAppID else {
            return .failed("Add local ROM or standalone macOS folders in Settings → Library.")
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
            return .failed("Runner \(runnerID.rawValue) is unavailable.")
        }

        let gameID = libraryGame.id

        do {
            try Task.checkCancellation()
            let outcome = try await runner.install(
                request: InstallRequest(game: libraryGame.game, preferredBuild: targetVariant)
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self, self.activeInstallID == attemptID else { return }
                    self.installProgressByGameID[gameID] = progress.message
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
                return .succeeded("Installed \(libraryGame.game.title) ready to play.")
            case let .handedOffToSteam(handedAppID):
                if Task.isCancelled { return .cancelled }
                if let url = URL(string: "steam://install/\(handedAppID)") {
                    _ = await workspaceBridge.openURL(url)
                }
                return .succeeded("Opened Steam to install \(libraryGame.game.title). Rescan Library once Steam finishes.")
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
        guard let repository else { return "Library database unavailable." }
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return "Enter your SteamID64 first." }
        guard let apiKey = try? secretStore.secret(forAccount: KeychainAccount.steamWebAPIKey),
              !apiKey.isEmpty
        else { return "Save your Steam Web API key in Keychain first." }

        isSyncingSteamOwned = true
        defer { isSyncingSteamOwned = false }
        do {
            let owned = try await steamClient.fetchOwnedGames(steamID64: trimmedID, apiKey: apiKey)
            try await repository.upsertOwnedSteamGames(owned)
            await reloadFromDatabase()
            return "Synced \(owned.count) owned Steam title\(owned.count == 1 ? "" : "s")."
        } catch {
            let msg = "Steam sync failed: \(error.localizedDescription)"
            self.errorMessage = msg
            return msg
        }
    }

    func refreshArtworkCacheUsage() async {
        guard let artworkManager else { return }
        let usage = await artworkManager.cacheDiskUsage()
        artworkAutomatedCacheBytes = usage.automatedBytes
        artworkCustomOverrideBytes = usage.customOverrideBytes
        unhydratedRemoteArtworkCount = await artworkManager.unhydratedRemoteArtworkCount()
    }

    func clearArtworkCache() async {
        guard let artworkManager else { return }
        do {
            try await artworkManager.clearAutomatedCache()
            await reloadFromDatabase()
            await refreshArtworkCacheUsage()
        } catch {
            self.errorMessage = "Could not clear artwork cache: \(error.localizedDescription)"
        }
    }

    func hydrateClearedRemoteArtwork() async -> Int {
        guard let artworkManager else { return 0 }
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

    // MARK: - Filtered / Derived Views

    var discoveredPlatforms: [(system: PlatformSystem, count: Int)] {
        var counts: [PlatformSystem: Int] = [:]
        for item in games {
            counts[item.game.platformSystem, default: 0] += 1
        }
        return counts
            .map { (system: $0.key, count: $0.value) }
            .sorted { $0.system.displayName < $1.system.displayName }
    }

    var filteredGames: [LibraryGame] {
        var list = games

        switch selectedSection {
        case .allGames:
            break
        case .recentlyPlayed:
            list = list.filter { $0.lastPlayedAt != nil }
        case .favorites:
            list = list.filter { $0.game.isFavorite }
        case let .platform(system):
            list = list.filter { $0.game.platformSystem == system }
        case .achievements, .saveVault, .runtimes:
            return []
        }

        switch filterMode {
        case .all: break
        case .macOS:
            list = list.filter { $0.game.platformSystem == .macOS || $0.installations.contains { $0.buildVariant == .macOS } }
        case .windows:
            list = list.filter { $0.game.platformSystem == .windows || $0.installations.contains { $0.buildVariant == .windows } }
        case .emulated:
            list = list.filter { $0.game.platformSystem.isEmulated }
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            list = list.filter {
                $0.game.title.localizedCaseInsensitiveContains(trimmed)
                    || $0.game.platformSystem.displayName.localizedCaseInsensitiveContains(trimmed)
            }
        }

        switch sortMode {
        case .title:
            list.sort { $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending }
        case .recentlyPlayed:
            list.sort { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        case .playtime:
            list.sort { $0.combinedPlaytimeSeconds > $1.combinedPlaytimeSeconds }
        }

        return list
    }

    var selectedGame: LibraryGame? {
        guard let selectedGameID else { return nil }
        return games.first { $0.id == selectedGameID }
    }

    static func formatPlaytime(seconds: Int) -> String {
        guard seconds > 0 else { return "Unplayed" }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

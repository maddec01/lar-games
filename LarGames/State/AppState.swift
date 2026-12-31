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

@MainActor
@Observable
final class AppState {
    private static let displayPolicyKey = "works.lar.games.globalDisplayPolicy"
    private static let gridAspectModeKey = "works.lar.games.gridAspectMode"
    private static let artworkProvidersKey = "works.lar.games.artworkProviders"
    private static let customConsoleArtFolderKey = "works.lar.games.customConsoleArtFolder"

    let paths: LarGamesPaths
    private let secretStore: any SecretStore
    private var repository: LibraryRepository?
    private var scanner: LibraryScannerCoordinator?
    private var artworkManager: ArtworkManager?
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
    var lastScanSummary: LibraryScanSummary?
    var statusMessage: String?
    var errorMessage: String?
    var isCouchModeActive: Bool = false
    var artworkCacheBytes: Int64 = 0
    /// Incremented whenever Keychain credentials change so Settings UI refreshes status badges cleanly.
    var credentialsRevision: Int = 0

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
        self.secretStore = secretStore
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

        self.globalDisplayPolicy = savedPolicy
        self.gridAspectMode = savedAspect
        self.artworkProviderConfigs = savedConfigs
        self.customConsoleArtFolderPath = savedConsoleArt

        do {
            let db = try SQLiteDatabase(path: paths.databaseURL.path)
            let repo = LibraryRepository(database: db)
            self.repository = repo
            self.scanner = LibraryScannerCoordinator(repository: repo)
            let cache = ArtworkDiskCache(rootDirectory: paths.artworkCacheDirectory)
            self.artworkManager = ArtworkManager(repository: repo, cache: cache, secrets: secretStore)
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
        previewCacheBytes: Int64 = 18_400_000,
        customConsoleArtFolderPath: String? = nil
    ) {
        self.paths = .defaultLocal()
        self.secretStore = InMemorySecretStore(initial: previewSecrets)
        self.repository = nil
        self.scanner = nil
        self.artworkManager = nil
        self.games = previewGames
        self.folders = previewFolders
        self.globalDisplayPolicy = displayPolicy
        self.gridAspectMode = gridAspectMode
        self.artworkProviderConfigs = ArtworkProviderConfig.reconciled(artworkProviderConfigs)
        self.artworkCacheBytes = previewCacheBytes
        self.customConsoleArtFolderPath = customConsoleArtFolderPath
    }

    func bootstrap() async {
        await reloadFromDatabase()
        await refreshArtworkCacheUsage()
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
        switch providerID {
        case .local, .steamCDN, .libretroThumbnails, .userCustom:
            return true
        case .retroAchievements:
            return secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsUsername)
                && secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsToken)
        case .steamGridDB:
            return secretStore.hasSecret(forAccount: KeychainAccount.steamGridDBAPIKey)
        case .screenScraper:
            return secretStore.hasSecret(forAccount: KeychainAccount.screenScraperUsername)
                && secretStore.hasSecret(forAccount: KeychainAccount.screenScraperPassword)
        case .igdb:
            return secretStore.hasSecret(forAccount: KeychainAccount.igdbClientID)
                && secretStore.hasSecret(forAccount: KeychainAccount.igdbClientSecret)
        }
    }

    func saveSecret(_ value: String, forAccount account: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Credential value cannot be empty." }
        do {
            try secretStore.setSecret(trimmed, forAccount: account)
            credentialsRevision += 1
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func deleteSecrets(forAccounts accounts: [String]) -> String? {
        do {
            for account in accounts {
                try secretStore.deleteSecret(forAccount: account)
            }
            credentialsRevision += 1
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func refreshArtworkCacheUsage() async {
        guard let artworkManager else { return }
        artworkCacheBytes = await artworkManager.cacheDiskUsageBytes()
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

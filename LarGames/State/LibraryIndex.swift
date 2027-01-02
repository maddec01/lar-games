import Foundation
import LarGamesCore

/// What a library page shows: its section, filter, order and search, over one revision of the library.
struct LibraryQuery: Equatable {
    var section: SidebarSection
    var filter: LibraryFilterMode
    var sort: LibrarySortMode
    var text: String
    var revision: Int
}

/// The library as the signed-in account sees it, sorted and counted once per change.
struct LibraryIndex {
    struct Platform: Identifiable, Equatable {
        let system: PlatformSystem
        let count: Int
        var id: PlatformSystem { system }
    }

    var revision = 0
    /// Every game, including ones hidden from the signed-in account, which only a lookup by id reaches.
    private(set) var byID: [String: LibraryGame] = [:]
    /// Visible games by title.
    private(set) var all: [LibraryGame] = []
    private(set) var steam: [LibraryGame] = []
    private(set) var favorites: [LibraryGame] = []
    /// Played games, the latest first.
    private(set) var recentlyPlayed: [LibraryGame] = []
    /// Installed games, the latest added or changed first.
    private(set) var recentlyAdded: [LibraryGame] = []
    private(set) var platforms: [Platform] = []
    private var visibleIDs: Set<String> = []
    private var byPlatform: [PlatformSystem: [LibraryGame]] = [:]

    init() {}

    init(games: [LibraryGame], activeSteamID64: String, isSteamConnected: Bool, revision: Int) {
        self.revision = revision
        byID = Dictionary(games.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        all = LibraryGame.visibleLibraryGames(
            in: games, activeSteamID64: activeSteamID64, isSteamConnected: isSteamConnected
        )
        .sorted { $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending }
        steam = all.filter { $0.game.source == .steam }
        favorites = all.filter(\.game.isFavorite)
        recentlyPlayed = Self.byLastPlayed(all.filter { $0.lastPlayedAt != nil })
        recentlyAdded = all.filter(\.isInstalled).sorted { $0.game.updatedAt > $1.game.updatedAt }
        visibleIDs = Set(all.map(\.id))
        byPlatform = Dictionary(grouping: all, by: \.game.platformSystem)
        platforms = byPlatform
            .map { Platform(system: $0.key, count: $0.value.count) }
            .sorted { $0.system.displayName.localizedCaseInsensitiveCompare($1.system.displayName) == .orderedAscending }
    }

    func games(on system: PlatformSystem) -> [LibraryGame] { byPlatform[system] ?? [] }

    /// Whether the signed-in account sees the game.
    func isVisible(_ id: String) -> Bool { visibleIDs.contains(id) }

    func games(matching query: LibraryQuery) -> [LibraryGame] {
        var list: [LibraryGame]
        switch query.section {
        case .allGames: list = all
        case .recentlyPlayed: list = recentlyPlayed
        case .favorites: list = favorites
        case .steamLibrary: list = steam
        case let .platform(system): list = games(on: system)
        case .search: list = query.text.isEmpty ? [] : search(query.text)
        case .home, .systems, .achievements, .saveVault, .runtimes: return []
        }

        switch query.filter {
        case .all: break
        case .installed: list = list.filter(\.isInstalled)
        case .notInstalled: list = list.filter { !$0.isInstalled }
        case .macOS: list = list.filter { $0.runs(.macOS, platform: .macOS) }
        case .windows: list = list.filter { $0.runs(.windows, platform: .windows) }
        case .emulated: list = list.filter(\.game.platformSystem.isEmulated)
        }

        // Each list is already in its own order: by title, or for Recently Played by date and for a search by match,
        // which those keep.
        if query.section == .recentlyPlayed || query.section == .search { return list }
        switch query.sort {
        case .title:
            return list
        case .recentlyPlayed:
            return Self.byLastPlayed(list)
        case .playtime:
            return list.sorted { $0.combinedPlaytimeSeconds > $1.combinedPlaytimeSeconds }
        }
    }

    /// Games whose title or platform has the text, titles that start with it first.
    func search(_ text: String) -> [LibraryGame] {
        var leading: [LibraryGame] = []
        var others: [LibraryGame] = []
        for game in all {
            if game.game.title.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil {
                leading.append(game)
            } else if game.game.title.localizedStandardContains(text)
                || game.game.platformSystem.displayName.localizedStandardContains(text) {
                others.append(game)
            }
        }
        return leading + others
    }

    private static func byLastPlayed(_ games: [LibraryGame]) -> [LibraryGame] {
        games.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
    }
}

private extension LibraryGame {
    /// Whether there is a build for the platform. An uninstalled Steam game's platform is only a guess until Steam has
    /// said which builds it has.
    func runs(_ build: BuildVariant, platform: PlatformSystem) -> Bool {
        game.supportedBuilds.contains(build)
            || installations.contains { $0.buildVariant == build }
            || (game.platformSystem == platform && (isInstalled || game.source != .steam))
    }
}

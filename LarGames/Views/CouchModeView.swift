import LarGamesCore
import SwiftUI

/// Where Couch Mode is: its tab, the game in focus on the shelves, and the game and action open over them.
@MainActor
@Observable
final class CouchModel {
    enum Tab: Hashable, Identifiable {
        case home
        case all
        case favorites
        case platform(PlatformSystem)

        var id: Self { self }

        var title: String {
            switch self {
            case .home: "Home"
            case .all: "All Games"
            case .favorites: "Favorites"
            case let .platform(system): system.displayName
            }
        }
    }

    struct Shelf: Identifiable {
        let id: String
        let title: String?
        let games: [LibraryGame]
    }

    /// What an open game's page can do, in the order the buttons stand.
    enum Action: Hashable, CaseIterable {
        case main
        case favorite
        case display
        case achievements
    }

    enum Result { case handled, exit }

    /// The room the covers have, from which a tab that lists many games fills its rows.
    struct Layout: Equatable {
        var width: CGFloat = 0
        var coverHeight: CGFloat = 0
        var mode = GridAspectMode.uniformPoster

        func coverWidth(of game: LibraryGame) -> CGFloat { floor(coverHeight * game.coverAspect(mode: mode)) }

        /// Where a cover's middle stands along its row.
        func center(of column: Int, in games: [LibraryGame]) -> CGFloat {
            games[..<column].reduce(0) { $0 + coverWidth(of: $1) + LarSpacing.spacious } + coverWidth(of: games[column]) / 2
        }
    }

    private(set) var layout = Layout()
    private(set) var tab = Tab.home
    private(set) var row = 0
    /// The focused column of each shelf, which it keeps while the focus is on another.
    private(set) var columnByShelf: [String: Int] = [:]
    private(set) var openGameID: String?
    private(set) var action = Action.main
    private(set) var isShowingAchievements = false
    private(set) var achievementIndex = 0
    private(set) var note: String?
    var isConfirmingUnlock = false

    /// The game in focus and its shelf, found again as the shelves change under it.
    @ObservationIgnored private var anchor: (shelf: String, game: String)?
    @ObservationIgnored private var shelfCache: (revision: Int, tab: Tab, layout: Layout, shelves: [Shelf])?

    func enter(appState: AppState) {
        tab = .home
        row = 0
        columnByShelf = [:]
        anchor = nil
        closeGame()
        // A game already open in the window stays open from the couch.
        if let id = appState.openGameID, let game = appState.game(id: id) { open(game, appState: appState) }
    }

    /// Fits the rows to the window, leaving the focus on the same game.
    func lay(out layout: Layout, library: LibraryIndex) {
        guard layout != self.layout else { return }
        self.layout = layout
        refocus(in: library)
    }

    private func refocus(in library: LibraryIndex) {
        guard let anchor else { return }
        let shelves = shelves(in: library)
        // On Home a game can be on several shelves, so the focus stays on its own while there is one.
        let own = tab == .home ? shelves.firstIndex { $0.id == anchor.shelf } : nil
        if let own { row = own }
        for (row, shelf) in shelves.enumerated() where own == nil || own == row {
            if let column = shelf.games.firstIndex(where: { $0.id == anchor.game }) {
                return focus(row: row, column: column, shelf: shelf)
            }
        }
    }

    /// Leaves a tab or a game that a change took out of the library.
    func reconcile(with library: LibraryIndex) {
        if tabs(in: library).contains(tab) { refocus(in: library) } else { select(.home) }
        if let openGameID, !library.isVisible(openGameID) { closeGame() }
    }

    func tabs(in library: LibraryIndex) -> [Tab] {
        [.home, .all] + (library.favorites.isEmpty ? [] : [.favorites]) + library.platforms.map { .platform($0.system) }
    }

    func shelves(in library: LibraryIndex) -> [Shelf] {
        if let shelfCache, shelfCache.revision == library.revision, shelfCache.tab == tab,
           shelfCache.layout == layout { return shelfCache.shelves }
        let shelves: [Shelf] = switch tab {
        case .home:
            [
                Shelf(id: "recent", title: "Recently Played", games: Array(library.recentlyPlayed.prefix(20))),
                Shelf(id: "favorites", title: "Favorites", games: Array(library.favorites.prefix(20))),
                Shelf(id: "ready", title: "Ready to Play", games: Array(library.recentlyAdded.prefix(20))),
                Shelf(
                    id: "install", title: "Ready to Install", games: Array(library.all.filter { !$0.isInstalled }.prefix(20))
                ),
            ]
            .filter { !$0.games.isEmpty }
        case .all: rows(of: library.all)
        case .favorites: rows(of: library.favorites)
        case let .platform(system): rows(of: library.games(on: system))
        }
        shelfCache = (library.revision, tab, layout, shelves)
        return shelves
    }

    private func rows(of games: [LibraryGame]) -> [Shelf] {
        guard layout.width > 0 else { return [] }
        var rows: [[LibraryGame]] = []
        var room: CGFloat = 0
        for game in games {
            let width = layout.coverWidth(of: game)
            if rows.isEmpty || width > room {
                rows.append([])
                room = layout.width
            }
            rows[rows.count - 1].append(game)
            room -= width + LarSpacing.spacious
        }
        return rows.enumerated().map { Shelf(id: "row-\($0.offset)", title: nil, games: $0.element) }
    }

    func focusedGame(in library: LibraryIndex) -> LibraryGame? {
        let shelves = shelves(in: library)
        guard !shelves.isEmpty else { return nil }
        let shelf = shelves[min(row, shelves.count - 1)]
        return shelf.games[min(columnByShelf[shelf.id] ?? 0, shelf.games.count - 1)]
    }

    func select(_ tab: Tab) {
        guard tab != self.tab else { return }
        self.tab = tab
        row = 0
        columnByShelf = [:]
        anchor = nil
    }

    func focus(row: Int, column: Int, shelf: Shelf) {
        self.row = row
        columnByShelf[shelf.id] = column
        anchor = (shelf.id, shelf.games[column].id)
    }

    func open(_ game: LibraryGame, appState: AppState) {
        note = nil
        action = .main
        isShowingAchievements = false
        withAnimation(LarMotion.reveal) { openGameID = game.id }
        Task { await appState.loadGameDetailsData(for: game) }
    }

    func closeGame() {
        note = nil
        isShowingAchievements = false
        isConfirmingUnlock = false
        withAnimation(LarMotion.reveal) { openGameID = nil }
    }

    /// The actions an open game has: achievements only where it has some to list.
    func actions(for game: LibraryGame, appState: AppState) -> [Action] {
        let hasAchievements = !(appState.gameAchievementsByGameID[game.id] ?? []).isEmpty
        return Action.allCases.filter { $0 != .achievements || hasAchievements }
    }

    // MARK: - Commands

    func handle(_ command: GamepadCommand, appState: AppState) -> Result {
        if let id = openGameID, let game = appState.game(id: id) {
            if isShowingAchievements {
                handleAchievements(command, count: appState.gameAchievementsByGameID[id]?.count ?? 0)
            } else {
                handleGame(command, game: game, appState: appState)
            }
            return .handled
        }
        openGameID = nil
        let result = handleShelves(command, appState: appState)
        let shelves = shelves(in: appState.library)
        if !shelves.isEmpty, let game = focusedGame(in: appState.library) {
            anchor = (shelves[min(row, shelves.count - 1)].id, game.id)
        }
        return result
    }

    private func handleShelves(_ command: GamepadCommand, appState: AppState) -> Result {
        let library = appState.library
        let shelves = shelves(in: library)
        switch command {
        case .moveUp, .moveDown:
            guard !shelves.isEmpty else { break }
            let current = min(row, shelves.count - 1)
            let next = min(max(current + (command == .moveUp ? -1 : 1), 0), shelves.count - 1)
            // In a grid the focus moves to the nearest cover; each shelf of Home keeps its own.
            if tab != .home, next != current {
                let center = layout.center(
                    of: min(columnByShelf[shelves[current].id] ?? 0, shelves[current].games.count - 1),
                    in: shelves[current].games
                )
                let games = shelves[next].games
                columnByShelf[shelves[next].id] = games.indices.min {
                    abs(layout.center(of: $0, in: games) - center) < abs(layout.center(of: $1, in: games) - center)
                }
            }
            row = next
        case .moveLeft, .moveRight:
            guard !shelves.isEmpty else { break }
            let shelf = shelves[min(row, shelves.count - 1)]
            let column = (columnByShelf[shelf.id] ?? 0) + (command == .moveLeft ? -1 : 1)
            columnByShelf[shelf.id] = min(max(column, 0), shelf.games.count - 1)
        case .previousSection, .nextSection:
            let tabs = tabs(in: library)
            let index = tabs.firstIndex(of: tab) ?? 0
            select(tabs[(index + (command == .nextSection ? 1 : -1) + tabs.count) % tabs.count])
        case .confirm:
            if let game = focusedGame(in: library) { open(game, appState: appState) }
        case .play:
            if let game = focusedGame(in: library) {
                open(game, appState: appState)
                performMainAction(for: game, appState: appState)
            }
        case .favorite:
            if let game = focusedGame(in: library) { Task { await appState.toggleFavorite(gameID: game.id) } }
        case .back, .toggleCouchMode:
            return .exit
        }
        return .handled
    }

    private func handleGame(_ command: GamepadCommand, game: LibraryGame, appState: AppState) {
        if isConfirmingUnlock {
            if command == .confirm { unlockSaves(of: game, appState: appState) }
            if command == .back { isConfirmingUnlock = false }
            return
        }
        switch command {
        case .moveLeft, .moveRight:
            let actions = actions(for: game, appState: appState)
            let index = (actions.firstIndex(of: action) ?? 0) + (command == .moveLeft ? -1 : 1)
            action = actions[min(max(index, 0), actions.count - 1)]
        case .confirm: perform(action, for: game, appState: appState)
        case .play: performMainAction(for: game, appState: appState)
        case .favorite: perform(.favorite, for: game, appState: appState)
        case .back: closeGame()
        case .moveUp, .moveDown, .previousSection, .nextSection, .toggleCouchMode: break
        }
    }

    private func handleAchievements(_ command: GamepadCommand, count: Int) {
        switch command {
        case .moveUp: achievementIndex = max(achievementIndex - 1, 0)
        case .moveDown: achievementIndex = min(achievementIndex + 1, max(count - 1, 0))
        case .previousSection: achievementIndex = max(achievementIndex - 8, 0)
        case .nextSection: achievementIndex = min(achievementIndex + 8, max(count - 1, 0))
        case .back, .confirm: withAnimation(LarMotion.reveal) { isShowingAchievements = false }
        default: break
        }
    }

    func perform(_ action: Action, for game: LibraryGame, appState: AppState) {
        self.action = action
        switch action {
        case .main: performMainAction(for: game, appState: appState)
        case .favorite: Task { await appState.toggleFavorite(gameID: game.id) }
        case .display:
            // Steps through the default and each mode, as a controller has no menu to open.
            let modes: [DisplayPolicy?] = [nil] + DisplayPolicy.allCases
            let index = modes.firstIndex(of: game.override?.displayPolicy) ?? 0
            Task {
                let problem = await appState.setDisplayPolicy(modes[(index + 1) % modes.count], for: game)
                if openGameID == game.id { note = problem }
            }
        case .achievements:
            achievementIndex = 0
            withAnimation(LarMotion.reveal) { isShowingAchievements = true }
        }
    }

    private func performMainAction(for game: LibraryGame, appState: AppState) {
        appState.launchNotesByGameID[game.id] = nil
        appState.dismissInstallStatusBanner(for: game.id)
        appState.dismissError()
        Task {
            let outcome = await appState.performMainAction(for: game)
            // By now another game may be open.
            guard openGameID == game.id else { return }
            switch outcome {
            case .done: note = nil
            case let .note(text): note = text
            case .confirmUnlock: isConfirmingUnlock = true
            }
        }
    }

    func unlockSaves(of game: LibraryGame, appState: AppState) {
        isConfirmingUnlock = false
        Task {
            await appState.cancelLaunch(game.id, confirmAbort: true)
            if openGameID == game.id { note = "Saves unlocked." }
        }
    }
}

/// The library from across the room: shelves to move through with a controller or the keyboard, under the art and
/// facts of the game in focus, each opening a page that plays it.
struct CouchModeView: View {
    @Bindable var appState: AppState
    let gamepad: GamepadNavigator
    @Bindable var model: CouchModel
    let onExit: () -> Void

    /// How far everything stands from the screen's edges, which a TV may cut off.
    static let inset: CGFloat = 56

    private var cacheRoot: URL { appState.paths.artworkCacheDirectory }

    var body: some View {
        let openGame = model.openGameID.flatMap(appState.game(id:))
        let game = openGame ?? model.focusedGame(in: appState.library)
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                CouchHeader(appState: appState, gamepad: gamepad, model: model, showsTabs: openGame == nil, onExit: onExit)
                if let openGame {
                    CouchGamePage(appState: appState, model: model, game: openGame)
                        .id(openGame.id)
                        .transition(.opacity)
                } else if let game {
                    CouchShelves(appState: appState, model: model, focusedGame: game).transition(.opacity)
                } else {
                    ContentUnavailableView(
                        "No Games Yet", systemImage: "gamecontroller",
                        description: Text("Leave Couch Mode to add your Steam library or a folder of games.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                CouchHints(
                    isEmpty: game == nil, playTitle: game.flatMap { appState.playState(for: $0).hint }, model: model,
                    symbols: gamepad.symbols
                )
                .opacity(appState.visibleLaunchPreparation == nil ? 1 : 0)
            }

            if let preparation = appState.visibleLaunchPreparation {
                Color.black.opacity(0.6)
                    .ignoresSafeArea()
                    .overlay {
                        GameLaunchPreparationView(appState: appState, preparation: preparation, isInCouchMode: true)
                            .background(
                                .regularMaterial,
                                in: .rect(cornerRadius: LarMetrics.cardCornerRadius, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: LarMetrics.cardCornerRadius, style: .continuous)
                                    .strokeBorder(LarColor.separator, lineWidth: 0.5)
                            }
                            .shadow(color: .black.opacity(0.5), radius: 32, y: 12)
                    }
                    .overlay(alignment: .bottom) {
                        CouchHints(
                            isEmpty: false, playTitle: nil, preparation: preparation, model: model,
                            symbols: gamepad.symbols
                        )
                    }
                    .transition(.opacity)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdrop(for: game) }
        .environment(\.colorScheme, .dark)
        .animation(LarMotion.reveal, value: appState.visibleLaunchPreparation?.id)
        .onChange(of: appState.library.revision) { model.reconcile(with: appState.library) }
    }

    private func backdrop(for game: LibraryGame?) -> some View {
        Color(white: 0.05)
            .overlay(alignment: .topTrailing) {
                if let game {
                    ZStack {
                        GameAmbience(game: game, cacheRoot: cacheRoot)
                            .opacity(game.artwork[.hero] == nil ? 0.7 : 0.35)
                        if game.artwork[.hero] != nil {
                            // Key art is about three times as wide as it's tall, so over the whole screen it would
                            // show only its middle.
                            GeometryReader { proxy in
                                GameBackdrop(game: game, cacheRoot: cacheRoot)
                                    .opacity(0.9)
                                    .mask {
                                        LinearGradient(
                                            stops: [
                                                .init(color: .black, location: 0.5), .init(color: .clear, location: 1),
                                            ],
                                            startPoint: .top, endPoint: .bottom
                                        )
                                    }
                                    .frame(height: proxy.size.height * 0.68)
                            }
                        }
                        LinearGradient(
                            colors: [.black.opacity(0.75), .black.opacity(0.1)], startPoint: .leading, endPoint: .trailing
                        )
                        // The header's clock and tabs read over the brightest art.
                        VStack {
                            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 150)
                            Spacer(minLength: 0)
                        }
                        // A list over the art needs it quieter than a title does.
                        Color.black.opacity(model.isShowingAchievements ? 0.6 : 0)
                    }
                    .id(game.id)
                    .transition(.opacity)
                }
            }
            .animation(LarMotion.panel, value: game?.id)
            .ignoresSafeArea()
    }
}

// MARK: - Header and hints

private struct CouchHeader: View {
    @Bindable var appState: AppState
    let gamepad: GamepadNavigator
    let model: CouchModel
    let showsTabs: Bool
    let onExit: () -> Void

    var body: some View {
        HStack(spacing: LarSpacing.spacious) {
            LarLockupView(fontSize: 22)
            if showsTabs {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: LarSpacing.related) {
                            ForEach(model.tabs(in: appState.library)) { tab in
                                let isSelected = tab == model.tab
                                Button(tab.title) { model.select(tab) }
                                    .buttonStyle(.plain)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(isSelected ? .black : .white.opacity(0.75))
                                    .padding(.horizontal, LarSpacing.control)
                                    .padding(.vertical, LarSpacing.related)
                                    .background(isSelected ? .white : .clear, in: .capsule)
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                    .id(tab)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    .mask {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: LarSpacing.page)
                        }
                    }
                    .onChange(of: model.tab) { _, tab in
                        withAnimation(LarMotion.quick) { proxy.scrollTo(tab, anchor: .center) }
                    }
                }
            } else {
                Spacer()
            }
            HStack(spacing: LarSpacing.control) {
                if let controller = gamepad.connectedControllerNames.first {
                    Label(controller, systemImage: "gamecontroller.fill").labelStyle(.iconOnly).help(controller)
                }
                // Redrawn by the system once a minute, and only while Couch Mode shows.
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute()).monospacedDigit()
                }
                Button("Exit Couch Mode", systemImage: "xmark", action: onExit)
                    .buttonStyle(LarGlassCircleStyle(diameter: 40))
                    .help("Exit Couch Mode (⇧⌘F)")
            }
            .font(.title3.weight(.semibold))
        }
        .padding(.horizontal, CouchModeView.inset)
        .padding(.top, LarSpacing.page)
        .padding(.bottom, LarSpacing.control)
    }
}

/// What the buttons do here, by the connected controller's own symbols or else by key.
private struct CouchHints: View {
    let isEmpty: Bool
    /// What the play button does to the game in focus; nil while it does nothing.
    let playTitle: String?
    var preparation: GameLaunchPreparation?
    let model: CouchModel
    let symbols: GamepadSymbols?

    private var hints: [(symbol: String?, key: String, title: String)] {
        if let preparation {
            return (preparation.confirmTitle.map { [(symbols?.confirm, "return", $0)] } ?? [])
                + (preparation.cancelTitle.map { [(symbols?.back, "esc", $0)] } ?? [])
        }
        if isEmpty { return [(symbols?.back, "esc", "Exit")] }
        if model.isShowingAchievements {
            return [(symbols?.back, "esc", "Back")]
        }
        if model.isConfirmingUnlock {
            return [(symbols?.confirm, "return", "Unlock Saves"), (symbols?.back, "esc", "Keep Locked")]
        }
        if model.openGameID != nil {
            return [(symbols?.confirm, "return", "Select")] + play + [
                (symbols?.favorite, "F", "Favorite"), (symbols?.back, "esc", "Back"),
            ]
        }
        return [(symbols?.confirm, "return", "Open")] + play + [
            (symbols?.favorite, "F", "Favorite"), (symbols?.nextSection, "tab", "Next Tab"),
            (symbols?.back, "esc", "Exit"),
        ]
    }

    private var play: [(symbol: String?, key: String, title: String)] {
        playTitle.map { [(symbols?.play, "space", $0)] } ?? []
    }

    var body: some View {
        HStack(spacing: LarSpacing.spacious) {
            Spacer(minLength: 0)
            ForEach(hints, id: \.title) { hint in
                HStack(spacing: LarSpacing.related) {
                    if let symbol = hint.symbol {
                        Image(systemName: symbol).font(.title2)
                    } else {
                        Text(hint.key)
                            .font(.callout.weight(.semibold))
                            .padding(.horizontal, LarSpacing.related)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.16), in: .rect(cornerRadius: 6))
                    }
                    Text(hint.title)
                }
            }
        }
        .font(.title3)
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, CouchModeView.inset)
        .padding(.vertical, LarSpacing.spacious)
        .accessibilityHidden(true)
    }
}

// MARK: - Shelves

private struct CouchShelves: View {
    @Bindable var appState: AppState
    let model: CouchModel
    let focusedGame: LibraryGame

    @State private var size = CGSize.zero

    private var coverHeight: CGFloat { min(max(size.height * 0.30, 150), 300) }

    private var layout: CouchModel.Layout {
        .init(width: size.width - CouchModeView.inset * 2, coverHeight: coverHeight, mode: appState.gridAspectMode)
    }

    var body: some View {
        let shelves = model.shelves(in: appState.library)
        let row = min(model.row, max(shelves.count - 1, 0))
        VStack(alignment: .leading, spacing: LarSpacing.spacious) {
            CouchFocusSummary(appState: appState, game: focusedGame)
                .padding(.horizontal, CouchModeView.inset)
                .frame(maxHeight: .infinity, alignment: .bottomLeading)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: LarSpacing.spacious) {
                        ForEach(Array(shelves.enumerated()), id: \.element.id) { index, shelf in
                            CouchShelfRow(
                                appState: appState, model: model, shelf: shelf, row: index, isFocused: index == row,
                                coverHeight: coverHeight
                            )
                            .id(shelf.id)
                        }
                    }
                    // The last shelf can still stand at the top of its space.
                    .padding(.bottom, coverHeight * 0.5)
                }
                .scrollIndicators(.never)
                .frame(height: coverHeight * 1.5 + 60)
                .mask {
                    LinearGradient(
                        stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .onChange(of: shelves.isEmpty ? "" : shelves[row].id) { _, id in
                    withAnimation(LarMotion.reveal) { proxy.scrollTo(id, anchor: .top) }
                }
                .onAppear { if !shelves.isEmpty { proxy.scrollTo(shelves[row].id, anchor: .top) } }
            }
            .id(model.tab)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: layout) { _, layout in model.lay(out: layout, library: appState.library) }
    }
}

private struct CouchShelfRow: View {
    @Bindable var appState: AppState
    let model: CouchModel
    let shelf: CouchModel.Shelf
    let row: Int
    let isFocused: Bool
    let coverHeight: CGFloat

    var body: some View {
        let column = min(model.columnByShelf[shelf.id] ?? 0, shelf.games.count - 1)
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            if let title = shelf.title {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(isFocused ? .white : .white.opacity(0.6))
                    .padding(.horizontal, CouchModeView.inset)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: LarSpacing.spacious) {
                        ForEach(Array(shelf.games.enumerated()), id: \.element.id) { index, game in
                            cover(game, index: index, isFocused: isFocused && index == column).id(game.id)
                        }
                    }
                    .padding(.horizontal, CouchModeView.inset)
                    .padding(.vertical, LarSpacing.control)
                }
                .scrollIndicators(.never)
                .onChange(of: column) { _, column in
                    withAnimation(LarMotion.reveal) { proxy.scrollTo(shelf.games[column].id, anchor: .center) }
                }
                .onAppear { if column > 0 { proxy.scrollTo(shelf.games[column].id, anchor: .center) } }
            }
            .frame(height: coverHeight + LarSpacing.control * 2)
        }
    }

    private func cover(_ game: LibraryGame, index: Int, isFocused: Bool) -> some View {
        let width = floor(coverHeight * game.coverAspect(mode: appState.gridAspectMode))
        return Button {
            model.focus(row: row, column: index, shelf: shelf)
            model.open(game, appState: appState)
        } label: {
            GameCoverView(
                game: game, width: width,
                height: coverHeight, cacheRoot: appState.paths.artworkCacheDirectory,
                progress: appState.achievementProgress(for: game), allowsRemoteSteamCover: game.game.source == .steam
            )
            .overlay {
                if isFocused {
                    RoundedRectangle(
                        cornerRadius: LarMetrics.artworkCornerRadius(side: min(width, coverHeight)) + 2, style: .continuous
                    )
                    .stroke(.white, lineWidth: 4)
                    .padding(-2)
                }
            }
            .scaleEffect(isFocused ? 1.05 : 1)
            .opacity(self.isFocused ? 1 : 0.6)
            .animation(LarMotion.quick, value: isFocused)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(game.game.title)
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }
}

/// The game in focus above the shelves: its logo, where it's from and how far along it is.
private struct CouchFocusSummary: View {
    let appState: AppState
    let game: LibraryGame
    var logoHeight: CGFloat = 130
    var showsFacts = true

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            GameTitleArt(
                game: game, cacheRoot: appState.paths.artworkCacheDirectory,
                maxLogoSize: CGSize(width: 460, height: logoHeight),
                font: .system(size: logoHeight > 100 ? 48 : 36, weight: .bold)
            )
            GameFactsLine(appState: appState, game: game, glyphSize: 20)
                .font(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
            if showsFacts { CouchFacts(appState: appState, game: game) }
        }
        .id(game.id)
    }
}

/// Playtime, last session, achievements and saves on one line.
private struct CouchFacts: View {
    let appState: AppState
    let game: LibraryGame

    var body: some View {
        HStack(spacing: LarSpacing.spacious) {
            if appState.activeSession(for: game.id)?.status == .running {
                Label("Playing Now", systemImage: "play.circle.fill").foregroundStyle(LarColor.success)
            }
            Label(AppState.formatPlaytime(seconds: game.combinedPlaytimeSeconds), systemImage: "clock")
            if let last = game.lastPlayedAt { Label(last.larDayTitle, systemImage: "calendar") }
            if let summary = appState.achievementSummariesByGameID[game.id], summary.totalCount > 0 {
                Label("\(summary.unlockedCount) of \(summary.totalCount)", systemImage: "trophy")
            }
            if let saves = appState.saveSnapshotCountsByGameID[game.id], saves.count > 0 {
                Label(saves.count == 1 ? "1 save" : "\(saves.count) saves", systemImage: "externaldrive")
            }
            if game.game.isFavorite {
                Label("Favorite", systemImage: "star.fill").labelStyle(.iconOnly).foregroundStyle(LarColor.gold)
            }
        }
        .font(.title3)
        .foregroundStyle(.white.opacity(0.75))
        .lineLimit(1)
    }
}

// MARK: - Game page

private struct CouchGamePage: View {
    @Bindable var appState: AppState
    let model: CouchModel
    let game: LibraryGame

    var body: some View {
        Group {
            if model.isShowingAchievements {
                CouchAchievements(appState: appState, model: model, game: game)
            } else {
                // The art gives way first on a short screen, then the panels, never the actions.
                ViewThatFits(in: .vertical) {
                    summary(coverHeight: 260, logoHeight: 130, spacing: LarSpacing.page)
                    summary(coverHeight: 160, logoHeight: 90, spacing: LarSpacing.spacious)
                    summary(coverHeight: nil, logoHeight: 60, spacing: LarSpacing.control)
                    summary(coverHeight: nil, logoHeight: 60, spacing: LarSpacing.control, showsPanels: false)
                }
            }
        }
        .padding(.horizontal, CouchModeView.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    private func summary(
        coverHeight: CGFloat?, logoHeight: CGFloat, spacing: CGFloat, showsPanels: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            HStack(alignment: .bottom, spacing: LarSpacing.page) {
                if game.artwork[.hero] == nil, let coverHeight {
                    GameCoverView(
                        game: game, width: floor(coverHeight * game.coverAspect(mode: .nativeBoxShape)),
                        height: coverHeight, cacheRoot: appState.paths.artworkCacheDirectory
                    )
                }
                // The panels say the same at more length.
                CouchFocusSummary(appState: appState, game: game, logoHeight: logoHeight, showsFacts: !showsPanels)
            }
            actions
            notice
            if showsPanels { panels }
        }
    }

    private var actions: some View {
        HStack(spacing: LarSpacing.control) {
            ForEach(model.actions(for: game, appState: appState), id: \.self) { action in
                let label = label(for: action)
                Button {
                    model.perform(action, for: game, appState: appState)
                } label: {
                    Label(label.title, systemImage: label.symbol)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(CouchActionStyle(isFocused: model.action == action))
            }
        }
    }

    private func label(for action: CouchModel.Action) -> (title: String, symbol: String) {
        switch action {
        case .main:
            let state = appState.playState(for: game)
            return (state.title, state.systemImage)
        case .favorite:
            return game.game.isFavorite ? ("Favorited", "star.fill") : ("Favorite", "star")
        case .display:
            return (
                game.override?.displayPolicy?.title ?? "Default (\(appState.defaultDisplayPolicy(for: game).title))",
                "macwindow"
            )
        case .achievements:
            return ("Achievements", "trophy")
        }
    }

    @ViewBuilder
    private var notice: some View {
        if model.isConfirmingUnlock {
            LarNotice(
                .warning, "Unlock saves?",
                message: "Only if the game failed to start. Unlocking while it’s running could cause save conflicts."
            ) {
                Button("Unlock Saves") { model.unlockSaves(of: game, appState: appState) }
                Button("Keep Locked") { model.isConfirmingUnlock = false }
            }
            .frame(maxWidth: 720)
        } else if let progress = appState.installingGameID == game.id ? appState.installProgressByGameID[game.id] : nil {
            LarNotice(.progress, progress).frame(maxWidth: 720)
        } else if let session = appState.activeSession(for: game.id) {
            // Before any note, which is from before the session.
            switch (session.status, session.uiDismissedLaunchBanner) {
            case (.launching, true):
                LarNotice(.warning, "Waiting for the game to start", message: "Saves stay protected until it closes.")
                    .frame(maxWidth: 720)
            case (.launching, false):
                LarNotice(.progress, "Launching with \(session.runnerID.displayName)…").frame(maxWidth: 720)
            default:
                LarNotice(.success, "Saves are protected until you quit the game").frame(maxWidth: 720)
            }
        } else if let note = model.note ?? appState.launchNotesByGameID[game.id] {
            LarNotice(.info, note).frame(maxWidth: 720)
        } else if let outcome = appState.installStatusBannerByGameID[game.id] {
            LarNotice(.info, outcome).frame(maxWidth: 720)
        } else if let error = appState.errorMessage {
            LarNotice(.critical, error).frame(maxWidth: 720)
        }
    }

    // MARK: Panels

    private var panels: some View {
        HStack(alignment: .top, spacing: LarSpacing.control) {
            if let summary = appState.achievementSummariesByGameID[game.id], summary.totalCount > 0 {
                CouchPanel(title: "Achievements", symbol: "trophy.fill") { achievementPanel(summary) }
            }
            CouchPanel(title: "Activity", symbol: "clock.fill") { activityPanel }
            CouchPanel(title: "Runs With", symbol: "gamecontroller.fill") { runtimePanel }
            CouchPanel(title: "Saves", symbol: "externaldrive.fill") { savesPanel }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func achievementPanel(_ summary: AchievementSummary) -> some View {
        CouchFigure("\(summary.unlockedCount) of \(summary.totalCount)")
        LarProgressBar(value: summary.completionFraction, height: 8)
        if let latest = (appState.gameAchievementsByGameID[game.id] ?? [])
            .filter(\.isUnlocked).max(by: { ($0.latestUnlockDate ?? .distantPast) < ($1.latestUnlockDate ?? .distantPast) }) {
            HStack(spacing: LarSpacing.related) {
                AchievementBadge(appState: appState, achievement: latest, size: 28)
                Text(latest.title).lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var activityPanel: some View {
        let sessions = appState.gameSessionsByGameID[game.id] ?? []
        CouchFigure(AppState.formatPlaytime(seconds: game.combinedPlaytimeSeconds))
        if let latest = sessions.first(where: { $0.durationSeconds > 0 }) {
            Text("Last session \(AppState.formatSessionDuration(seconds: latest.durationSeconds)), \(latest.startedAt.larRelativeDay)")
        } else if let last = game.lastPlayedAt {
            Text("Last played \(last.larRelativeDay)")
        } else {
            Text("Not played yet")
        }
        if !sessions.isEmpty { Text(sessions.count == 1 ? "1 session" : "\(sessions.count) sessions") }
    }

    @ViewBuilder
    private var runtimePanel: some View {
        let runtime = appState.runtimeDetails(for: game)
        CouchFigure(runtime.runtimeName)
        if let install = appState.runtimeInstall(for: runtime) {
            Label(install.title, systemImage: "arrow.down.circle.fill").foregroundStyle(LarColor.accent)
        } else if let problem = appState.runtimeProblem(runtime) {
            Label(problem.title, systemImage: "exclamationmark.triangle.fill").foregroundStyle(LarColor.warning)
        } else {
            Label(runtime.version.map { "Ready · \($0)" } ?? "Ready", systemImage: "checkmark.circle.fill")
                .foregroundStyle(LarColor.success)
        }
        if let core = runtime.coreDisplayName { Text(core) }
    }

    @ViewBuilder
    private var savesPanel: some View {
        let saves = appState.saveSnapshotCountsByGameID[game.id]
        CouchFigure(saves.map { $0.count == 1 ? "1 snapshot" : "\($0.count) snapshots" } ?? "No snapshots")
        if let latest = saves?.latestAt {
            Text("Latest \(latest.larRelativeDay), \(latest.formatted(date: .omitted, time: .shortened))")
        } else {
            Text(
                appState.hasSaveLocationsByGameID[game.id] == false
                    ? "Save folder unknown" : "Kept when you finish playing"
            )
        }
    }
}

private struct CouchFigure: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.title2.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
    }
}

private struct CouchPanel<Content: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.related) {
            Label(title, systemImage: symbol).font(.headline)
            content
            Spacer(minLength: 0)
        }
        .font(.body)
        .foregroundStyle(.white.opacity(0.75))
        .lineLimit(2)
        .padding(LarSpacing.control)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.black.opacity(0.35), in: .rect(cornerRadius: LarMetrics.cardCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Every achievement of the open game, moved through with up and down.
private struct CouchAchievements: View {
    let appState: AppState
    let model: CouchModel
    let game: LibraryGame

    var body: some View {
        let records = appState.gameAchievementsByGameID[game.id] ?? []
        VStack(alignment: .leading, spacing: LarSpacing.control) {
            HStack(alignment: .firstTextBaseline, spacing: LarSpacing.control) {
                Text("Achievements").font(.largeTitle.weight(.bold))
                if let summary = appState.achievementSummariesByGameID[game.id] {
                    Text("\(summary.unlockedCount) of \(summary.totalCount)")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: LarSpacing.compact) {
                        ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                            AchievementRow(appState: appState, achievement: record, isLarge: true)
                                .padding(LarSpacing.standard)
                                .background(
                                    .white.opacity(index == model.achievementIndex ? 0.18 : 0.04),
                                    in: .rect(cornerRadius: LarMetrics.controlCornerRadius, style: .continuous)
                                )
                                .id(index)
                        }
                    }
                    // The last one can still stand clear of the fade.
                    .padding(.bottom, LarSpacing.page * 2)
                }
                .scrollIndicators(.never)
                .mask {
                    LinearGradient(
                        stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .onChange(of: model.achievementIndex) { _, index in
                    withAnimation(LarMotion.quick) { proxy.scrollTo(index, anchor: .center) }
                }
            }
        }
    }
}

/// A button to be read from across the room: white while it has the focus, glass otherwise.
private struct CouchActionStyle: ButtonStyle {
    let isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(isFocused ? .black : .white)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, LarSpacing.spacious)
            .frame(height: 52)
            .background(isFocused ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.14)), in: .capsule)
            .contentShape(.capsule)
            .scaleEffect(isFocused ? 1.04 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(LarMotion.quick, value: isFocused)
    }
}

import LarGamesCore
import SwiftUI

/// The rows the grid shows, for the arrow keys and a controller to move through. Not observed: a new layout is
/// nothing the window has to redraw for.
@MainActor
final class GridNavigator {
    var rows: [ShelfRow] = []
}

/// A page of games: every game, favorites, one platform, Steam or a search's results, all the same way.
struct LibraryGridView: View {
    @Bindable var appState: AppState
    let navigator: GridNavigator

    @State private var rows: [ShelfRow] = []
    @State private var width: CGFloat = 0
    @State private var probedAspects: [String: Double] = [:]
    @State private var syncNote: String?

    /// Everything the rows depend on; they're packed again only when it changes.
    private struct LayoutKey: Equatable {
        var query: LibraryQuery
        var width: Int
        var mode: GridAspectMode
        var probed: Int
    }

    private var layoutKey: LayoutKey {
        LayoutKey(
            query: appState.libraryQuery, width: Int(width), mode: appState.gridAspectMode, probed: probedAspects.count
        )
    }

    private static let top = "top"

    private var section: SidebarSection { appState.selectedSection }

    var body: some View {
        let isEmpty = appState.filteredGames.isEmpty
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: LarSpacing.spacious) {
                    header
                    if isEmpty {
                        emptyState.containerRelativeFrame(.vertical) { height, _ in height * 0.6 }
                    } else {
                        LazyVStack(alignment: .leading, spacing: LarSpacing.spacious) {
                            ForEach(rows) { row in
                                GridRow(appState: appState, row: row, showsPlatform: showsPlatform).id(row.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, LarSpacing.page)
                .padding(.top, LarSpacing.control)
                .padding(.bottom, LarSpacing.page)
                .id(Self.top)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: layoutKey, initial: true) { old, new in
                pack()
                // A new page starts at its top; the same one laid out again keeps the game in view.
                if old.query.section != new.query.section {
                    proxy.scrollTo(Self.top, anchor: .top)
                } else if old.width != new.width { scrollToSelection(proxy, animated: false)
                }
            }
            .onChange(of: appState.selectedGameID) { scrollToSelection(proxy, animated: true) }
        }
        .toolbar {
            toolbar
            CouchModeToolbarItem(appState: appState)
        }
        .task(id: appState.libraryQuery) { await probeMissingAspects() }
        .task(id: section) {
            syncNote = nil
            if section == .steamLibrary { appState.probeSteamPlatformSupportIfNeeded(maxCount: 25) }
        }
        .onChange(of: appState.filterMode) { _, filter in
            if section == .steamLibrary, filter == .macOS || filter == .windows {
                appState.probeSteamPlatformSupportIfNeeded(maxCount: 40)
            }
        }
    }

    private var showsPlatform: Bool {
        if case .platform = section { return false }
        return section != .steamLibrary
    }

    private func pack() {
        guard width > 0 else { return }
        rows = AdaptiveShelfPacker.pack(
            games: appState.filteredGames,
            availableWidth: width - LarSpacing.page * 2,
            mode: appState.gridAspectMode,
            probedAspects: probedAspects
        )
        navigator.rows = rows
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let id = appState.selectedGameID,
              let row = rows.first(where: { $0.entries.contains { $0.id == id } })
        else { return }
        withAnimation(animated ? LarMotion.quick : nil) { proxy.scrollTo(row.id, anchor: .center) }
    }

    /// Measures covers saved before their size was, off the main thread.
    private func probeMissingAspects() async {
        var found: [String: Double] = [:]
        for game in appState.filteredGames where probedAspects[game.id] == nil {
            guard let record = game.artwork[.cover] ?? game.artwork[.icon], record.width == nil || record.height == nil,
                  let path = LocalImageCache.resolveLocalPath(
                      for: record, cacheRoot: appState.paths.artworkCacheDirectory
                  ),
                  let ratio = await LocalImageCache.shared.probeAspectRatioAsync(atPath: path)
            else { continue }
            guard !Task.isCancelled else { return }
            found[game.id] = ratio
        }
        if !found.isEmpty { probedAspects.merge(found) { _, new in new } }
    }

    // MARK: - Header

    @ViewBuilder
    private var header: some View {
        switch section {
        case let .platform(system): platformHeader(system)
        case .steamLibrary: steamHeader
        default: EmptyView()
        }
        if let syncNote {
            LarNotice(.info, syncNote) { Button("Dismiss") { self.syncNote = nil } }
        }
        if appState.filterMode != .all {
            HStack(spacing: LarSpacing.related) {
                LarTag(appState.filterMode.rawValue, systemImage: "line.3.horizontal.decrease", tint: LarColor.accent)
                Button("Clear Filter") { appState.filterMode = .all }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }

    private func platformHeader(_ system: PlatformSystem) -> some View {
        let games = appState.library.games(on: system)
        let playtime = games.reduce(0) { $0 + $1.combinedPlaytimeSeconds }
        let installed = games.count(where: \.isInstalled)
        return HStack(spacing: LarSpacing.control) {
            LarPlatformTile(system: system, size: 56)
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                Text(system.displayName).font(.title2.weight(.bold))
                Text(
                    [
                        "\(installed) installed",
                        playtime > 0 ? "\(AppState.formatPlaytime(seconds: playtime)) played" : nil,
                    ]
                    .compactMap(\.self).joined(separator: " · ")
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: LarSpacing.standard)
            if let game = games.first(where: \.isInstalled) ?? games.first {
                RuntimeStatusButton(appState: appState, game: game) { syncNote = $0 }
            }
        }
    }

    @ViewBuilder
    private var steamHeader: some View {
        if appState.steamSessionExpired {
            LarNotice(
                .warning, "Your Steam session expired",
                message: "Scan a new QR code with the Steam Mobile App to refresh your library and achievements."
            ) {
                Button("Sign In…") { appState.showingSteamSignInSheet = true }
            }
        } else if !appState.isSteamConnected {
            LarNotice(
                .info, "See every game you own",
                message: "Sign in with the Steam Mobile App to browse and install your Mac and Windows games."
            ) {
                Button("Sign In with Steam…") { appState.showingSteamSignInSheet = true }
            }
        }
        if appState.filterMode == .macOS || appState.filterMode == .windows { steamPlatformNote }
    }

    @ViewBuilder
    private var steamPlatformNote: some View {
        let unknown = appState.library.steam.filter { !$0.isInstalled && $0.game.supportedBuilds.isEmpty }
        let unavailable = unknown.count { game in
            game.game.steamAppID.map(appState.steamPlatformUnavailableAppIDs.contains) ?? false
        }
        let remaining = unknown.count - unavailable
        if appState.isProbingSteamPlatforms {
            LarNotice(.progress, "Checking which systems \(remaining) uninstalled games support…")
        } else if remaining > 0 {
            LarNotice(.info, "\(remaining) uninstalled games haven’t been checked for Mac and Windows support") {
                Button("Check More") { appState.probeSteamPlatformSupportIfNeeded(maxCount: 40) }
            }
        } else if unavailable > 0 {
            LarNotice(.info, "Steam doesn’t say which systems \(unavailable) uninstalled games support")
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if section == .steamLibrary, appState.isSteamConnected {
                Button("Sync Steam Library", systemImage: "arrow.triangle.2.circlepath") {
                    Task { syncNote = await appState.syncOwnedSteamGames() }
                }
                .disabled(appState.isSyncingSteamOwned)
                .help("Sync Steam Library")
            }
            Menu {
                Picker("Filter", selection: $appState.filterMode) {
                    ForEach(filters) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                if section != .recentlyPlayed, section != .search {
                    Picker("Sort By", selection: $appState.sortMode) {
                        ForEach(LibrarySortMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                }
                Picker("Covers", selection: $appState.gridAspectMode) {
                    ForEach(GridAspectMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Label(
                    "Filter and Sort",
                    systemImage: appState.filterMode == .all
                        ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
                )
            }
            .menuIndicator(.hidden)
            .help("Filter, sort and cover shapes")
        }
    }

    private var filters: [LibraryFilterMode] {
        switch section {
        case .steamLibrary: [.all, .installed, .notInstalled, .macOS, .windows]
        case .platform: [.all, .installed, .notInstalled]
        default: LibraryFilterMode.allCases
        }
    }

    // MARK: - Empty

    private var emptyState: some View {
        ContentUnavailableView {
            Label(emptyTitle.title, systemImage: emptyTitle.symbol)
        } description: {
            Text(emptyTitle.message)
        } actions: {
            if appState.filterMode != .all {
                Button("Clear Filter") { appState.filterMode = .all }
            } else if section == .allGames {
                Button("Set Up Lar Games…") { appState.showingSetupAssistant = true }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var emptyTitle: (title: String, symbol: String, message: String) {
        if appState.filterMode != .all {
            return ("No Matching Games", "line.3.horizontal.decrease", "No game here matches the filter.")
        }
        switch section {
        case .search:
            return ("No Results for “\(appState.searchText)”", "magnifyingglass", "Check the spelling or try another name.")
        case .favorites:
            return ("No Favorites Yet", "star", "Add a game to your favorites to keep it here.")
        case .recentlyPlayed:
            return ("Nothing Played Yet", "clock", "Games you play appear here, the latest first.")
        case .steamLibrary:
            return ("No Steam Games", "cloud", "Sign in or install a game with Steam to see it here.")
        default:
            return ("No Games Yet", "gamecontroller", "Add your Steam library or a folder of games to get started.")
        }
    }
}

/// One row of the grid, which alone redraws as the selection moves in and out of it.
private struct GridRow: View {
    let appState: AppState
    let row: ShelfRow
    let showsPlatform: Bool

    var body: some View {
        HStack(alignment: .top, spacing: LarMetrics.shelfSpacing) {
            ForEach(row.entries) { entry in
                GameCard(
                    appState: appState, game: entry.game, width: entry.width, height: row.artworkHeight,
                    isSelected: appState.selectedGameID == entry.id, showsPlatform: showsPlatform
                )
            }
        }
    }
}

/// Whether the platform's games can run here, with the way to install what's missing.
struct RuntimeStatusButton: View {
    @Bindable var appState: AppState
    let game: LibraryGame
    /// What installing had to say once it finished.
    let onNote: (String) -> Void

    var body: some View {
        let runtime = appState.runtimeDetails(for: game)
        if let install = appState.runtimeInstall(for: runtime) {
            HStack(spacing: LarSpacing.related) {
                LarTag(install.title, systemImage: "arrow.down.circle.fill", tint: LarColor.accent)
                Button("Cancel \(install.progress.displayName)", systemImage: "xmark.circle.fill") {
                    appState.cancelRuntimeInstall(id: install.id)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Cancel")
            }
        } else if let problem = appState.runtimeProblem(runtime) {
            HStack(spacing: LarSpacing.related) {
                LarTag(problem.title, systemImage: "exclamationmark.triangle.fill", tint: LarColor.warning)
                if let install = problem.install {
                    Button(problem.installTitle) {
                        Task {
                            if let note = await install() { onNote(note) }
                        }
                    }
                    .disabled(appState.isChangingRuntimeLocation)
                } else {
                    Button("Open Runtimes") { appState.open(.runtimes) }
                }
            }
        } else if runtime.runnerID != .nativeMacOS {
            LarTag(runtime.runtimeName, systemImage: "checkmark.circle.fill", tint: LarColor.success)
        }
    }
}

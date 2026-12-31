import AppKit
import LarGamesCore
import SwiftUI

/// Lightweight AppKit bridge that registers the main window reference with `GamepadNavigator`
/// so controller input is strictly scoped to the main library window (never Settings or modal sheets).
private struct MainWindowRegistrar: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                onWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            onWindow(window)
        }
    }
}

struct MainWindowView: View {
    @Bindable var appState: AppState
    @Bindable var gamepad: GamepadNavigator

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var visibilityBeforeCouch: NavigationSplitViewVisibility?
    @State private var detailGameID: String?
    @State private var packedRows: [ShelfRow] = []
    @State private var detailConfirmTrigger: Int = 0

    private var activeNavigationTitle: String {
        if appState.isCouchModeActive { return "" }
        if let detailGameID, let game = appState.games.first(where: { $0.id == detailGameID }) {
            return game.game.title
        }
        return appState.selectedSection.title
    }

    private var activeNavigationSubtitle: String {
        if appState.isCouchModeActive || detailGameID != nil { return "" }
        switch appState.selectedSection {
        case .allGames, .recentlyPlayed, .favorites, .platform:
            let count = appState.filteredGames.count
            return count == 1 ? "1 game" : "\(count) games"
        case .achievements, .saveVault, .runtimes:
            return ""
        }
    }

    var body: some View {
        Group {
            if appState.isCouchModeActive {
                CouchModeOverlayView(
                    appState: appState,
                    onOpenDetail: { game in
                        appState.selectedGameID = game.id
                        detailGameID = game.id
                        withAnimation(.easeInOut(duration: 0.2)) {
                            appState.isCouchModeActive = false
                        }
                    },
                    onExit: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            appState.isCouchModeActive = false
                        }
                    }
                )
                .toolbar(removing: .title)
                .toolbar(.hidden, for: .windowToolbar)
            } else {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar
                } detail: {
                    VStack(spacing: 0) {
                        if let errorMessage = appState.errorMessage {
                            errorBanner(errorMessage)
                        }
                        detailContent
                    }
                    .navigationTitle(activeNavigationTitle)
                    .navigationSubtitle(activeNavigationSubtitle)
                }
                .navigationSplitViewStyle(.balanced)
                .searchable(text: $appState.searchText, placement: .toolbar, prompt: "Search games or systems")
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        if !gamepad.connectedControllerNames.isEmpty {
                            Label(gamepad.connectedControllerNames.first ?? "Controller", systemImage: "gamecontroller.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }

                        if detailGameID == nil {
                            viewOptionsMenu
                        }

                        Button {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                appState.isCouchModeActive = true
                            }
                        } label: {
                            Label("Couch Mode", systemImage: "tv")
                                .labelStyle(.titleAndIcon)
                        }
                        .help("Enter Couch Mode (⇧⌘F)")
                    }
                }
            }
        }
        .onChange(of: appState.isCouchModeActive) { _, isCouch in
            if isCouch {
                visibilityBeforeCouch = columnVisibility
                columnVisibility = .detailOnly
            } else if let prior = visibilityBeforeCouch {
                columnVisibility = prior
                visibilityBeforeCouch = nil
            }
        }
        .background(
            MainWindowRegistrar { window in
                gamepad.mainWindow = window
            }
        )
        .task {
            gamepad.onCommand = { command in
                handleGamepadCommand(command)
            }
            await appState.bootstrap()
        }
        .onDisappear {
            gamepad.onCommand = nil
        }
    }

    /// Clean, self-explanatory View, Filter & Sort menu matching `lar-apple`'s `CollectionView.optionsMenu`.
    private var viewOptionsMenu: some View {
        Menu {
            Section("Layout") {
                ForEach(GridAspectMode.allCases) { mode in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            appState.gridAspectMode = mode
                        }
                    } label: {
                        if appState.gridAspectMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }

            Section("Filter") {
                ForEach(LibraryFilterMode.allCases) { mode in
                    Button {
                        appState.filterMode = mode
                    } label: {
                        if appState.filterMode == mode {
                            Label(mode.rawValue, systemImage: "checkmark")
                        } else {
                            Text(mode.rawValue)
                        }
                    }
                }
            }

            Section("Sort By") {
                ForEach(LibrarySortMode.allCases) { mode in
                    Button {
                        appState.sortMode = mode
                    } label: {
                        if appState.sortMode == mode {
                            Label(mode.rawValue, systemImage: "checkmark")
                        } else {
                            Text(mode.rawValue)
                        }
                    }
                }
            }

            Divider()

            Button {
                Task { await appState.scanLibrary() }
            } label: {
                Label(appState.isScanning ? "Refreshing Library…" : "Refresh Library", systemImage: "arrow.clockwise")
            }
            .disabled(appState.isScanning)
        } label: {
            Label("View", systemImage: "line.3.horizontal.decrease.circle")
                .labelStyle(.titleAndIcon)
        }
        .help("Layout, filter, sort, and refresh library")
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            Button("Dismiss") {
                appState.dismissError()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var sidebar: some View {
        List(selection: Binding(
            get: { appState.selectedSection },
            set: { newValue in
                if let newValue {
                    appState.selectedSection = newValue
                    detailGameID = nil
                }
            }
        )) {
            Section {
                LarLockupView(fontSize: 16.5)
                    .padding(.vertical, 5)
            }
            .listRowSeparator(.hidden)

            Section("Library") {
                sidebarRow(.allGames, count: appState.games.count)
                sidebarRow(.recentlyPlayed, count: appState.games.filter { $0.lastPlayedAt != nil }.count)
                sidebarRow(.favorites, count: appState.games.filter { $0.game.isFavorite }.count)
            }

            if !appState.discoveredPlatforms.isEmpty {
                Section("Platforms") {
                    ForEach(appState.discoveredPlatforms, id: \.system) { entry in
                        sidebarPlatformRow(entry.system, count: entry.count)
                    }
                }
            }

            Section("Tools") {
                sidebarRow(.achievements, count: nil)
                sidebarRow(.saveVault, count: nil)
                sidebarRow(.runtimes, count: nil)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 284)
    }

    private func sidebarRow(_ section: SidebarSection, count: Int?) -> some View {
        HStack {
            Label(section.title, systemImage: section.systemImage)
            Spacer()
            if let count, count > 0 {
                Text("\(count)")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(section)
    }

    private func sidebarPlatformRow(_ system: PlatformSystem, count: Int) -> some View {
        HStack(spacing: 8) {
            PlatformGlyphView(system: system, size: 15)
                .foregroundStyle(.secondary)
            Text(system.displayName)
                .lineLimit(1)
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(SidebarSection.platform(system))
    }

    @ViewBuilder
    private var detailContent: some View {
        if let detailGameID, let game = appState.games.first(where: { $0.id == detailGameID }) {
            GameDetailView(
                appState: appState,
                libraryGame: game,
                confirmTrigger: detailConfirmTrigger
            ) {
                self.detailGameID = nil
            }
        } else {
            switch appState.selectedSection {
            case .allGames, .recentlyPlayed, .favorites, .platform:
                LibraryGridView(
                    appState: appState,
                    packedRows: $packedRows,
                    onOpenDetail: { selected in
                        detailGameID = selected.id
                    }
                )
            case .achievements:
                ContentUnavailableView(
                    "Unified Achievements",
                    systemImage: "trophy",
                    description: Text("Steam Achievements and RetroAchievements (including Hardcore mode) will appear here once connected.")
                )
            case .saveVault:
                ContentUnavailableView(
                    "Unified Save Vault",
                    systemImage: "externaldrive.badge.checkmark",
                    description: Text("Automatic save snapshots and one-click rollback across your Macs are coming soon.")
                )
            case .runtimes:
                ContentUnavailableView(
                    "Runtimes & Updates",
                    systemImage: "shippingbox",
                    description: Text("Managed ARM64 Windows runtimes, emulator cores, and dependency updates will appear here.")
                )
            }
        }
    }

    /// Single source of truth for Couch Mode focus so rendering and A-button confirm always agree.
    static func resolvedCouchFocus(in visible: [LibraryGame], selectedGameID: String?) -> LibraryGame? {
        if let selectedGameID, let match = visible.first(where: { $0.id == selectedGameID }) {
            return match
        }
        return visible.first
    }

    private func handleGamepadCommand(_ command: GamepadCommand) {
        let visible = appState.filteredGames

        if appState.isCouchModeActive {
            switch command {
            case .moveRight:
                moveLinearSelection(in: visible, delta: 1)
            case .moveLeft:
                moveLinearSelection(in: visible, delta: -1)
            case .confirm:
                if let focused = Self.resolvedCouchFocus(in: visible, selectedGameID: appState.selectedGameID) {
                    appState.selectedGameID = focused.id
                    detailGameID = focused.id
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appState.isCouchModeActive = false
                    }
                }
            case .back, .toggleCouchMode:
                withAnimation(.easeInOut(duration: 0.2)) {
                    appState.isCouchModeActive = false
                }
            case .nextSection:
                cycleSection(delta: 1)
            case .previousSection:
                cycleSection(delta: -1)
            case .moveUp, .moveDown:
                break
            }
            return
        }

        switch command {
        case .moveRight, .moveLeft, .moveDown, .moveUp:
            guard detailGameID == nil else { return }
            if !packedRows.isEmpty {
                appState.selectedGameID = AdaptiveShelfPacker.moveSelection(
                    from: appState.selectedGameID,
                    in: packedRows,
                    direction: command
                )
            } else {
                let delta = (command == .moveRight || command == .moveDown) ? 1 : -1
                moveLinearSelection(in: visible, delta: delta)
            }
        case .confirm:
            if detailGameID != nil {
                detailConfirmTrigger += 1
            } else if let current = appState.selectedGameID,
                      let match = visible.first(where: { $0.id == current }) {
                detailGameID = match.id
            } else if let first = visible.first {
                appState.selectedGameID = first.id
            }
        case .back:
            detailGameID = nil
        case .nextSection:
            cycleSection(delta: 1)
        case .previousSection:
            cycleSection(delta: -1)
        case .toggleCouchMode:
            withAnimation(.easeInOut(duration: 0.22)) {
                appState.isCouchModeActive.toggle()
            }
        }
    }

    private func moveLinearSelection(in visible: [LibraryGame], delta: Int) {
        guard !visible.isEmpty else { return }
        if let current = appState.selectedGameID,
           let idx = visible.firstIndex(where: { $0.id == current }) {
            let nextIdx = min(max(idx + delta, 0), visible.count - 1)
            appState.selectedGameID = visible[nextIdx].id
        } else {
            appState.selectedGameID = delta >= 0 ? visible.first?.id : visible.last?.id
        }
    }

    private func cycleSection(delta: Int) {
        var sections: [SidebarSection] = [.allGames, .recentlyPlayed, .favorites]
        sections.append(contentsOf: appState.discoveredPlatforms.map { .platform($0.system) })
        sections.append(contentsOf: [.achievements, .saveVault, .runtimes])
        guard let idx = sections.firstIndex(of: appState.selectedSection) else { return }
        let next = (idx + delta + sections.count) % sections.count
        appState.selectedSection = sections[next]
        detailGameID = nil
        appState.selectedGameID = appState.filteredGames.first?.id
    }
}

/// Full-window controller-first Couch Mode experience (hides desktop chrome completely,
/// renders ambient hero backdrop + equal-height natural-aspect cover shelf + crisp captions + TV-legible hints).
private struct CouchModeOverlayView: View {
    @Bindable var appState: AppState
    let onOpenDetail: (LibraryGame) -> Void
    let onExit: () -> Void

    @State private var backdropImage: NSImage?

    private let darkAccent = LarTheme.accent(for: .dark)

    var body: some View {
        let visibleGames = appState.filteredGames
        let focusedGame = MainWindowView.resolvedCouchFocus(in: visibleGames, selectedGameID: appState.selectedGameID)
        let focusedHeroPath = focusedGame.flatMap { LocalImageCache.resolveLocalPath(for: $0.artwork[.hero]) }
        let focusedPalette = focusedGame.map { CollectorPalette.swatch(for: $0.game.syncID) }

        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.06, green: 0.06, blue: 0.09),
                    (focusedPalette?.bottom ?? Color(red: 0.10, green: 0.08, blue: 0.14)).opacity(0.85),
                    Color(red: 0.05, green: 0.05, blue: 0.08),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if let backdropImage {
                GeometryReader { geo in
                    Image(nsImage: backdropImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height * 0.68)
                        .clipped()
                        .opacity(0.34)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0.0),
                                    .init(color: .white.opacity(0.50), location: 0.55),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                .ignoresSafeArea()
            } else if let focusedPalette {
                RadialGradient(
                    colors: [focusedPalette.glow.opacity(0.22), Color.clear],
                    center: .topTrailing,
                    startRadius: 40,
                    endRadius: 680
                )
                .ignoresSafeArea()
            }

            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    LarLockupView(fontSize: 19)
                        .environment(\.colorScheme, .dark)
                    Spacer()
                    Text(appState.selectedSection.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.white.opacity(0.10)))
                    Button {
                        onExit()
                    } label: {
                        Label("Exit Couch Mode", systemImage: "xmark.circle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(.white.opacity(0.12))
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                            )
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 40)
                .padding(.top, 26)

                Spacer(minLength: 4)

                if let focusedGame {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 7) {
                            PlatformGlyphView(
                                system: focusedGame.game.platformSystem,
                                size: 15,
                                color: darkAccent
                            )
                            Text(focusedGame.game.platformSystem.displayName)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(darkAccent)
                        }

                        Text(focusedGame.game.title)
                            .font(.system(size: 40, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)

                        HStack(spacing: 12) {
                            Text(AppState.formatPlaytime(seconds: focusedGame.combinedPlaytimeSeconds))
                            if focusedGame.isInstalled {
                                Text("·")
                                Text("Ready to Play")
                            }
                        }
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.75))

                        HStack(spacing: 12) {
                            Button {
                                onOpenDetail(focusedGame)
                            } label: {
                                Label("Open Game", systemImage: "play.fill")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 26)
                                    .padding(.vertical, 11)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(LarTheme.brandFill)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
                                    )
                                    .shadow(color: LarTheme.brandFill.opacity(0.55), radius: 14, y: 5)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 40)

                    // Edge-to-edge equal-height natural-aspect carousel with crisp captions
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .bottom, spacing: 20) {
                                ForEach(visibleGames) { item in
                                    let isFocused = item.id == focusedGame.id
                                    let rowHeight: CGFloat = isFocused ? 248 : 216
                                    let aspect = couchAspect(for: item)
                                    let cardWidth = max(124, floor(rowHeight * aspect))

                                    Button {
                                        appState.selectedGameID = item.id
                                        onOpenDetail(item)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 9) {
                                            GameCoverArtworkView(
                                                libraryGame: item,
                                                width: cardWidth,
                                                height: rowHeight,
                                                isSelected: isFocused
                                            )

                                            Text(verbatim: item.game.title)
                                                .font(isFocused ? .callout.weight(.semibold) : .caption.weight(.medium))
                                                .foregroundStyle(isFocused ? .white : .white.opacity(0.72))
                                                .larSingleLine()
                                                .frame(width: cardWidth, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)
                                }
                            }
                            .padding(.horizontal, 40)
                            .padding(.vertical, 14)
                        }
                        .onAppear {
                            proxy.scrollTo(focusedGame.id, anchor: .center)
                        }
                        .onChange(of: appState.selectedGameID) { _, newID in
                            if let newID {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    proxy.scrollTo(newID, anchor: .center)
                                }
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "No Games in Section",
                        systemImage: "gamecontroller",
                        description: Text("Switch sections with LB / RB or exit Couch Mode to add a library folder.")
                    )
                    .environment(\.colorScheme, .dark)
                    .padding(.horizontal, 40)
                }

                Spacer(minLength: 4)

                HStack(spacing: 24) {
                    couchHint("D-Pad", label: "Browse")
                    couchHint("A", label: "Open")
                    couchHint("B / Esc", label: "Exit")
                    couchHint("LB / RB", label: "Section")
                    Spacer()
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 28)
            }
        }
        .environment(\.colorScheme, .dark)
        .task(id: focusedHeroPath) {
            guard let path = focusedHeroPath else {
                backdropImage = nil
                return
            }
            let img = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: 1600)
            guard !Task.isCancelled else { return }
            backdropImage = img
        }
        .onAppear {
            if let resolved = MainWindowView.resolvedCouchFocus(in: visibleGames, selectedGameID: appState.selectedGameID) {
                appState.selectedGameID = resolved.id
            }
        }
    }

    private func couchAspect(for item: LibraryGame) -> CGFloat {
        if let record = item.artwork[.cover] ?? item.artwork[.icon],
           let path = LocalImageCache.resolveLocalPath(for: record),
           let ratio = LocalImageCache.shared.imageAspectRatio(atPath: path) {
            return CGFloat(min(max(ratio, 0.58), 2.15))
        }
        return CGFloat(min(max(item.game.platformSystem.nativeBoxAspectRatio, 0.58), 2.15))
    }

    private func couchHint(_ key: String, label: String) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.caption.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(.white.opacity(0.92)))
            Text(label)
                .font(.callout.weight(.medium))
                .foregroundStyle(.white.opacity(0.84))
        }
    }
}

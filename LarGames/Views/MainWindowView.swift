import LarGamesCore
import SwiftUI

struct MainWindowView: View {
    @Bindable var appState: AppState
    @Bindable var gamepad: GamepadNavigator

    @State private var detailGameID: String?
    @State private var gridColumnCount: Int = 4

    var body: some View {
        ZStack {
            NavigationSplitView {
                sidebar
            } detail: {
                VStack(spacing: 0) {
                    if let errorMessage = appState.errorMessage {
                        errorBanner(errorMessage)
                    }
                    detailContent
                }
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

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            appState.gridAspectMode = appState.gridAspectMode == .uniformPoster ? .nativeBoxShape : .uniformPoster
                        }
                    } label: {
                        Image(systemName: appState.gridAspectMode == .uniformPoster ? "rectangle.grid.2x2" : "rectangle.3.group")
                    }
                    .help(appState.gridAspectMode == .uniformPoster
                        ? "Switch to Native Box Shapes"
                        : "Switch to Uniform 2:3 Posters")

                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            appState.isCouchModeActive.toggle()
                        }
                    } label: {
                        Image(systemName: appState.isCouchModeActive ? "tv.fill" : "tv")
                    }
                    .help("Toggle Couch Mode (⇧⌘F)")

                    Button {
                        Task { await appState.scanLibrary() }
                    } label: {
                        if appState.isScanning {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(appState.isScanning)
                    .help("Rescan Library (⌘R)")
                }
            }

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
                .transition(.opacity)
                .zIndex(10)
            }
        }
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
                LarLockupView(fontSize: 17)
                    .padding(.vertical, 6)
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
                        sidebarRow(.platform(entry.system), count: entry.count)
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
        .navigationSplitViewColumnWidth(min: 208, ideal: 232, max: 280)
    }

    private func sidebarRow(_ section: SidebarSection, count: Int?) -> some View {
        HStack {
            Label(section.title, systemImage: section.systemImage)
            Spacer()
            if let count, count > 0 {
                Text("\(count)")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
        }
        .tag(section)
    }

    @ViewBuilder
    private var detailContent: some View {
        if let detailGameID, let game = appState.games.first(where: { $0.id == detailGameID }) {
            GameDetailView(appState: appState, libraryGame: game) {
                self.detailGameID = nil
            }
        } else {
            switch appState.selectedSection {
            case .allGames, .recentlyPlayed, .favorites, .platform:
                LibraryGridView(
                    appState: appState,
                    columnCount: $gridColumnCount,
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

    private func handleGamepadCommand(_ command: GamepadCommand) {
        let visible = appState.filteredGames
        let cols = max(1, gridColumnCount)

        if appState.isCouchModeActive {
            switch command {
            case .moveRight:
                moveSelection(in: visible, delta: 1)
            case .moveLeft:
                moveSelection(in: visible, delta: -1)
            case .confirm:
                if let current = appState.selectedGameID,
                   let match = visible.first(where: { $0.id == current }) {
                    detailGameID = match.id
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
        case .moveRight:
            guard detailGameID == nil else { return }
            moveSelection(in: visible, delta: 1)
        case .moveLeft:
            guard detailGameID == nil else { return }
            moveSelection(in: visible, delta: -1)
        case .moveDown:
            guard detailGameID == nil else { return }
            moveSelection(in: visible, delta: cols)
        case .moveUp:
            guard detailGameID == nil else { return }
            moveSelection(in: visible, delta: -cols)
        case .confirm:
            // Only confirm a selection currently visible in the active filter/section.
            if detailGameID == nil,
               let current = appState.selectedGameID,
               let match = visible.first(where: { $0.id == current }) {
                detailGameID = match.id
            } else if detailGameID == nil, let first = visible.first {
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

    private func moveSelection(in visible: [LibraryGame], delta: Int) {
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

/// Controller-first Couch Mode overlay toggled via Menu/Home controller button or toolbar.
private struct CouchModeOverlayView: View {
    @Bindable var appState: AppState
    let onOpenDetail: (LibraryGame) -> Void
    let onExit: () -> Void

    @State private var backdropImage: NSImage?

    private let darkAccent = LarTheme.accent(for: .dark)

    var body: some View {
        let visibleGames = appState.filteredGames
        let focusedGame = visibleGames.first(where: { $0.id == appState.selectedGameID }) ?? visibleGames.first
        let focusedHeroPath = focusedGame.flatMap { LocalImageCache.resolveLocalPath(for: $0.artwork[.hero]) }

        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.07, blue: 0.10),
                    Color(red: 0.11, green: 0.09, blue: 0.15),
                    Color(red: 0.05, green: 0.06, blue: 0.09),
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
                        .frame(width: geo.size.width, height: geo.size.height * 0.65)
                        .clipped()
                        .opacity(0.28)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0.0),
                                    .init(color: .white.opacity(0.45), location: 0.55),
                                    .init(color: .clear, location: 1.0),
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                }
                .ignoresSafeArea()
            }

            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    LarLockupView(fontSize: 18)
                        .environment(\.colorScheme, .dark)
                    Spacer()
                    Text(appState.selectedSection.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.white.opacity(0.11)))
                    Button {
                        onExit()
                    } label: {
                        Label("Exit Couch Mode", systemImage: "xmark.circle.fill")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 12)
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

                Spacer()

                if let focusedGame {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(focusedGame.game.platformSystem.displayName.uppercased())
                            .font(.caption.weight(.bold))
                            .tracking(1.3)
                            .foregroundStyle(darkAccent)
                        Text(focusedGame.game.title)
                            .font(.system(size: 38, weight: .bold))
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
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(LarTheme.brandFill)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                                    )
                                    .shadow(color: LarTheme.brandFill.opacity(0.45), radius: 10, y: 4)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 8)
                    }

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 18) {
                                ForEach(visibleGames) { item in
                                    let isFocused = item.id == focusedGame.id
                                    Button {
                                        appState.selectedGameID = item.id
                                        onOpenDetail(item)
                                    } label: {
                                        GameCoverThumbnailView(
                                            libraryGame: item,
                                            aspectRatio: item.game.platformSystem.cardAspectRatio(for: appState.gridAspectMode),
                                            isSelected: isFocused
                                        )
                                        .frame(width: isFocused ? 186 : 156)
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)
                                }
                            }
                            .padding(.vertical, 12)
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
                }

                Spacer()

                HStack(spacing: 18) {
                    couchHint("D-Pad", label: "Browse")
                    couchHint("A", label: "Open")
                    couchHint("B / Esc", label: "Exit")
                    couchHint("LB / RB", label: "Section")
                    Spacer()
                }
                .padding(.top, 6)
            }
            .padding(32)
        }
        .environment(\.colorScheme, .dark)
        .task(id: focusedHeroPath) {
            guard let path = focusedHeroPath else {
                backdropImage = nil
                return
            }
            let img = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: 1200)
            guard !Task.isCancelled else { return }
            backdropImage = img
        }
        .onAppear {
            if appState.selectedGameID == nil || !visibleGames.contains(where: { $0.id == appState.selectedGameID }) {
                appState.selectedGameID = visibleGames.first?.id
            }
        }
    }

    private func couchHint(_ key: String, label: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(.white.opacity(0.92)))
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.78))
        }
    }
}

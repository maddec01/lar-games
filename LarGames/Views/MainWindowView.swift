import AppKit
import LarGamesCore
import SwiftUI

/// Lightweight AppKit bridge that registers the main window reference with `GamepadNavigator`
/// (strictly scoping controller input to the main library window) and cleanly hides/restores
/// macOS traffic lights when entering or exiting chrome-free Couch Mode.
private struct MainWindowRegistrar: NSViewRepresentable {
    let isCouchModeActive: Bool
    let isDetailActive: Bool
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window {
                applyChrome(to: window)
                onWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            applyChrome(to: window)
            onWindow(window)
        }
    }

    @MainActor
    private func applyChrome(to window: NSWindow) {
        let useTransparentChrome = isCouchModeActive || isDetailActive
        window.styleMask.insert(.fullSizeContentView)
        window.toolbarStyle = .unified
        window.titlebarAppearsTransparent = useTransparentChrome
        window.titlebarSeparatorStyle = useTransparentChrome ? .none : .automatic

        for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(buttonType)?.isHidden = isCouchModeActive
        }
        window.toolbar?.isVisible = !isCouchModeActive
        window.titleVisibility = isCouchModeActive ? .hidden : .visible
    }
}

enum CouchDetailAction: Int, CaseIterable {
    case primary = 0
    case favorite = 1
    case back = 2
}

private enum WindowFocusTarget: Hashable {
    case library
    case detail
    case couch
}

struct MainWindowView: View {
    @Bindable var appState: AppState
    @Bindable var gamepad: GamepadNavigator

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var visibilityBeforeCouch: NavigationSplitViewVisibility?
    @State private var detailGameID: String?
    @State private var artworkPickerGame: LibraryGame?
    @State private var couchDetailGameID: String?
    @State private var couchDetailAction: CouchDetailAction = .primary
    @State private var packedRows: [ShelfRow] = []
    @State private var detailConfirmTrigger: Int = 0
    @State private var showingDownloadsPopover = false
    @FocusState private var activeFocus: WindowFocusTarget?

    init(
        appState: AppState,
        gamepad: GamepadNavigator,
        initialDetailGameID: String? = nil,
        initialCouchDetailGameID: String? = nil
    ) {
        self.appState = appState
        self.gamepad = gamepad
        _detailGameID = State(initialValue: initialDetailGameID)
        _couchDetailGameID = State(initialValue: initialCouchDetailGameID)
    }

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
        case .steamLibrary:
            let count = appState.visibleSteamLibraryGames.count
            return count == 1 ? "1 game" : "\(count) games"
        case .systems:
            let count = appState.discoveredPlatforms.count
            return count == 1 ? "1 system" : "\(count) systems"
        case .home, .achievements, .saveVault, .runtimes:
            return ""
        }
    }

    var body: some View {
        // Keep `NavigationSplitView` mounted with a stable identity (never swapping `.searchable` or
        // replacing the split view tree!) so macOS keyboard focus is never orphaned when opening a game
        // or entering/exiting Couch Mode from the sidebar.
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
            .toolbarBackgroundVisibility(
                (appState.isCouchModeActive || detailGameID != nil) ? .hidden : .automatic,
                for: .windowToolbar
            )
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: $appState.searchText, placement: .toolbar, prompt: "Search games")
        .toolbar {
            if !appState.isCouchModeActive && detailGameID != nil {
                ToolbarItem(placement: .navigation) {
                    Button {
                        detailGameID = nil
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .help("Back to \(appState.selectedSection.title)")
                }
            }

            if !appState.isCouchModeActive {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !appState.activeRuntimeInstalls.isEmpty {
                        Button {
                            showingDownloadsPopover.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                toolbarDownloadRing
                                Text(toolbarInstallSummaryText)
                                    .font(.caption.weight(.medium).monospacedDigit())
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Show active runtime downloads")
                        .popover(isPresented: $showingDownloadsPopover, arrowEdge: .bottom) {
                            activeDownloadsPopover
                        }
                    }

                    if !gamepad.connectedControllerNames.isEmpty {
                        Label(gamepad.connectedControllerNames.first ?? "Controller", systemImage: "gamecontroller.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    if detailGameID == nil && isLibrarySection(appState.selectedSection) {
                        viewOptionsMenu
                    }

                    displayModeToolbarMenu

                    Button {
                        appState.showingSetupAssistant = true
                    } label: {
                        Label("Setup", systemImage: "wand.and.stars")
                            .labelStyle(.titleAndIcon)
                    }
                    .help("Open Setup Assistant")

                    Button {
                        couchDetailGameID = nil
                        couchDetailAction = .primary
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
        .toolbar(appState.isCouchModeActive ? .hidden : .visible, for: .windowToolbar)
        .disabled(appState.isCouchModeActive)
        .accessibilityHidden(appState.isCouchModeActive)
        .overlay {
            if appState.isCouchModeActive {
                CouchModeOverlayView(
                    appState: appState,
                    couchDetailGameID: $couchDetailGameID,
                    focusedDetailAction: $couchDetailAction,
                    confirmTrigger: detailConfirmTrigger,
                    onExit: {
                        couchDetailGameID = nil
                        withAnimation(.easeInOut(duration: 0.2)) {
                            appState.isCouchModeActive = false
                        }
                    }
                )
                .ignoresSafeArea()
                .focusable()
                .focusEffectDisabled()
                .focused($activeFocus, equals: .couch)
                .onAppear {
                    DispatchQueue.main.async {
                        activeFocus = .couch
                    }
                }
                .onKeyPress(.tab) { return .handled }
                .onKeyPress(.rightArrow) { handleGamepadCommand(.moveRight); return .handled }
                .onKeyPress(.leftArrow) { handleGamepadCommand(.moveLeft); return .handled }
                .onKeyPress(.downArrow) { handleGamepadCommand(.moveDown); return .handled }
                .onKeyPress(.upArrow) { handleGamepadCommand(.moveUp); return .handled }
                .onKeyPress(.return) { handleGamepadCommand(.confirm); return .handled }
                .onKeyPress(.escape) { handleGamepadCommand(.back); return .handled }
                .transition(.opacity)
            }
        }
        .onKeyPress(.rightArrow) {
            guard !appState.isCouchModeActive else { return .ignored }
            handleGamepadCommand(.moveRight)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard !appState.isCouchModeActive else { return .ignored }
            handleGamepadCommand(.moveLeft)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !appState.isCouchModeActive else { return .ignored }
            handleGamepadCommand(.moveDown)
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !appState.isCouchModeActive else { return .ignored }
            handleGamepadCommand(.moveUp)
            return .handled
        }
        .onKeyPress(.return) {
            guard !appState.isCouchModeActive else { return .ignored }
            handleGamepadCommand(.confirm)
            return .handled
        }
        .onKeyPress(.escape) {
            if appState.isCouchModeActive || detailGameID != nil {
                handleGamepadCommand(.back)
                return .handled
            }
            return .ignored
        }
        .onChange(of: appState.activeRuntimeInstalls.isEmpty) { _, isEmpty in
            if isEmpty {
                showingDownloadsPopover = false
            }
        }
        .onChange(of: detailGameID) { _, newDetail in
            DispatchQueue.main.async {
                activeFocus = newDetail != nil ? .detail : .library
            }
        }
        .onChange(of: couchDetailGameID) { _, newID in
            if newID != nil {
                couchDetailAction = .primary
            }
            if appState.isCouchModeActive {
                DispatchQueue.main.async {
                    activeFocus = .couch
                }
            }
        }
        .onChange(of: appState.isCouchModeActive) { _, isCouch in
            if isCouch {
                visibilityBeforeCouch = columnVisibility
                columnVisibility = .detailOnly
                couchDetailAction = .primary
                DispatchQueue.main.async {
                    activeFocus = .couch
                }
            } else {
                couchDetailGameID = nil
                if let prior = visibilityBeforeCouch {
                    columnVisibility = prior
                    visibilityBeforeCouch = nil
                }
                DispatchQueue.main.async {
                    activeFocus = detailGameID != nil ? .detail : .library
                }
            }
        }
        .background(
            MainWindowRegistrar(
                isCouchModeActive: appState.isCouchModeActive,
                isDetailActive: detailGameID != nil
            ) { window in
                gamepad.mainWindow = window
            }
        )
        .sheet(item: $artworkPickerGame) { game in
            ChangeArtworkSheet(appState: appState, libraryGame: game)
        }
        .sheet(item: $appState.ambiguousExecutablePrompt) { prompt in
            ExecutablePickerSheet(
                prompt: prompt,
                onSelect: { chosenPath in
                    Task {
                        await appState.confirmAmbiguousExecutable(prompt: prompt, chosenPath: chosenPath)
                    }
                },
                onCancel: {
                    appState.ambiguousExecutablePrompt = nil
                }
            )
        }
        .sheet(item: $appState.activeInstallSheet) { context in
            InstallProgressSheet(
                appState: appState,
                context: context,
                onDismiss: {
                    appState.activeInstallSheet = nil
                }
            )
        }
        .sheet(item: $appState.activeLaunchPreparation) { preparation in
            GameLaunchPreparationSheet(
                appState: appState,
                preparation: preparation
            )
        }
        .sheet(isPresented: $appState.showingSteamSignInSheet) {
            SteamQRSignInSheet(appState: appState) {
                appState.showingSteamSignInSheet = false
            }
        }
        .sheet(isPresented: $appState.showingSetupAssistant) {
            SetupAssistantSheet(appState: appState) {
                appState.showingSetupAssistant = false
            }
        }
        .environment(\.consoleArtPackPath, appState.customConsoleArtFolderPath)
        .task {
            gamepad.onCommand = { command in
                handleGamepadCommand(command)
            }
            if appState.isCouchModeActive {
                activeFocus = .couch
            } else if detailGameID != nil {
                activeFocus = .detail
            }
            await appState.bootstrap()
        }
        .onDisappear {
            gamepad.onCommand = nil
        }
    }

    private var toolbarAggregateFraction: Double? {
        let fractions = appState.activeRuntimeInstalls.values.compactMap(\.fractionCompleted)
        guard !fractions.isEmpty else { return nil }
        let avg = fractions.reduce(0, +) / Double(fractions.count)
        return min(max(avg, 0), 1)
    }

    @ViewBuilder
    private var toolbarDownloadRing: some View {
        if let frac = toolbarAggregateFraction {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.16), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(frac))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.15), value: frac)
            }
            .frame(width: 12, height: 12)
        } else {
            ProgressView()
                .controlSize(.mini)
        }
    }

    private var activeDownloadsPopover: some View {
        let items = appState.activeRuntimeInstalls
            .map { (key: $0.key, progress: $0.value) }
            .sorted { $0.key < $1.key }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(
                    items.count == 1 ? "Active Download" : "Active Downloads (\(items.count))",
                    systemImage: "arrow.down.circle.fill"
                )
                .font(.headline)
                Spacer()
            }

            if items.isEmpty {
                Text("No active runtime downloads.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 10) {
                    ForEach(items, id: \.key) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.progress.displayName)
                                .font(.subheadline.weight(.semibold))
                            RuntimeProgressInlineView(
                                progress: item.progress,
                                compact: true,
                                onCancel: {
                                    appState.cancelRuntimeInstall(id: item.key)
                                }
                            )
                        }
                    }
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Open Runtimes & Updates") {
                    showingDownloadsPopover = false
                    appState.selectedSection = .runtimes
                    detailGameID = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private var toolbarInstallSummaryText: String {
        let installs = appState.activeRuntimeInstalls.values
        if installs.count == 1, let first = installs.first {
            let pctSuffix = first.fractionCompleted.map { " · \(Int((min(max($0, 0), 1) * 100).rounded()))%" } ?? ""
            return "\(first.displayName)\(pctSuffix)"
        }
        if let avg = toolbarAggregateFraction {
            return "\(installs.count) Downloads · \(Int((avg * 100).rounded()))%"
        }
        return "\(installs.count) Downloads…"
    }

    private func isLibrarySection(_ section: SidebarSection) -> Bool {
        switch section {
        case .allGames, .recentlyPlayed, .favorites, .platform:
            return true
        case .home, .systems, .steamLibrary, .achievements, .saveVault, .runtimes:
            return false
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
                Label(appState.isScanning ? "Rescanning…" : "Rescan Library", systemImage: "arrow.clockwise")
            }
            .disabled(appState.isScanning)
        } label: {
            Label("View", systemImage: "line.3.horizontal.decrease.circle")
                .labelStyle(.titleAndIcon)
        }
        .help("Layout, filter, sort, and rescan library")
    }

    private var displayModeToolbarMenu: some View {
        Menu {
            Section("Default Display Mode") {
                ForEach(DisplayPolicy.allCases) { policy in
                    Button {
                        appState.globalDisplayPolicy = policy
                    } label: {
                        if appState.globalDisplayPolicy == policy {
                            Label(policy.title, systemImage: "checkmark")
                        } else {
                            Text(policy.title)
                        }
                    }
                }
            }
        } label: {
            Label(appState.globalDisplayPolicy.title, systemImage: "macwindow")
                .labelStyle(.titleAndIcon)
        }
        .help("Default display mode for all games. Override per game in Game Options.")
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
                sidebarRow(.home, count: nil)
                sidebarRow(.systems, count: appState.discoveredPlatforms.count)
                sidebarRow(.allGames, count: appState.visibleLibraryGames.count)
                sidebarRow(.recentlyPlayed, count: appState.visibleLibraryGames.filter { $0.lastPlayedAt != nil }.count)
                sidebarRow(.favorites, count: appState.visibleLibraryGames.filter { $0.game.isFavorite }.count)
                sidebarRow(.steamLibrary, count: appState.visibleSteamLibraryGames.count)
            }

            Section("Tools") {
                sidebarRow(.achievements, count: nil)
                sidebarRow(.saveVault, count: nil)
                sidebarRow(.runtimes, count: nil)
            }

            if !appState.discoveredPlatforms.isEmpty {
                Section("Platforms") {
                    ForEach(appState.discoveredPlatforms, id: \.system) { entry in
                        sidebarPlatformRow(entry.system, count: entry.count)
                    }
                }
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

    /// Uses native `Label` with `PlatformGlyphView` in the `icon:` slot so Platform text aligns to the
    /// exact same horizontal column as `Library` and `Tools` rows and inherits sidebar icon tinting + selection inversion.
    private func sidebarPlatformRow(_ system: PlatformSystem, count: Int) -> some View {
        HStack {
            Label {
                Text(system.displayName)
                    .lineLimit(1)
            } icon: {
                PlatformGlyphView(system: system, size: 15)
            }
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
            .focusable()
            .focusEffectDisabled()
            .focused($activeFocus, equals: .detail)
            .onAppear {
                DispatchQueue.main.async {
                    activeFocus = .detail
                }
            }
            .onKeyPress(.return) { handleGamepadCommand(.confirm); return .handled }
            .onKeyPress(.escape) { handleGamepadCommand(.back); return .handled }
        } else {
            switch appState.selectedSection {
            case .home:
                HomeOverviewView(
                    appState: appState,
                    onOpenDetail: { selected in
                        detailGameID = selected.id
                    },
                    onOpenSystem: { sys in
                        appState.selectedSection = .platform(sys)
                    },
                    onOpenAllSystems: {
                        appState.selectedSection = .systems
                    },
                    onOpenSteamLibrary: {
                        appState.selectedSection = .steamLibrary
                    },
                    onChangeArtwork: { selected in
                        artworkPickerGame = selected
                    }
                )
            case .systems:
                SystemsOverviewView(appState: appState) { sys in
                    appState.selectedSection = .platform(sys)
                }
            case .steamLibrary:
                SteamLibraryView(appState: appState) { selected in
                    detailGameID = selected.id
                }
            case .allGames, .recentlyPlayed, .favorites, .platform:
                LibraryGridView(
                    appState: appState,
                    packedRows: $packedRows,
                    onOpenDetail: { selected in
                        detailGameID = selected.id
                    },
                    onChangeArtwork: { selected in
                        artworkPickerGame = selected
                    }
                )
                .focusable()
                .focusEffectDisabled()
                .focused($activeFocus, equals: .library)
            case .achievements:
                AchievementsView(appState: appState) { selected in
                    detailGameID = selected.id
                }
            case .saveVault:
                SaveVaultView(appState: appState)
            case .runtimes:
                RuntimesView(appState: appState)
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
        // When the Launch Preparation sheet is presented, route controller input directly to it
        // so Couch Mode / gamepad users can confirm, retry, or cancel without ever getting stuck.
        if let prep = appState.activeLaunchPreparation {
            switch command {
            case .confirm:
                switch prep.phase {
                case .awaitingConfirmation:
                    appState.confirmAndStartLaunchPreparation()
                case .failed, .cancelled:
                    appState.retryLaunchPreparation()
                case .completed:
                    appState.activeLaunchPreparation = nil
                case .preparing, .launching:
                    break
                }
            case .back:
                switch prep.phase {
                case .awaitingConfirmation, .preparing:
                    appState.cancelLaunchPreparation()
                case .failed, .cancelled, .completed:
                    appState.activeLaunchPreparation = nil
                case .launching:
                    break
                }
            default:
                break
            }
            return
        }

        let visible = appState.isCouchModeActive ? appState.couchModeGames : appState.filteredGames

        if appState.isCouchModeActive {
            if let activeDetailID = couchDetailGameID {
                switch command {
                case .moveRight:
                    let all = CouchDetailAction.allCases
                    let next = min(couchDetailAction.rawValue + 1, all.count - 1)
                    couchDetailAction = all[next]
                case .moveLeft:
                    let all = CouchDetailAction.allCases
                    let prev = max(couchDetailAction.rawValue - 1, 0)
                    couchDetailAction = all[prev]
                case .confirm:
                    switch couchDetailAction {
                    case .primary:
                        detailConfirmTrigger += 1
                    case .favorite:
                        Task { await appState.toggleFavorite(gameID: activeDetailID) }
                    case .back:
                        withAnimation(.easeInOut(duration: 0.18)) {
                            couchDetailGameID = nil
                        }
                    }
                case .back:
                    withAnimation(.easeInOut(duration: 0.18)) {
                        couchDetailGameID = nil
                    }
                case .toggleCouchMode:
                    couchDetailGameID = nil
                    withAnimation(.easeInOut(duration: 0.2)) {
                        appState.isCouchModeActive = false
                    }
                default:
                    break
                }
                return
            }

            switch command {
            case .moveRight:
                moveLinearSelection(in: visible, delta: 1)
            case .moveLeft:
                moveLinearSelection(in: visible, delta: -1)
            case .confirm:
                if let focused = Self.resolvedCouchFocus(in: visible, selectedGameID: appState.selectedGameID) {
                    appState.selectedGameID = focused.id
                    couchDetailAction = .primary
                    withAnimation(.easeInOut(duration: 0.18)) {
                        couchDetailGameID = focused.id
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
            couchDetailGameID = nil
            couchDetailAction = .primary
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
        var sections: [SidebarSection] = [.home, .systems, .allGames, .recentlyPlayed, .favorites, .steamLibrary]
        sections.append(contentsOf: appState.discoveredPlatforms.map { .platform($0.system) })
        sections.append(contentsOf: [.achievements, .saveVault, .runtimes])
        guard let idx = sections.firstIndex(of: appState.selectedSection) else { return }
        let next = (idx + delta + sections.count) % sections.count
        appState.selectedSection = sections[next]
        detailGameID = nil
        couchDetailGameID = nil
        appState.selectedGameID = appState.filteredGames.first?.id
    }
}

/// Full-window chrome-free controller-first Couch Mode experience:
/// - Zero desktop traffic lights or sidebar chrome (via `MainWindowRegistrar`)
/// - Vivid hero backdrop + equal-height natural-aspect cover carousel with flat baseline captions
/// - Opening a game stays INSIDE Couch Mode (`couchDetailPanel`) with full controller & keyboard focus across
///   Play/Install, Favorite, and Back to Shelf.
private struct CouchModeOverlayView: View {
    @Bindable var appState: AppState
    @Binding var couchDetailGameID: String?
    @Binding var focusedDetailAction: CouchDetailAction
    let confirmTrigger: Int
    let onExit: () -> Void

    @State private var backdropImage: NSImage?
    @State private var probedAspects: [String: Double] = [:]
    @State private var couchLaunchNote: String?
    @State private var pendingReleaseConfirmGameID: String?

    private let darkAccent = LarTheme.accent(for: .dark)

    var body: some View {
        let visibleGames = appState.couchModeGames
        let detailGame = couchDetailGameID.flatMap { id in appState.games.first { $0.id == id } }
        let focusedGame = detailGame ?? MainWindowView.resolvedCouchFocus(in: visibleGames, selectedGameID: appState.selectedGameID)
        let focusedHeroRecord = focusedGame?.artwork[.hero]
        let focusedHeroPath = focusedHeroRecord.flatMap {
            LocalImageCache.resolveLocalPath(for: $0, cacheRoot: appState.paths.artworkCacheDirectory)
        }
        let focusedHeroTaskID = "\(focusedHeroPath ?? "none")|\(focusedHeroRecord?.updatedAt.timeIntervalSince1970 ?? 0)"
        let focusedPalette = focusedGame.map { CollectorPalette.swatch(for: $0.game.syncID) }

        ZStack {
            // Strictly opaque base layer so zero desktop library chrome can ever bleed through Couch Mode.
            Color(red: 0.05, green: 0.05, blue: 0.08)
                .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.05, blue: 0.08),
                    (focusedPalette?.bottom ?? Color(red: 0.10, green: 0.08, blue: 0.14)).opacity(0.92),
                    Color(red: 0.04, green: 0.04, blue: 0.07),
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
                        .frame(width: geo.size.width, height: geo.size.height * 0.72)
                        .clipped()
                        .opacity(0.50)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0.0),
                                    .init(color: .white.opacity(0.58), location: 0.52),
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
                    colors: [focusedPalette.glow.opacity(0.30), Color.clear],
                    center: .topTrailing,
                    startRadius: 40,
                    endRadius: 680
                )
                .ignoresSafeArea()
            }

            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    LarLockupView(fontSize: 19)
                        .environment(\.colorScheme, .dark)
                    Spacer()
                    Text(detailGame != nil ? "Game Details" : appState.selectedSection.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.38))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
                        )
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
                                    .fill(.white.opacity(0.13))
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                            )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 40)
                .padding(.top, 26)

                Spacer(minLength: 4)

                if let detailGame {
                    couchDetailPanel(for: detailGame)
                } else if let focusedGame {
                    couchCarouselContent(visibleGames: visibleGames, focusedGame: focusedGame)
                } else {
                    ContentUnavailableView(
                        "No Games Here",
                        systemImage: "gamecontroller",
                        description: Text("Switch sections with LB / RB, or exit Couch Mode to add a library folder.")
                    )
                    .environment(\.colorScheme, .dark)
                    .padding(.horizontal, 40)
                }

                Spacer(minLength: 4)

                HStack(spacing: 24) {
                    if detailGame != nil {
                        couchHint("D-Pad / Arrows", label: "Select Action")
                        couchHint("A / Return", label: "Confirm")
                        couchHint("B / Esc", label: "Back to Shelf")
                    } else {
                        couchHint("D-Pad / Arrows", label: "Browse")
                        couchHint("A / Return", label: "Open")
                        couchHint("B / Esc", label: "Exit")
                        couchHint("LB / RB", label: "Section")
                    }
                    Spacer()
                }
                .padding(.horizontal, 40)
                .padding(.bottom, 28)
            }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: couchDetailGameID) { _, _ in
            couchLaunchNote = nil
            pendingReleaseConfirmGameID = nil
        }
        .onChange(of: confirmTrigger) { _, newValue in
            guard newValue > 0, let detailGame else { return }
            triggerCouchPlay(for: detailGame)
        }
        .task(id: focusedHeroTaskID) {
            guard let heroRecord = focusedHeroRecord else {
                backdropImage = nil
                return
            }
            let img = await LocalImageCache.shared.loadArtworkThumbnail(
                for: heroRecord,
                cacheRoot: appState.paths.artworkCacheDirectory,
                maxPixelSize: 1600,
                versionToken: focusedHeroTaskID
            )
            guard !Task.isCancelled else { return }
            backdropImage = img
        }
        .task(id: visibleGames.map { "\($0.id)=\(($0.artwork[.cover] ?? $0.artwork[.icon])?.updatedAt.timeIntervalSince1970 ?? 0)" }.joined(separator: ",")) {
            var updates: [String: Double] = [:]
            for item in visibleGames {
                guard let record = item.artwork[.cover] ?? item.artwork[.icon],
                      record.width == nil || record.height == nil,
                      let path = LocalImageCache.resolveLocalPath(for: record, cacheRoot: appState.paths.artworkCacheDirectory)
                else { continue }
                if let ratio = await LocalImageCache.shared.probeAspectRatioAsync(atPath: path) {
                    guard !Task.isCancelled else { return }
                    updates[item.id] = ratio
                }
            }
            if !updates.isEmpty {
                probedAspects.merge(updates) { _, new in new }
            }
        }
        .onAppear {
            if let resolved = MainWindowView.resolvedCouchFocus(in: visibleGames, selectedGameID: appState.selectedGameID) {
                appState.selectedGameID = resolved.id
            }
        }
    }

    private func triggerCouchPlay(for game: LibraryGame) {
        guard appState.installingGameID != game.id else { return }
        if let active = appState.activeSession(for: game.id) {
            Task {
                if active.status == .launching {
                    if active.uiDismissedLaunchBanner {
                        if pendingReleaseConfirmGameID == game.id {
                            pendingReleaseConfirmGameID = nil
                            await appState.cancelLaunch(game.id, confirmAbort: true)
                            couchLaunchNote = "Saves unlocked."
                        } else {
                            pendingReleaseConfirmGameID = game.id
                            couchLaunchNote = "If the game didn't start, press again to unlock saves."
                        }
                    } else {
                        await appState.cancelLaunch(game.id, confirmAbort: false)
                        couchLaunchNote = "Waiting for the game to start. Saves stay protected until it closes."
                    }
                } else {
                    await appState.stopGame(game.id)
                    couchLaunchNote = "Stopping \(game.game.title)…"
                }
            }
            return
        }
        Task {
            if let note = await appState.launchGame(game) {
                couchLaunchNote = note
            } else {
                couchLaunchNote = nil
            }
        }
    }

    @ViewBuilder
    private func couchCarouselContent(visibleGames: [LibraryGame], focusedGame: LibraryGame) -> some View {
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
                .font(.system(size: 42, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)

            HStack(spacing: 12) {
                Text(AppState.formatPlaytime(seconds: focusedGame.combinedPlaytimeSeconds))
                if let active = appState.activeSession(for: focusedGame.id) {
                    Text("·")
                    Text(active.status == .running ? "Playing" : "Starting…")
                } else if focusedGame.isInstalled {
                    Text("·")
                    Text("Ready to Play")
                }
            }
            .font(.callout)
            .foregroundStyle(.white.opacity(0.76))

            HStack(spacing: 12) {
                Button {
                    focusedDetailAction = .primary
                    withAnimation(.easeInOut(duration: 0.18)) {
                        couchDetailGameID = focusedGame.id
                    }
                } label: {
                    Label("Open Details", systemImage: "arrow.up.right.square")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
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
                            focusedDetailAction = .primary
                            withAnimation(.easeInOut(duration: 0.18)) {
                                couchDetailGameID = item.id
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 9) {
                                GameCoverArtworkView(
                                    libraryGame: item,
                                    width: cardWidth,
                                    height: rowHeight,
                                    isSelected: isFocused,
                                    cacheRoot: appState.paths.artworkCacheDirectory
                                )

                                // Uniform height & TV-legible size keep every card on a razor-flat horizontal baseline!
                                Text(verbatim: item.game.title)
                                    .font(.system(size: 13.5, weight: isFocused ? .semibold : .medium))
                                    .foregroundStyle(isFocused ? .white : .white.opacity(0.74))
                                    .larSingleLine()
                                    .frame(width: cardWidth, height: 20, alignment: .leading)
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
    }

    private func couchDetailPanel(for game: LibraryGame) -> some View {
        let aspect = couchAspect(for: game)
        let cardHeight: CGFloat = 276
        let cardWidth = max(150, floor(cardHeight * aspect))

        return HStack(alignment: .center, spacing: 34) {
            GameCoverArtworkView(
                libraryGame: game,
                width: cardWidth,
                height: cardHeight,
                isSelected: false,
                cacheRoot: appState.paths.artworkCacheDirectory
            )

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    PlatformGlyphView(system: game.game.platformSystem, size: 16, color: darkAccent)
                    Text(game.game.platformSystem.displayName)
                        .font(.headline)
                        .foregroundStyle(darkAccent)
                }

                Text(game.game.title)
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                HStack(spacing: 14) {
                    Text(AppState.formatPlaytime(seconds: game.combinedPlaytimeSeconds))
                    if let last = game.lastPlayedAt {
                        Text("·")
                        Text("Last played \(last.formatted(date: .abbreviated, time: .omitted))")
                    }
                    Text("·")
                    Text(appState.effectiveDisplayPolicy(for: game).title)
                }
                .font(.callout)
                .foregroundStyle(.white.opacity(0.76))

                if let couchLaunchNote {
                    Text(couchLaunchNote)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.10)))
                }

                HStack(spacing: 12) {
                    let activeSession = appState.activeSession(for: game.id)
                    couchActionButton(
                        action: .primary,
                        isPrimaryStyle: true,
                        onTap: {
                            focusedDetailAction = .primary
                            triggerCouchPlay(for: game)
                        }
                    ) {
                        if let activeSession {
                            if activeSession.status == .launching {
                                if activeSession.uiDismissedLaunchBanner {
                                    Label(
                                        pendingReleaseConfirmGameID == game.id ? "Confirm Unlock" : "Unlock Saves",
                                        systemImage: "lock.open"
                                    )
                                    .font(.headline)
                                } else {
                                    Label("Launching…", systemImage: "hourglass")
                                        .font(.headline)
                                }
                            } else {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.headline)
                            }
                        } else if appState.installingGameID == game.id {
                            Label("Installing…", systemImage: "arrow.down.circle")
                                .font(.headline)
                        } else {
                            Label(
                                game.isInstalled ? "Play" : "Install",
                                systemImage: game.isInstalled ? "play.fill" : "arrow.down.circle"
                            )
                            .font(.headline)
                        }
                    }

                    couchActionButton(
                        action: .favorite,
                        isPrimaryStyle: false,
                        onTap: {
                            focusedDetailAction = .favorite
                            Task { await appState.toggleFavorite(gameID: game.id) }
                        }
                    ) {
                        HStack(spacing: 7) {
                            Image(systemName: game.game.isFavorite ? "star.fill" : "star")
                                .foregroundStyle(game.game.isFavorite ? Color.yellow : Color.white)
                            Text(game.game.isFavorite ? "Favorited" : "Favorite")
                        }
                        .font(.callout.weight(.semibold))
                    }

                    couchActionButton(
                        action: .back,
                        isPrimaryStyle: false,
                        onTap: {
                            focusedDetailAction = .back
                            withAnimation(.easeInOut(duration: 0.18)) {
                                couchDetailGameID = nil
                            }
                        }
                    ) {
                        Label("Back to Shelf", systemImage: "chevron.left")
                            .font(.callout.weight(.semibold))
                    }
                }
                .padding(.top, 6)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
    }

    private func couchActionButton<LabelContent: View>(
        action: CouchDetailAction,
        isPrimaryStyle: Bool,
        onTap: @escaping () -> Void,
        @ViewBuilder label: () -> LabelContent
    ) -> some View {
        let isFocused = focusedDetailAction == action
        return Button(action: onTap) {
            label()
                .foregroundStyle(.white)
                .padding(.horizontal, isPrimaryStyle ? 28 : 18)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isPrimaryStyle ? LarTheme.brandFill : Color.white.opacity(isFocused ? 0.22 : 0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isFocused ? Color.white : Color.white.opacity(isPrimaryStyle ? 0.24 : 0.16),
                            lineWidth: isFocused ? 2.2 : 0.75
                        )
                )
                .shadow(
                    color: isFocused
                        ? (isPrimaryStyle ? LarTheme.brandFill.opacity(0.65) : Color.white.opacity(0.28))
                        : Color.clear,
                    radius: isFocused ? 14 : 0,
                    y: isFocused ? 4 : 0
                )
                .scaleEffect(isFocused ? 1.03 : 1.0)
                .animation(.easeOut(duration: 0.14), value: isFocused)
        }
        .buttonStyle(.plain)
    }

    private func couchAspect(for item: LibraryGame) -> CGFloat {
        if let record = item.artwork[.cover] ?? item.artwork[.icon],
           let path = LocalImageCache.resolveLocalPath(for: record, cacheRoot: appState.paths.artworkCacheDirectory) {
            if let w = record.width, let h = record.height, w > 0, h > 0 {
                return CGFloat(min(max(Double(w) / Double(h), 0.58), 2.15))
            }
            if let probed = probedAspects[item.id] {
                return CGFloat(min(max(probed, 0.58), 2.15))
            }
            if let cached = LocalImageCache.shared.cachedAspectRatio(atPath: path) {
                return CGFloat(min(max(cached, 0.58), 2.15))
            }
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

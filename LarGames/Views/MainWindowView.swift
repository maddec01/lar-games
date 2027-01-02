import AppKit
import LarGamesCore
import SwiftUI

/// Gives the main window to the controller, whose input only it takes, clears its chrome for Couch Mode, and keeps the
/// bar's glass dark over a page that is dark in every appearance, which SwiftUI's own setting leaves light.
private struct MainWindowRegistrar: NSViewRepresentable {
    let isCouchModeActive: Bool
    let isOverDarkPage: Bool
    let onWindow: @MainActor (NSWindow) -> Void

    final class RegistrarView: NSView {
        var onMove: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onMove?(window) }
        }
    }

    func makeNSView(context: Context) -> RegistrarView {
        let view = RegistrarView()
        view.onMove = { window in
            onWindow(window)
            applyChrome(to: window)
        }
        return view
    }

    func updateNSView(_ view: RegistrarView, context: Context) {
        if let window = view.window { applyChrome(to: window) }
    }

    private func applyChrome(to window: NSWindow) {
        for button: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = isCouchModeActive
        }
        let bar = window.standardWindowButton(.closeButton)?.superview?.superview
        bar?.appearance = isOverDarkPage ? NSAppearance(named: .darkAqua) : nil
    }
}

extension FocusedValues {
    /// Set while the main window is in front, for the menu's commands that act on its pages.
    @Entry var isMainWindow: Bool?
}

/// Takes the keyboard for what is laid over the pages, Couch Mode or a starting game. An AppKit responder, as SwiftUI's focus doesn't reliably leave the sidebar's list
/// for a view laid over it. It takes the keyboard back from a button clicked or a sheet closed in the meantime.
private struct WindowKeyboard: NSViewRepresentable {
    /// False while the view fades out, when the keyboard is the window's again.
    let isActive: @MainActor () -> Bool
    let onCommand: @MainActor (GamepadCommand) -> Void

    final class KeyView: NSView {
        let isActive: () -> Bool
        var onCommand: (GamepadCommand) -> Void

        init(isActive: @escaping () -> Bool, onCommand: @escaping (GamepadCommand) -> Void) {
            self.isActive = isActive
            self.onCommand = onCommand
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            window.makeFirstResponder(self)
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidUpdate), name: NSWindow.didUpdateNotification, object: window
            )
        }

        @objc private func windowDidUpdate() {
            guard let window, window.attachedSheet == nil, window.firstResponder !== self, isActive() else { return }
            window.makeFirstResponder(self)
        }

        override func keyDown(with event: NSEvent) {
            guard let command = GamepadCommand(couchKey: event) else { return super.keyDown(with: event) }
            if !event.isARepeat || command.repeats { onCommand(command) }
        }
    }

    func makeNSView(context: Context) -> KeyView { KeyView(isActive: isActive, onCommand: onCommand) }
    func updateNSView(_ view: KeyView, context: Context) { view.onCommand = onCommand }
}

/// What has the keyboard in the window.
enum WindowFocus: Hashable {
    case sidebar
    case page
}

struct MainWindowView: View {
    @Bindable var appState: AppState
    @Bindable var gamepad: GamepadNavigator

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var navigator = GridNavigator()
    @State private var couch = CouchModel()
    @State private var couchFullScreen = CouchFullScreen()
    @State private var achievementFilters = AchievementsView.Filters()
    /// Counts presses of Return or A on a game's page, each of which presses its main action.
    @State private var confirmations = 0
    @FocusState private var focus: WindowFocus?

    /// Whether the page only says that there are no games, where the others still have something to scroll.
    private var showsEmptyLibrary: Bool {
        guard appState.library.all.isEmpty else { return false }
        return switch appState.selectedSection {
        case .systems, .runtimes, .achievements: false
        default: true
        }
    }

    /// A starting game takes over the window, whatever page it was started from.
    private var isStartingGame: Bool { appState.presentation.launchScreen.isInMainWindow }
    /// Something laid over the split view has the window to itself.
    private var isCovered: Bool { appState.isCouchModeActive || isStartingGame }

    private var openGame: LibraryGame? { appState.openGameID.flatMap(appState.game(id:)) }

    var body: some View {
        // The split view stays mounted under Couch Mode, so leaving it returns to the same page.
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(appState: appState, columnVisibility: $columnVisibility, focus: $focus)
        } detail: {
            page
                .safeAreaInset(edge: .top, spacing: 0) { errorNotice }
                .navigationTitle(openGame?.game.title ?? appState.selectedSection.title)
                .navigationSubtitle(subtitle)
                .toolbar { pageToolbar }
                // A game's page is named by its hero and Couch Mode has no title bar; the window keeps the name.
                .toolbar(removing: openGame != nil || isCovered ? .title : nil)
                .toolbarVisibility(isCovered ? .hidden : .visible, for: .windowToolbar)
        }
        .disabled(isCovered)
        .accessibilityHidden(isCovered)
        .overlay {
            if appState.isCouchModeActive {
                CouchModeView(appState: appState, gamepad: gamepad, model: couch, onExit: leaveCouchMode)
                    .ignoresSafeArea()
                    .background(WindowKeyboard(isActive: { appState.isCouchModeActive }) { handle($0) })
                    .transition(.opacity)
                    .accessibilityHidden(isStartingGame)
            }
        }
        .overlay {
            if isStartingGame {
                GameLaunchScreen(model: appState.presentation.launchScreen)
                    .background {
                        // Couch Mode has the keyboard already and hands its commands on.
                        if !appState.isCouchModeActive { WindowKeyboard(isActive: { isStartingGame }) { handle($0) } }
                    }
                    .transition(.opacity)
            }
        }
        .larTransparentTitleBar(
            isClear: openGame != nil || isCovered || showsEmptyLibrary
        )
        .defaultFocus($focus, .sidebar)
        .onKeyPress(phases: [.down, .repeat]) { press in
            guard !appState.isCouchModeActive, let command = GamepadCommand(windowKey: press) else { return .ignored }
            guard press.phase == .down || command.repeats else { return .handled }
            return handle(command) ? .handled : .ignored
        }
        .onChange(of: appState.openGameID) { _, id in
            if !appState.isCouchModeActive { focus = id == nil && !showsGrid ? .sidebar : .page }
        }
        .onChange(of: isStartingGame) { _, isStarting in
            if !isStarting, !appState.isCouchModeActive { focus = openGame != nil || showsGrid ? .page : .sidebar }
        }
        .onChange(of: appState.selectedSection) { achievementFilters = .init() }
        .onChange(of: appState.isCouchModeActive) { _, isActive in
            couchFullScreen.couchModeChanged(
                isActive: isActive,
                entersFullScreen: appState.presentationSettings.couchModeEntersFullScreen,
                window: gamepad.mainWindow
            )
            if isActive {
                couch.enter(appState: appState)
            } else {
                focus = appState.openGameID == nil ? .sidebar : .page
            }
        }
        .background(
            MainWindowRegistrar(isCouchModeActive: appState.isCouchModeActive, isOverDarkPage: openGame != nil || isStartingGame) {
                gamepad.mainWindow = $0
                appState.presentation.mainWindow = $0
            }
        )
        .modifier(MainWindowSheets(appState: appState))
        .environment(\.consoleArtPackPath, appState.customConsoleArtFolderPath)
        .focusedSceneValue(\.isMainWindow, true)
        .task {
            gamepad.onCommand = { handle($0) }
            gamepad.allowsAttachedSheet = { appState.visibleLaunchPreparation != nil }
            if appState.hasCompletedOnboarding, appState.presentationSettings.startsInCouchMode {
                appState.isCouchModeActive = true
            } else if appState.isCouchModeActive {
                couch.enter(appState: appState)
            }
            await appState.bootstrap()
        }
        .onDisappear {
            gamepad.onCommand = nil
            gamepad.allowsAttachedSheet = nil
        }
    }

    // MARK: - Page

    @ViewBuilder
    private var page: some View {
        if let openGame {
            GameDetailView(appState: appState, libraryGame: openGame, confirmations: confirmations)
                .id(openGame.id)
                .focusable()
                .focusEffectDisabled()
                .focused($focus, equals: .page)
        } else {
            switch appState.selectedSection {
            case .search:
                SearchView(appState: appState, navigator: navigator, focus: $focus)
            case .home:
                HomeOverviewView(appState: appState)
            case .systems:
                SystemsOverviewView(appState: appState)
            case .allGames, .recentlyPlayed, .favorites, .steamLibrary, .platform:
                LibraryGridView(appState: appState, navigator: navigator)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($focus, equals: .page)
            case .achievements:
                AchievementsView(appState: appState, filters: $achievementFilters) { appState.open($0) }
            case .saveVault:
                SaveVaultView(appState: appState)
            case .runtimes:
                RuntimesView(appState: appState)
            }
        }
    }

    private var subtitle: String {
        guard openGame == nil else { return "" }
        switch appState.selectedSection {
        case .allGames, .recentlyPlayed, .favorites, .steamLibrary, .platform:
            let count = appState.filteredGames.count
            return count == 1 ? "1 game" : "\(count) games"
        default:
            return ""
        }
    }

    @ToolbarContentBuilder
    private var pageToolbar: some ToolbarContent {
        if !appState.isCouchModeActive, openGame != nil {
            ToolbarItem(placement: .navigation) {
                Button("Back", systemImage: "chevron.backward") { appState.openGameID = nil }
                    .help("Back to \(appState.selectedSection.title)")
            }
        }
    }

    @ViewBuilder
    private var errorNotice: some View {
        // A failed install's reason is on its game's own page already.
        if let message = appState.errorMessage,
           message != appState.openGameID.flatMap({ appState.installStatusBannerByGameID[$0] }) {
            LarNotice(.critical, message) {
                Button("Dismiss") { appState.dismissError() }
            }
            .background(.regularMaterial, in: .rect(cornerRadius: LarMetrics.controlCornerRadius))
            .padding(.horizontal, LarSpacing.page)
            .padding(.vertical, LarSpacing.related)
        }
    }

    // MARK: - Commands

    private func leaveCouchMode() {
        withAnimation(LarMotion.panel) { appState.isCouchModeActive = false }
    }

    @discardableResult
    private func handle(_ command: GamepadCommand) -> Bool {
        if isStartingGame {
            if command == .back { appState.presentation.dismissStage() }
            return true
        }
        if let preparation = appState.visibleLaunchPreparation {
            switch command {
            case .moveUp, .moveDown:
                let options = preparation.availableEmulators
                if options.count > 1,
                   preparation.phase == .awaitingConfirmation || preparation.phase.isFailed || preparation.phase == .cancelled {
                    let currentIdx = options.firstIndex { $0.suggestion.runnerID == preparation.selectedRunnerID } ?? 0
                    let nextIdx = (currentIdx + (command == .moveDown ? 1 : -1) + options.count) % options.count
                    appState.selectLaunchPreparationEmulator(options[nextIdx].suggestion.runnerID)
                }
            case .confirm:
                if preparation.confirmTitle != nil { appState.confirmLaunchPreparation() }
            case .back:
                if preparation.cancelTitle != nil { appState.cancelLaunchPreparation() }
            default:
                break
            }
            return true
        }
        if appState.isCouchModeActive {
            if command == .toggleCouchMode || couch.handle(command, appState: appState) == .exit { leaveCouchMode() }
            return true
        }
        switch command {
        case .moveUp, .moveDown, .moveLeft, .moveRight:
            guard openGame == nil, !navigator.rows.isEmpty, showsGrid else { return false }
            appState.selectedGameID = AdaptiveShelfPacker.moveSelection(
                from: appState.selectedGameID, in: navigator.rows, direction: command
            )
            if focus != .page { focus = .page }
        case .confirm:
            if openGame != nil {
                confirmations += 1
            } else if let game = selectedInGrid {
                appState.open(game)
            } else {
                return false
            }
        case .back:
            guard openGame != nil else { return false }
            appState.openGameID = nil
        case .play:
            if openGame != nil {
                confirmations += 1
            } else if let game = selectedInGrid {
                Task { await appState.play(game) }
            } else {
                return false
            }
        case .favorite:
            guard let game = openGame ?? selectedInGrid else { return false }
            Task { await appState.toggleFavorite(gameID: game.id) }
        case .previousSection: cycleSection(by: -1)
        case .nextSection: cycleSection(by: 1)
        case .toggleCouchMode: appState.enterCouchMode()
        }
        return true
    }

    /// The selected game, while the page lists it: a filter or another page may have left it behind.
    private var selectedInGrid: LibraryGame? {
        guard showsGrid, let id = appState.selectedGameID else { return nil }
        return appState.filteredGames.first { $0.id == id }
    }

    private var showsGrid: Bool {
        switch appState.selectedSection {
        case .allGames, .recentlyPlayed, .favorites, .steamLibrary, .platform: true
        case .search: !appState.filteredGames.isEmpty
        default: false
        }
    }

    private func cycleSection(by offset: Int) {
        let sections = appState.sidebarSections
        // Search isn't among them: from there it's on to the first or back to the last.
        let index = sections.firstIndex(of: appState.selectedSection) ?? (offset > 0 ? -1 : 0)
        appState.open(sections[(index + offset + sections.count) % sections.count])
        appState.selectedGameID = appState.filteredGames.first?.id
    }
}

extension AppState {
    func enterCouchMode() {
        withAnimation(LarMotion.panel) { isCouchModeActive = true }
    }
}

/// Opens Couch Mode, last in every page's toolbar.
struct CouchModeToolbarItem: ToolbarContent {
    let appState: AppState

    var body: some ToolbarContent {
        if !appState.isCouchModeActive {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Button("Couch Mode", systemImage: "tv") { appState.enterCouchMode() }
                    .help("Couch Mode (⇧⌘F)")
            }
        }
    }
}

/// The sheets any page of the window can ask for.
private struct MainWindowSheets: ViewModifier {
    @Bindable var appState: AppState

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                appState.presentationSettings.refreshPermission()
            }
            .alert(
                "Let Lar Games arrange game windows?",
                isPresented: Binding(
                    get: { appState.windowControlPromptGame != nil },
                    set: { if !$0 { appState.windowControlPromptGame = nil } }
                ),
                presenting: appState.windowControlPromptGame
            ) { game in
                Button("Continue") { appState.answerWindowControlPrompt(for: game, allow: true) }
                Button("Not Now", role: .cancel) { appState.answerWindowControlPrompt(for: game, allow: false) }
            } message: { _ in
                Text("This is how every game opens in your display mode. macOS asks you to allow Lar Games under Accessibility, then press Play again. You can change this in Settings → Display.")
            }
            .sheet(item: $appState.artworkPickerGame) { game in
                ChangeArtworkSheet(appState: appState, libraryGame: game)
            }
            .sheet(item: $appState.ambiguousExecutablePrompt) { prompt in
                ExecutablePickerSheet(
                    prompt: prompt,
                    onSelect: { path in
                        Task { await appState.confirmAmbiguousExecutable(prompt: prompt, chosenPath: path) }
                    },
                    onCancel: { appState.ambiguousExecutablePrompt = nil }
                )
            }
            .sheet(item: $appState.activeInstallSheet) { context in
                InstallProgressSheet(appState: appState, context: context) { appState.activeInstallSheet = nil }
            }
            .sheet(item: Binding(
                get: { appState.isCouchModeActive ? nil : appState.visibleLaunchPreparation },
                set: { if $0 == nil, !appState.isCouchModeActive { appState.cancelLaunchPreparation() } }
            )) { preparation in
                GameLaunchPreparationView(appState: appState, preparation: preparation)
                    .interactiveDismissDisabled(preparation.phase == .launching)
            }
            .sheet(isPresented: $appState.showingSteamSignInSheet) {
                SteamQRSignInSheet(appState: appState) { appState.showingSteamSignInSheet = false }
            }
            .sheet(isPresented: $appState.showingSetupAssistant) {
                SetupAssistantSheet(appState: appState) { appState.showingSetupAssistant = false }
            }
    }
}

private extension GamepadCommand {
    /// What a key does on the window's pages; letters stay free for type-to-select in the sidebar.
    init?(windowKey press: KeyPress) {
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return nil }
        switch press.key {
        case .upArrow: self = .moveUp
        case .downArrow: self = .moveDown
        case .leftArrow: self = .moveLeft
        case .rightArrow: self = .moveRight
        case .return: self = .confirm
        case .escape: self = .back
        default: return nil
        }
    }

    /// Couch Mode also takes Space to play, F for favorites, and Tab or the brackets to change tabs.
    init?(couchKey event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return nil }
        switch event.specialKey {
        case .upArrow?: self = .moveUp
        case .downArrow?: self = .moveDown
        case .leftArrow?: self = .moveLeft
        case .rightArrow?: self = .moveRight
        case .carriageReturn?, .enter?: self = .confirm
        case .tab?: self = .nextSection
        case .backTab?: self = .previousSection
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "\u{1b}": self = .back
            case " ": self = .play
            case "f": self = .favorite
            case "[": self = .previousSection
            case "]": self = .nextSection
            default: return nil
            }
        }
    }
}

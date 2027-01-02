import AppKit
import LarGamesCore

/// Runs the on-screen side of a play session: shows the launch screen while a game starts, brings its window to
/// the chosen display mode, and returns to Lar Games when it ends.
///
/// The window server is sampled only in short, bounded bursts: while a game is starting, and briefly after
/// macOS reports a change. Nothing runs while a game is being played or while Lar Games is idle.
@MainActor
final class GamePresentationController {
    private struct Session {
        var identity: GameProcessIdentity
        let policy: DisplayPolicy
        let screen: NSScreen
        let opensThroughSteam: Bool
        let steamHadWindows: Bool
        let startedAt: ContinuousClock.Instant
        var usesStage: Bool
        var processIDs: Set<Int32> = []
        /// Processes already checked and found unrelated.
        var unrelatedIDs: Set<Int32> = []
        var settledWindows: Set<Int> = []
        var windowPID: Int32?
        var observers: [Int32: GameWindowObserver] = [:]
        var watch: Task<Void, Never>?
        /// Something changed while a burst was running, so look again once it finishes.
        var needsRecheck = false
        var shouldReturn = false
        /// A game window or a message box, however briefly.
        var showedWindow = false
    }

    /// A message box brought in front of the Stage, and how the Stage looked before.
    private struct StageDialog {
        let window: Int
        let wasBlank: Bool
    }

    private enum Preparation { case none, showing, dismissed }

    private enum Timing {
        static let sample = Duration.milliseconds(200)
        static let minimumCover = Duration.milliseconds(700)
        static let placeholderLimit = Duration.milliseconds(1500)
        static let dialogDelay = Duration.milliseconds(2500)
        static let hint = Duration.seconds(20)
        static let steamHint = Duration.seconds(35)
        static let launchLimit = Duration.seconds(180)
        static let recheckLimit = Duration.seconds(5)
        static let followUp = Duration.seconds(6)
        static let followUpInterval = Duration.seconds(1)
        static let spaceClosing = Duration.milliseconds(900)
        static let gapLimit = Duration.seconds(8)
        static let maximumAttempts = 3
    }

    static let steamBundleID = "com.valvesoftware.steam"

    private let settings: PresentationSettings
    private let menuBarPreference: FullscreenMenuBarPreference
    private let stage = GameStage()
    private let clock = ContinuousClock()
    private var sessions: [String: Session] = [:]
    private var stageOwner: String?
    private var stageDialog: StageDialog?
    /// The launch screen before there is a session to own it.
    private var preparation = Preparation.none
    private var workspaceTokens: [NSObjectProtocol] = []
    private var frontPID: Int32?
    private var previousFrontPID: Int32?
    private var frontChangedAt: ContinuousClock.Instant?

    var launchScreen: GameStageModel { stage.model }
    var mainWindow: NSWindow? {
        get { stage.mainWindow }
        set { stage.mainWindow = newValue }
    }

    init(settings: PresentationSettings, menuBarPreference: FullscreenMenuBarPreference = .init()) {
        self.settings = settings
        self.menuBarPreference = menuBarPreference
    }

    // MARK: Session lifecycle

    /// Undoes menu bar changes left by a crash. Games still running keep theirs until they end.
    func recover(liveSessionIDs: Set<String>) {
        menuBarPreference.restoreAbandoned(liveSessionIDs: liveSessionIDs)
    }

    /// Shows the launch screen as soon as Play is pressed, while the launch is still being prepared.
    func prepare(game: LibraryGame, cacheRoot: URL) {
        guard settings.seamlessLaunch, sessions.isEmpty, stageOwner == nil else { return }
        let model = stage.model
        model.prepare(game: game, cacheRoot: cacheRoot)
        model.status = "Starting…"
        model.showsSteamButton = false
        model.onDismiss = { [weak self] in
            self?.preparation = .dismissed
            self?.stage.reveal()
        }
        preparation = .showing
        stage.cover(screen: mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0], takeFocus: true)
    }

    /// Takes the launch screen away again if `begin` never followed.
    func endPreparing() {
        if preparation == .showing { stage.reveal() }
        preparation = .none
    }

    /// Call immediately before the game is launched.
    func begin(plan: LaunchPlan, game: LibraryGame, cacheRoot: URL) {
        // Leaving the launch screen during preparation stands.
        let usesStage = settings.seamlessLaunch && preparation != .dismissed
        preparation = .none
        settings.refreshPermission()
        installWorkspaceObservers()
        let policy = plan.requestedDisplayPolicy
        let opensThroughSteam: Bool = if case let .openURL(url) = plan.action { url.scheme == "steam" } else { false }
        let steamPIDs = Set(Self.steamApplications().map(\.processIdentifier))
        sessions[plan.sessionID] = Session(
            identity: GameProcessIdentity(plan: plan),
            policy: policy,
            screen: mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens[0],
            opensThroughSteam: opensThroughSteam,
            steamHadWindows: OnScreenWindow.current().contains { $0.isGameSized && steamPIDs.contains($0.pid) },
            startedAt: clock.now,
            usesStage: usesStage
        )
        // Without window control, games enter fullscreen on their own terms and keep their usual menu bar.
        if settings.canControlWindows,
           let visible = FullscreenMenuBarPreference.menuBarVisible(for: policy),
           let domain = FullscreenMenuBarPreference.domain(for: plan) {
            menuBarPreference.begin(sessionID: plan.sessionID, domain: domain, menuBarVisible: visible)
        }
        if usesStage, let screen = sessions[plan.sessionID]?.screen {
            stageOwner = plan.sessionID
            stageDialog = nil
            let model = stage.model
            model.prepare(game: game, cacheRoot: cacheRoot)
            model.status = opensThroughSteam && steamPIDs.isEmpty ? "Starting Steam…" : "Starting…"
            model.showsSteamButton = opensThroughSteam
            model.onDismiss = { [weak self] in self?.dismissStage() }
            model.onShowSteam = { [weak self] in self?.showSteam() }
            stage.cover(screen: screen, takeFocus: true)
        }
    }

    func launched(sessionID: String) {
        startWatching(sessionID, limit: Timing.launchLimit)
    }

    func launchFailed(sessionID: String) {
        finish(sessionID)
    }

    func update(activeSessions: [ActiveSessionState]) {
        for state in activeSessions where state.pid != nil {
            sessions[state.sessionID]?.identity.trackedPID = state.pid
        }
    }

    /// Returns `false` when the game ended without ever showing a window or a message.
    @discardableResult
    func ended(sessionID: String) -> Bool {
        guard let session = sessions[sessionID] else {
            // A session reattached after a restart still owns its menu bar change.
            menuBarPreference.end(sessionID: sessionID)
            return true
        }
        let showedWindow = session.showedWindow
        let shouldReturn = settings.seamlessLaunch
            && (session.shouldReturn || stageOwner == sessionID && stage.mode == .covering || wasInFront(session))
        // A fullscreen library is on its own Space. Black covers the way back to it.
        let covers = session.usesStage && session.policy != .desktopWindow && !stage.fitsInMainWindow
        finish(sessionID, keepingStage: shouldReturn && covers)
        guard shouldReturn else { return showedWindow }
        if covers {
            stage.model.isBlank = true
            stage.cover(screen: session.screen, takeFocus: false)
        }
        Task { await returnToLibrary(underCover: covers) }
        return showedWindow
    }

    private func returnToLibrary(underCover: Bool) async {
        // macOS is still closing the fullscreen game's Space. Turning to a library on a Space of its own meanwhile
        // would strand its window on the desktop.
        if underCover { try? await Task.sleep(for: Timing.spaceClosing) }
        // Another game may have been started by now.
        guard sessions.isEmpty || !underCover else { return }
        NSApp.activate()
        mainWindow?.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(200))
        // macOS may decline the first request. Controllers only work while Lar Games is active.
        if !NSApp.isActive, settings.canControlWindows {
            await GameWindowAccess.bringToFront(pid: ProcessInfo.processInfo.processIdentifier)
        }
        guard underCover else { return }
        for attempt in 1...15 {
            guard let mainWindow, !mainWindow.isOnActiveSpace else { break }
            try? await Task.sleep(for: .milliseconds(150))
            guard attempt % 5 == 0, !mainWindow.isOnActiveSpace else { continue }
            if OnScreenWindow.current().contains(where: { $0.number == mainWindow.windowNumber }) {
                await restoreFullScreen(of: mainWindow)
                break
            }
            mainWindow.makeKeyAndOrderFront(nil)
        }
        try? await Task.sleep(for: .milliseconds(350))
        guard stageOwner == nil, preparation == .none else { return }
        stage.reveal()
    }

    /// When one fullscreen app closes straight into another, macOS can leave the second one's window on the desktop
    /// while still calling it fullscreen. Leaving and entering fullscreen again puts it back on a Space of its own.
    private func restoreFullScreen(of window: NSWindow) async {
        for entering in [false, true] {
            guard window.styleMask.contains(.fullScreen) != entering else { continue }
            window.toggleFullScreen(nil)
            for _ in 0..<15 where window.styleMask.contains(.fullScreen) != entering {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // The style changes before the animation ends, and another change is ignored until then.
            try? await Task.sleep(for: .milliseconds(700))
        }
    }

    private func finish(_ sessionID: String, keepingStage: Bool = false) {
        menuBarPreference.end(sessionID: sessionID)
        guard let session = sessions.removeValue(forKey: sessionID) else { return }
        session.watch?.cancel()
        session.observers.values.forEach { $0.invalidate() }
        if stageOwner == sessionID {
            stageOwner = nil
            stageDialog = nil
            if !keepingStage { stage.reveal() }
        }
        if sessions.isEmpty { removeWorkspaceObservers() }
    }

    // MARK: Watching for the game's window

    private func startWatching(_ sessionID: String, limit: Duration) {
        guard sessions[sessionID] != nil else { return }
        sessions[sessionID]?.watch?.cancel()
        sessions[sessionID]?.needsRecheck = false
        sessions[sessionID]?.watch = Task { [weak self] in
            await self?.watch(sessionID, limit: limit)
            guard !Task.isCancelled, let self, self.sessions[sessionID] != nil else { return }
            self.sessions[sessionID]?.watch = nil
            if self.sessions[sessionID]?.needsRecheck == true { self.recheck(sessionID) }
        }
    }

    private func watch(_ sessionID: String, limit: Duration) async {
        var deadline = clock.now + limit
        var candidate: OnScreenWindow?
        var firstSeen: [Int: ContinuousClock.Instant] = [:]
        var hiddenSamples = 0
        var dialog: (window: OnScreenWindow, since: ContinuousClock.Instant)?
        var nextFollowUp: ContinuousClock.Instant?
        while !Task.isCancelled, let session = sessions[sessionID] {
            let window = gameWindow(for: sessionID)
            if window != nil { sessions[sessionID]?.showedWindow = true }
            let message = window == nil ? dialogWindow(for: sessionID) : nil
            if message?.number != dialog?.window.number { dialog = message.map { ($0, clock.now) } }
            if stageDialog != nil, stageDialog?.window != message?.number { coverAfterDialog(sessionID) }
            if let window, !session.settledWindows.contains(window.number) {
                // Emulators often open a small empty window first and resize it once the game has loaded.
                let since = firstSeen[window.number, default: clock.now]
                firstSeen[window.number] = since
                let mayBePlaceholder = window.isPlaceholderSized && clock.now - since < Timing.placeholderLimit
                // Two equal samples mean the window has stopped changing size.
                if window == candidate, !mayBePlaceholder {
                    await settle(window, sessionID: sessionID)
                    candidate = nil
                    deadline = clock.now + Timing.followUp
                    nextFollowUp = clock.now + Timing.followUpInterval
                    continue
                }
                candidate = window
            } else if let window, let due = nextFollowUp, clock.now >= due {
                // Some games reset their own window once more after the first frames.
                _ = await arrange(window.pid, sessionID: sessionID, attempts: 1)
                nextFollowUp = clock.now + Timing.followUpInterval
            } else if let dialog {
                if clock.now - dialog.since >= Timing.dialogDelay { await show(dialog.window, sessionID: sessionID) }
            } else if window == nil, let pid = session.processIDs.first(where: Self.isRegularApp) {
                // The window may have opened on another Space. Bringing the game forward switches to it.
                hiddenSamples += 1
                if hiddenSamples % 8 == 4 { await activate(pid) }
            }
            if clock.now >= deadline {
                if stageOwner == sessionID, stage.mode == .covering || stageDialog != nil { dismissStage() }
                return
            }
            updateHint(sessionID)
            try? await Task.sleep(for: Timing.sample)
        }
    }

    /// The session's largest on-screen window, preferring one that has not been arranged yet. A small new
    /// window from the same process is a dialog, not the next game window.
    private func gameWindow(for sessionID: String) -> OnScreenWindow? {
        guard var session = sessions[sessionID] else { return nil }
        let windows = OnScreenWindow.current().filter(\.isGameSized)
        let apps = NSWorkspace.shared.runningApplications
        let bundleIDs = Dictionary(apps.map { ($0.processIdentifier, $0.bundleIdentifier) }) { first, _ in first }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for pid in Set(windows.map(\.pid)).union(bundleIDs.keys) where pid != ownPID {
            if session.processIDs.contains(pid) { continue }
            if session.unrelatedIDs.contains(pid), pid != session.identity.trackedPID { continue }
            if session.identity.matches(pid: pid, bundleID: bundleIDs[pid] ?? nil) {
                session.processIDs.insert(pid)
            } else if Self.hasSettledIdentity(pid) {
                session.unrelatedIDs.insert(pid)
            }
        }
        sessions[sessionID] = session
        func area(_ window: OnScreenWindow) -> CGFloat { window.frame.width * window.frame.height }
        let owned = windows.filter { session.processIDs.contains($0.pid) }
        guard let largest = owned.max(by: { area($0) < area($1) }) else { return nil }
        let next = owned.filter {
            !session.settledWindows.contains($0.number)
                && ($0.pid != session.windowPID || area($0) >= area(largest) / 2)
        }
        return next.max { area($0) < area($1) } ?? largest
    }

    /// The session's front message box. Call after `gameWindow(for:)`, which finds the session's processes.
    private func dialogWindow(for sessionID: String) -> OnScreenWindow? {
        guard stageOwner == sessionID, let session = sessions[sessionID] else { return nil }
        return OnScreenWindow.current().first { session.processIDs.contains($0.pid) && !$0.isGameSized }
    }

    /// A message waiting for an answer must not stay hidden, so the Stage moves behind it.
    private func show(_ dialog: OnScreenWindow, sessionID: String) async {
        guard stageOwner == sessionID, stage.mode == .covering, let session = sessions[sessionID] else { return }
        sessions[sessionID]?.showedWindow = true
        await activate(dialog.pid)
        guard !Task.isCancelled, stageOwner == sessionID else { return }
        guard session.policy != .desktopWindow else { return dismissStage() }
        observe(dialog.pid, sessionID: sessionID)
        stageDialog = StageDialog(window: dialog.number, wasBlank: stage.model.isBlank)
        stage.stepBehind(dialog.number, screen: session.screen)
    }

    private func coverAfterDialog(_ sessionID: String) {
        guard let dialog = stageDialog, stageOwner == sessionID, let session = sessions[sessionID] else { return }
        stageDialog = nil
        stage.model.isBlank = dialog.wasBlank
        stage.cover(screen: session.screen, takeFocus: false)
    }

    // MARK: Arranging

    private func settle(_ window: OnScreenWindow, sessionID: String) async {
        guard let policy = sessions[sessionID]?.policy else { return }
        sessions[sessionID]?.windowPID = window.pid
        sessions[sessionID]?.shouldReturn = false
        await activate(window.pid)
        // In Lar Games' window the launch screen only hides a smaller window while it is arranged. A larger one
        // would show around it, so that one takes over right away.
        if stageOwner == sessionID, stage.mode == .covering, !stage.hides(window.frame),
           let screen = sessions[sessionID]?.screen {
            stage.stepBehind(window.number, screen: screen)
        }
        let snapshot = await arrange(window.pid, sessionID: sessionID)
        guard !Task.isCancelled, let session = sessions[sessionID] else { return }

        sessions[sessionID]?.settledWindows.insert(window.number)
        observe(window.pid, sessionID: sessionID)

        let remaining = Timing.minimumCover - (clock.now - session.startedAt)
        if remaining > .zero { try? await Task.sleep(for: remaining) }
        guard !Task.isCancelled else { return }

        if stageOwner == sessionID {
            let display = geometry(of: session.screen)
            let current = snapshot ?? unpermittedSnapshot(window.number, display: display)
            let needsBackdrop = current.map {
                GameWindowPlanner.needsBackdrop(for: policy, window: $0, display: display)
            } ?? false
            stageDialog = nil
            stage.reveal(
                gameWindow: current?.isFullScreen == true ? nil : window.number,
                needsBackdrop: needsBackdrop,
                screen: session.screen
            )
        }
        if session.opensThroughSteam, !session.steamHadWindows, settings.seamlessLaunch {
            Self.steamApplications().forEach { $0.hide() }
        }
    }

    /// Applies the display mode, returning the window's final state or `nil` without permission.
    private func arrange(_ pid: Int32, sessionID: String, attempts: Int = Timing.maximumAttempts) async -> GameWindowSnapshot? {
        guard settings.canControlWindows, let session = sessions[sessionID] else { return nil }
        let display = geometry(of: session.screen)
        var snapshot = await GameWindowAccess.snapshot(pid: pid)
        for _ in 0..<attempts {
            guard !Task.isCancelled else { return snapshot }
            guard let current = snapshot else {
                try? await Task.sleep(for: .milliseconds(300))
                snapshot = await GameWindowAccess.snapshot(pid: pid)
                continue
            }
            let action = GameWindowPlanner.action(for: session.policy, window: current, display: display)
            if action == .leaveAlone { return current }
            if action == .enterFullScreen, !display.fullFrame.contains(CGPoint(x: current.frame.midX, y: current.frame.midY)) {
                // Fullscreen uses whichever display the window is on.
                await GameWindowAccess.perform(.moveTo(display.belowMenuBarFrame.origin), pid: pid)
            }
            await GameWindowAccess.perform(action, pid: pid)
            // Fullscreen animates for about a second.
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return snapshot }
                snapshot = await GameWindowAccess.snapshot(pid: pid)
                if let snapshot,
                   GameWindowPlanner.action(for: session.policy, window: snapshot, display: display) == .leaveAlone {
                    // The window reports fullscreen as soon as the Space starts sliding. Let it finish.
                    if action == .enterFullScreen { try? await Task.sleep(for: .milliseconds(650)) }
                    break
                }
            }
        }
        return snapshot
    }

    /// Best guess from window server geometry alone: a window filling the area below the menu bar is fullscreen.
    private func unpermittedSnapshot(_ windowNumber: Int, display: GameDisplayGeometry) -> GameWindowSnapshot? {
        guard let window = OnScreenWindow.current().first(where: { $0.number == windowNumber }) else { return nil }
        let frame = window.frame
        let area = display.belowMenuBarFrame
        return GameWindowSnapshot(
            frame: frame,
            isFullScreen: abs(frame.width - area.width) <= 2 && abs(frame.height - area.height) <= 2,
            hasTitleBar: true,
            canMove: false,
            canResize: false,
            canFullScreen: false
        )
    }

    private func observe(_ pid: Int32, sessionID: String) {
        guard settings.canControlWindows, sessions[sessionID]?.observers[pid] == nil else { return }
        sessions[sessionID]?.observers[pid] = GameWindowObserver(pid: pid) { [weak self] in
            self?.recheck(sessionID)
        }
    }

    /// Looks briefly for a new window, now or as soon as the current burst finishes.
    private func recheck(_ sessionID: String) {
        guard let session = sessions[sessionID] else { return }
        guard session.watch == nil else {
            sessions[sessionID]?.needsRecheck = true
            return
        }
        startWatching(sessionID, limit: Timing.recheckLimit)
    }

    /// Accessibility and the window server both measure from the top left of the primary display.
    private func geometry(of screen: NSScreen) -> GameDisplayGeometry {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let frame = CGRect(
            x: screen.frame.minX,
            y: primaryHeight - screen.frame.maxY,
            width: screen.frame.width,
            height: screen.frame.height
        )
        return GameDisplayGeometry(fullFrame: frame, menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY)
    }

    /// A process can be listed before it has loaded the program it will run, so young ones are checked again.
    private static func hasSettledIdentity(_ pid: Int32) -> Bool {
        guard let started = DarwinProcessInspector.processStartTime(pid: pid) else { return false }
        return Date().timeIntervalSince1970 - started > 5
    }

    private static func isRegularApp(_ pid: Int32) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
    }

    private func activate(_ pid: Int32) async {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isActive else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
        try? await Task.sleep(for: .milliseconds(150))
        if !app.isActive, settings.canControlWindows {
            await GameWindowAccess.bringToFront(pid: pid)
        }
    }

    // MARK: Stage

    func dismissStage() {
        if preparation == .showing { return stage.model.onDismiss() }
        guard let owner = stageOwner else { return }
        stageOwner = nil
        stageDialog = nil
        sessions[owner]?.usesStage = false
        stage.reveal()
    }

    private func showSteam() {
        dismissStage()
        for app in Self.steamApplications() where app.bundleIdentifier == Self.steamBundleID {
            app.unhide()
            NSApp.yieldActivation(to: app)
            app.activate(from: .current)
        }
    }

    private func updateHint(_ sessionID: String) {
        guard stageOwner == sessionID, stage.mode == .covering,
              let session = sessions[sessionID], stage.model.hint == nil else { return }
        let limit = session.opensThroughSteam ? Timing.steamHint : Timing.hint
        guard clock.now - session.startedAt >= limit else { return }
        stage.model.hint = session.opensThroughSteam
            ? "This is taking longer than usual. Steam may be updating or waiting for you."
            : "This is taking longer than usual."
    }

    private static func steamApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier?.hasPrefix(steamBundleID) == true }
    }

    // MARK: Workspace events

    private func installWorkspaceObservers() {
        guard workspaceTokens.isEmpty else { return }
        frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: NSNotification.Name, _ handler: @escaping @MainActor (Int32, String?) -> Void) {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier, bundleID = app.bundleIdentifier
                MainActor.assumeIsolated { handler(pid, bundleID) }
            })
        }
        observe(NSWorkspace.didActivateApplicationNotification) { [weak self] in self?.appActivated($0, bundleID: $1) }
        observe(NSWorkspace.didLaunchApplicationNotification) { [weak self] pid, _ in self?.appLaunched(pid) }
        observe(NSWorkspace.didTerminateApplicationNotification) { [weak self] pid, _ in self?.appTerminated(pid) }
    }

    private func removeWorkspaceObservers() {
        workspaceTokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceTokens.removeAll()
    }

    private func appActivated(_ pid: Int32, bundleID: String?) {
        if pid != frontPID {
            previousFrontPID = frontPID
            frontPID = pid
            frontChangedAt = clock.now
        }
        if let sessionID = sessions.first(where: { $0.value.processIDs.contains(pid) })?.key {
            // Other windows may have come between the game and its backdrop.
            if stageOwner == sessionID, case let .behind(number) = stage.mode, let session = sessions[sessionID] {
                stage.stepBehind(number, screen: session.screen)
            }
            recheck(sessionID)
            return
        }
        // Another app asking for attention, such as a password prompt, must never stay hidden. The launch screen in
        // Lar Games' window only has to stop floating for that. When the game closes, macOS turns to another app
        // by itself, which isn't a request.
        guard stage.mode == .covering, let owner = stageOwner, let session = sessions[owner],
              pid != ProcessInfo.processInfo.processIdentifier,
              bundleID?.hasPrefix(Self.steamBundleID) != true,
              !session.shouldReturn, !session.identity.matches(pid: pid, bundleID: bundleID)
        else { return }
        if stage.model.isInMainWindow { stage.stopFloating() } else { dismissStage() }
    }

    private func appLaunched(_ pid: Int32) {
        for sessionID in Array(sessions.keys) {
            // Process IDs are reused.
            sessions[sessionID]?.unrelatedIDs.remove(pid)
            recheck(sessionID)
        }
    }

    private func appTerminated(_ pid: Int32) {
        for (sessionID, session) in sessions where session.processIDs.contains(pid) {
            sessions[sessionID]?.processIDs.remove(pid)
            sessions[sessionID]?.observers.removeValue(forKey: pid)?.invalidate()
            guard pid == session.windowPID else { continue }
            let inFront = wasInFront(session)
            sessions[sessionID]?.windowPID = nil
            sessions[sessionID]?.shouldReturn = inFront
            // Cover the moment between a launcher closing and the game opening, or a runtime shutting down.
            guard inFront, session.usesStage, session.policy != .desktopWindow,
                  stageOwner == nil || stageOwner == sessionID else { continue }
            if stage.fitsInMainWindow {
                // The library is already on the way back. A game opened by its launcher is arranged when it appears.
                if stageOwner == sessionID { stage.reveal() }
                stageOwner = nil
            } else {
                stageOwner = sessionID
                stage.model.isBlank = true
                stage.cover(screen: session.screen, takeFocus: false)
            }
            startWatching(sessionID, limit: Timing.gapLimit)
        }
    }

    /// macOS may activate the next app just before reporting that the game quit.
    private func wasInFront(_ session: Session) -> Bool {
        func belongs(_ pid: Int32?) -> Bool {
            guard let pid else { return false }
            return session.processIDs.contains(pid) || pid == session.windowPID || pid == session.identity.trackedPID
        }
        if belongs(frontPID) { return true }
        guard belongs(previousFrontPID), let frontChangedAt else { return false }
        return clock.now - frontChangedAt < .seconds(2)
    }
}

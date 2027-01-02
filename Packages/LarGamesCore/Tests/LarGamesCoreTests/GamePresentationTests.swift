import CoreGraphics
import Foundation
import Testing
@testable import LarGamesCore

@Suite("Game presentation")
struct GamePresentationTests {
    /// 14-inch MacBook Pro at "More Space", measured live: 1800×1182 with a 54 pt menu bar.
    private let display = GameDisplayGeometry(
        fullFrame: CGRect(x: 0, y: 0, width: 1800, height: 1182),
        menuBarHeight: 54
    )
    private let fullscreenModes: [DisplayPolicy] = [.fullscreenWithMenuBar, .couchFullscreen, .entireScreen]

    private func window(
        _ frame: CGRect,
        fullScreen: Bool = false,
        titleBar: Bool = true,
        move: Bool = true,
        resize: Bool = true,
        canFullScreen: Bool = true
    ) -> GameWindowSnapshot {
        GameWindowSnapshot(
            frame: frame,
            isFullScreen: fullScreen,
            hasTitleBar: titleBar,
            canMove: move,
            canResize: resize,
            canFullScreen: canFullScreen
        )
    }

    // MARK: Planner

    @Test("Every fullscreen mode uses macOS fullscreen and never resizes first")
    func testFullscreenCapableWindow() {
        let small = window(CGRect(x: 52, y: 54, width: 636, height: 375))
        let titledBelowMenuBar = window(display.belowMenuBarFrame)
        for policy in fullscreenModes {
            #expect(GameWindowPlanner.action(for: policy, window: small, display: display) == .enterFullScreen)
            #expect(GameWindowPlanner.action(for: policy, window: titledBelowMenuBar, display: display) == .enterFullScreen)
        }
    }

    @Test("Windows that already fill the screen are left alone")
    func testSatisfiedWindows() {
        let fullscreen = window(display.belowMenuBarFrame, fullScreen: true)
        let borderless = window(display.fullFrame, titleBar: false, resize: false, canFullScreen: false)
        for policy in fullscreenModes {
            #expect(GameWindowPlanner.action(for: policy, window: fullscreen, display: display) == .leaveAlone)
            #expect(GameWindowPlanner.action(for: policy, window: borderless, display: display) == .leaveAlone)
            #expect(!GameWindowPlanner.needsBackdrop(for: policy, window: fullscreen, display: display))
            #expect(!GameWindowPlanner.needsBackdrop(for: policy, window: borderless, display: display))
        }
        let retroArch = window(display.belowMenuBarFrame, titleBar: false)
        #expect(GameWindowPlanner.action(for: .fullscreenWithMenuBar, window: retroArch, display: display) == .leaveAlone)
    }

    @Test("Resizable windows without fullscreen fill the area below the menu bar")
    func testResizableWithoutFullscreen() {
        let resizable = window(CGRect(x: 10, y: 60, width: 800, height: 600), canFullScreen: false)
        #expect(
            GameWindowPlanner.action(for: .couchFullscreen, window: resizable, display: display)
                == .setFrame(CGRect(x: 0, y: 54, width: 1800, height: 1128))
        )
        let placed = window(display.belowMenuBarFrame, canFullScreen: false)
        #expect(GameWindowPlanner.action(for: .couchFullscreen, window: placed, display: display) == .leaveAlone)
    }

    @Test("Fixed-size windows are centered on a backdrop")
    func testFixedSizeWindow() {
        let fixed = window(CGRect(x: 51, y: 54, width: 640, height: 400), resize: false, canFullScreen: false)
        #expect(
            GameWindowPlanner.action(for: .fullscreenWithMenuBar, window: fixed, display: display)
                == .moveTo(CGPoint(x: 580, y: 418))
        )
        #expect(GameWindowPlanner.needsBackdrop(for: .fullscreenWithMenuBar, window: fixed, display: display))

        let centered = window(CGRect(x: 580, y: 418, width: 640, height: 400), resize: false, canFullScreen: false)
        #expect(GameWindowPlanner.action(for: .fullscreenWithMenuBar, window: centered, display: display) == .leaveAlone)

        let oversized = window(CGRect(x: -40, y: 90, width: 2000, height: 1400), resize: false, canFullScreen: false)
        #expect(
            GameWindowPlanner.action(for: .couchFullscreen, window: oversized, display: display)
                == .moveTo(CGPoint(x: 0, y: 54))
        )
    }

    @Test("Desktop Window leaves fullscreen and otherwise respects the game's own window")
    func testDesktopWindow() {
        let fullscreen = window(display.belowMenuBarFrame, fullScreen: true)
        #expect(GameWindowPlanner.action(for: .desktopWindow, window: fullscreen, display: display) == .exitFullScreen)
        let normal = window(CGRect(x: 200, y: 200, width: 1280, height: 720))
        #expect(GameWindowPlanner.action(for: .desktopWindow, window: normal, display: display) == .leaveAlone)
        #expect(!GameWindowPlanner.needsBackdrop(for: .desktopWindow, window: normal, display: display))
    }

    @Test("Desktop Window brings a window that hangs off the display back onto it")
    func testDesktopWindowOffScreen() {
        func action(_ window: GameWindowSnapshot) -> GameWindowAction {
            GameWindowPlanner.action(for: .desktopWindow, window: window, display: display)
        }
        // RetroArch's real placement for a SNES game on this display.
        let hanging = CGRect(x: 213, y: 514, width: 1196, height: 924)
        #expect(action(window(hanging)) == .moveTo(CGPoint(x: 302, y: 156)))
        #expect(action(window(CGRect(x: 302, y: 156, width: 1196, height: 924))) == .leaveAlone)
        let tooTall = CGRect(x: 100, y: 200, width: 1440, height: 1300)
        #expect(action(window(tooTall)) == .setFrame(CGRect(x: 180, y: 54, width: 1440, height: 1128)))
        // Borderless games and windows on another display are left alone.
        #expect(action(window(display.fullFrame, titleBar: false)) == .leaveAlone)
        #expect(action(window(hanging.offsetBy(dx: 2000, dy: 0))) == .leaveAlone)
    }

    @Test("Placement works on a second display to the left of the main one")
    func testSecondDisplay() {
        let second = GameDisplayGeometry(
            fullFrame: CGRect(x: -2560, y: -200, width: 2560, height: 1440),
            menuBarHeight: 24
        )
        let fixed = window(CGRect(x: 0, y: 0, width: 560, height: 416), resize: false, canFullScreen: false)
        #expect(
            GameWindowPlanner.action(for: .couchFullscreen, window: fixed, display: second)
                == .moveTo(CGPoint(x: -1560, y: 324))
        )
    }

    // MARK: Menu bar preference

    private final class FakeBackend: AppPreferenceBackend, @unchecked Sendable {
        var system = false
        var stored: [String: Bool] = [:]
        var writes = 0
        func storedValue(forKey key: String, domain: String) -> Bool? { stored[domain] }
        func effectiveValue(forKey key: String, domain: String) -> Bool { stored[domain] ?? system }
        func setValue(_ value: Bool?, forKey key: String, domain: String) {
            writes += 1
            stored[domain] = value
        }
    }

    private func makeJournal() throws -> (UserDefaults, String) {
        let suite = "lar.games.tests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test("Menu bar preference is written only when needed and restored to its earlier value")
    func testMenuBarPreferenceRestores() throws {
        let (defaults, suite) = try makeJournal()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = FakeBackend()
        backend.system = true
        let preference = FullscreenMenuBarPreference(backend: backend, journalStore: defaults)

        preference.begin(sessionID: "a", domain: "game", menuBarVisible: true)
        #expect(backend.writes == 0)
        preference.end(sessionID: "a")
        #expect(backend.writes == 0)

        preference.begin(sessionID: "b", domain: "game", menuBarVisible: false)
        #expect(backend.stored["game"] == false)
        preference.end(sessionID: "b")
        #expect(backend.stored["game"] == nil)
        #expect(defaults.data(forKey: FullscreenMenuBarPreference.journalKey) == nil)

        backend.stored["custom"] = true
        preference.begin(sessionID: "c", domain: "custom", menuBarVisible: false)
        preference.end(sessionID: "c")
        #expect(backend.stored["custom"] == true)
    }

    @Test("Overlapping sessions in one domain restore only after the last one ends")
    func testMenuBarPreferenceOverlap() throws {
        let (defaults, suite) = try makeJournal()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = FakeBackend()
        let preference = FullscreenMenuBarPreference(backend: backend, journalStore: defaults)
        preference.begin(sessionID: "a", domain: "wine", menuBarVisible: true)
        preference.begin(sessionID: "b", domain: "wine", menuBarVisible: true)
        preference.end(sessionID: "a")
        #expect(backend.stored["wine"] == true)
        preference.end(sessionID: "b")
        #expect(backend.stored["wine"] == nil)
    }

    @Test("A crash is undone on the next start, except for games still running")
    func testMenuBarPreferenceCrashRecovery() throws {
        let (defaults, suite) = try makeJournal()
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = FakeBackend()
        let crashed = FullscreenMenuBarPreference(backend: backend, journalStore: defaults)
        crashed.begin(sessionID: "dead", domain: "one", menuBarVisible: true)
        crashed.begin(sessionID: "live", domain: "two", menuBarVisible: true)

        let restarted = FullscreenMenuBarPreference(backend: backend, journalStore: defaults)
        restarted.restoreAbandoned(liveSessionIDs: ["live"])
        #expect(backend.stored["one"] == nil)
        #expect(backend.stored["two"] == true)
        restarted.end(sessionID: "live")
        #expect(backend.stored["two"] == nil)
    }

    @Test("The CoreFoundation backend round-trips a throwaway domain")
    func testCFBackend() {
        let domain = "lar.games.tests.\(UUID().uuidString)"
        let backend = CFAppPreferenceBackend()
        defer {
            backend.setValue(nil, forKey: FullscreenMenuBarPreference.key, domain: domain)
            try? FileManager.default.removeItem(
                at: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Preferences/\(domain).plist")
            )
        }
        #expect(backend.storedValue(forKey: FullscreenMenuBarPreference.key, domain: domain) == nil)
        for value in [true, false] {
            backend.setValue(value, forKey: FullscreenMenuBarPreference.key, domain: domain)
            #expect(backend.storedValue(forKey: FullscreenMenuBarPreference.key, domain: domain) == value)
            #expect(backend.effectiveValue(forKey: FullscreenMenuBarPreference.key, domain: domain) == value)
        }
    }

    @Test("Each mode asks for the right menu bar state")
    func testMenuBarVisibility() {
        #expect(FullscreenMenuBarPreference.menuBarVisible(for: .desktopWindow) == nil)
        #expect(FullscreenMenuBarPreference.menuBarVisible(for: .fullscreenWithMenuBar) == true)
        #expect(FullscreenMenuBarPreference.menuBarVisible(for: .couchFullscreen) == false)
        #expect(FullscreenMenuBarPreference.menuBarVisible(for: .entireScreen) == false)
    }

    @Test("Preference domains come from Wine, the tracked app, or the emulator's bundle")
    func testPreferenceDomain() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lar-domain-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let macOS = root.appendingPathComponent("Emu.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "test.emulator"], format: .xml, options: 0
        )
        try plist.write(to: root.appendingPathComponent("Emu.app/Contents/Info.plist"))

        func plan(_ runner: RunnerID, _ action: LaunchAction, bundleID: String? = nil, path: String? = nil) -> LaunchPlan {
            LaunchPlan(
                gameID: "g", installationID: "i", runnerID: runner, action: action,
                completionStrategy: .childProcess, requestedDisplayPolicy: .couchFullscreen,
                effectiveDisplayPolicy: .couchFullscreen, displayPolicySupport: .supported,
                trackedExecutablePath: path, trackedBundleID: bundleID
            )
        }
        let spawn = LaunchAction.spawnProcess(
            executableURL: macOS.appendingPathComponent("Emu"), arguments: [], workingDirectory: nil, environment: [:]
        )
        #expect(FullscreenMenuBarPreference.domain(for: plan(.windowsProton, spawn)) == "org.winehq.wine")
        #expect(FullscreenMenuBarPreference.domain(for: plan(.dolphin, spawn)) == "test.emulator")
        let steam = LaunchAction.openURL(try #require(URL(string: "steam://rungameid/1")))
        #expect(FullscreenMenuBarPreference.domain(for: plan(.nativeMacOS, steam, bundleID: "a.game")) == "a.game")
        #expect(FullscreenMenuBarPreference.domain(for: plan(.nativeMacOS, steam)) == nil)

        // Hades has no bundle identifier, so macOS files its preferences under the executable's name.
        let unnamed = root.appendingPathComponent("Game.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: unnamed, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Game.macOS"], format: .xml, options: 0)
            .write(to: unnamed.appendingPathComponent("Info.plist"))
        let path = unnamed.deletingLastPathComponent().path
        #expect(FullscreenMenuBarPreference.domain(for: plan(.nativeMacOS, steam, path: path)) == "Game.macOS")
    }

    // MARK: Process identity

    @Test("Processes are recognised by tag, tracked PID, app, or install folder")
    func testProcessIdentity() throws {
        let pid = getpid()
        // The environment this test process was started with, read back through the kernel.
        let home = try #require(ProcessInfo.processInfo.environment["HOME"])
        #expect(DarwinProcessInspector.environmentValue("HOME", pid: pid) == home)
        #expect(DarwinProcessInspector.environmentValue("LAR_NOT_SET", pid: pid) == nil)
        #expect(DarwinProcessInspector.environmentValue("HOME", pid: -1) == nil)

        let unrelated = GameProcessIdentity(sessionID: "x", trackedBundleID: "a.b", executablePath: nil)
        #expect(!unrelated.matches(pid: pid, bundleID: nil))
        #expect(!unrelated.matches(pid: pid, bundleID: ""))
        #expect(unrelated.matches(pid: pid, bundleID: "a.b"))

        let tracked = GameProcessIdentity(sessionID: "x", trackedPID: pid, trackedBundleID: nil, executablePath: nil)
        #expect(tracked.matches(pid: pid, bundleID: nil))

        let path = try #require(DarwinProcessInspector.processExecutablePath(pid: pid))
        let byPath = GameProcessIdentity(sessionID: "x", trackedBundleID: nil, executablePath: path)
        #expect(byPath.matches(pid: pid, bundleID: nil))
        let elsewhere = GameProcessIdentity(sessionID: "x", trackedBundleID: nil, executablePath: "/Applications/Other.app")
        #expect(!elsewhere.matches(pid: pid, bundleID: nil))
    }

    @Test("Process environment parsing ignores matching arguments")
    func testProcArgsParsing() {
        func block(_ argc: Int32, _ strings: [String]) -> [UInt8] {
            var bytes = withUnsafeBytes(of: argc) { Array($0) }
            bytes += Array("/bin/game".utf8) + [0, 0, 0]
            for string in strings { bytes += Array(string.utf8) + [0] }
            return bytes
        }
        let args = block(2, ["game", "LAR_SESSION_ID=argument", "HOME=/x", "LAR_SESSION_ID=real"])
        #expect(DarwinProcessInspector.parseEnvironmentValue("LAR_SESSION_ID", procArgs: args) == "real")
        #expect(DarwinProcessInspector.parseEnvironmentValue("MISSING", procArgs: args) == nil)
        #expect(DarwinProcessInspector.parseEnvironmentValue("LAR_SESSION_ID", procArgs: [1, 0]) == nil)
        #expect(DarwinProcessInspector.parseEnvironmentValue("A", procArgs: block(50, ["x"])) == nil)
        // Captured from a live Windows game: three arguments collapse to two, then empty strings.
        let wine = block(3, ["Z:/w.exe", "f", "", "", "", "HOME=/x", "", "LAR_SESSION_ID=wine"])
        #expect(DarwinProcessInspector.parseEnvironmentValue("LAR_SESSION_ID", procArgs: wine) == "wine")
    }

    // MARK: Entire Screen

    @Test("Entire Screen is honest about which runners can cover the camera area")
    func testEntireScreenSupport() {
        for runner in RunnerID.allCases {
            let resolved = DisplayPolicyEngine.resolve(requested: .entireScreen, runnerID: runner)
            #expect(resolved.support == (runner == .ppsspp ? .supported : .approximate))
            #expect((resolved.note == nil) == (runner == .ppsspp))
        }
        #expect(DisplayPolicyEngine.resolve(requested: .entireScreen, runnerID: .retroArch).effective == .couchFullscreen)
        #expect(
            DisplayPolicyEngine.resolve(
                requested: .fullscreenWithMenuBar, runnerID: .switchMetal, windowControl: true
            ).effective == .fullscreenWithMenuBar
        )
        #expect(DisplayPolicy.entireScreen.sdlEnvironment == ["SDL_VIDEO_MAC_FULLSCREEN_SPACES": "0"])
        #expect(DisplayPolicy.couchFullscreen.sdlEnvironment.isEmpty)
    }

    @Test("Emulators start in a window only when Lar Games will take them fullscreen")
    func testStartPolicy() {
        #expect(DisplayPolicy.couchFullscreen.startPolicy(windowControl: true) == .desktopWindow)
        #expect(DisplayPolicy.entireScreen.startPolicy(windowControl: true) == .desktopWindow)
        #expect(DisplayPolicy.fullscreenWithMenuBar.startPolicy(windowControl: true) == .fullscreenWithMenuBar)
        for policy in DisplayPolicy.allCases {
            #expect(policy.startPolicy(windowControl: false) == policy)
        }
    }

    @Test("Standalone emulators follow the display mode, with and without window control")
    func testStandaloneEmulatorArguments() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-standalone-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = root.appendingPathComponent("Apps/RPCS3.app/Contents/MacOS/RPCS3")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let rom = root.appendingPathComponent("game.iso")
        try Data("iso".utf8).write(to: rom)

        let paths = LarGamesPaths(applicationSupportRoot: root.appendingPathComponent("Support", isDirectory: true))
        let manager = RuntimeManager(paths: paths, applicationsDirectory: root.appendingPathComponent("Apps", isDirectory: true))
        let game = GameRecord(canonicalKey: "rom:ps3:1", title: "Game", source: .rom, platformSystem: .ps3)
        for windowControl in [false, true] {
            let registry = RunnerRegistry(runtimeManager: manager, paths: paths, windowControlProvider: { windowControl })
            let runner = try #require(registry.runner(for: .rpcs3))
            for policy in DisplayPolicy.allCases {
                let plan = try await runner.prepareLaunch(
                    game: game,
                    installation: GameInstallation(gameID: game.id, buildVariant: .rom, installOwner: .user, installPath: rom.path),
                    displayPolicy: policy,
                    profile: nil,
                    override: nil,
                    credentialHandoff: nil
                )
                guard case let .spawnProcess(_, arguments, _, _) = plan.action else {
                    Issue.record("Expected a spawned process")
                    return
                }
                let startsFullscreen = !windowControl && (policy == .couchFullscreen || policy == .entireScreen)
                #expect(arguments == ["--no-gui"] + (startsFullscreen ? ["--fullscreen"] : []) + [rom.path])
                #expect(plan.requestedDisplayPolicy == policy)
            }
        }
        for runner in RunnerID.allCases where runner.isEmulator {
            #expect(
                DisplayPolicyEngine.resolve(
                    requested: .fullscreenWithMenuBar, runnerID: runner, windowControl: true
                ).effective == .fullscreenWithMenuBar
            )
        }
    }
}

import Foundation
import Testing
@testable import LarGamesCore

private actor MockWorkspaceBridge: WorkspaceSessionBridge {
    var openedURLs: [URL] = []
    var runningPIDsByBundle: [String: Int32] = [:]
    var onAppLaunched: (@Sendable (String?, Int32) -> Void)?
    var onAppTerminated: (@Sendable (String?, Int32) -> Void)?
    var onSystemWillSleep: (@Sendable () -> Void)?
    var onSystemDidWake: (@Sendable () -> Void)?

    func openURL(_ url: URL) async -> Bool {
        openedURLs.append(url)
        return true
    }

    func openApplication(bundleURL: URL, arguments: [String], environment: [String: String]) async throws -> Int32? {
        nil
    }

    func runningApplicationPID(bundleIdentifier: String) async -> Int32? {
        runningPIDsByBundle[bundleIdentifier]
    }

    func installObservers(
        onAppLaunched: @escaping @Sendable (String?, Int32) -> Void,
        onAppTerminated: @escaping @Sendable (String?, Int32) -> Void,
        onSystemWillSleep: @escaping @Sendable () -> Void,
        onSystemDidWake: @escaping @Sendable () -> Void
    ) async {
        self.onAppLaunched = onAppLaunched
        self.onAppTerminated = onAppTerminated
        self.onSystemWillSleep = onSystemWillSleep
        self.onSystemDidWake = onSystemDidWake
    }

    func fireWillSleep() {
        onSystemWillSleep?()
    }

    func fireDidWake() {
        onSystemDidWake?()
    }

    func fireAppLaunched(bundleID: String, pid: Int32) {
        onAppLaunched?(bundleID, pid)
    }

    func fireAppTerminated(bundleID: String, pid: Int32) {
        onAppTerminated?(bundleID, pid)
    }
}

private struct MockSteamHTTPClient: ArtworkHTTPClient, Sendable {
    let handler: @Sendable (URLRequest) throws -> ArtworkHTTPResponse
    func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse {
        try handler(request)
    }
}

private struct AlwaysPassCodeSignVerifier: CodeSignVerifying, Sendable {
    func verifyBinary(atPath path: String, expectedTeamID: String?, requiredEntitlements: [String]) async -> CodeSignCheckResult {
        CodeSignCheckResult(isValid: true, teamID: expectedTeamID, entitlements: Set(requiredEntitlements), detail: "Mock pass")
    }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { self.current = start }
    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

@Suite("Execution Engine, Runtimes, Isolation, and Process Session Monitor")
struct ExecutionEngineTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-exec-\(name)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: 1. Exact-Key Environment Allowlist & Precedence

    @Test("EnvironmentAllowlist blocks wildcards/dangerous keys, validates WINEDLLOVERRIDES, and enforces runner-owned last")
    func testEnvironmentAllowlistAndPrecedence() throws {
        // Dangerous keys explicitly rejected (no WINE* or SDL_* wildcards!)
        for forbidden in ["WINELOADER", "WINESERVER", "WINEDLLPATH", "WINEPREFIX", "SDL_DYNAMIC_API", "DYLD_INSERT_LIBRARIES", "VK_ICD_FILENAMES", "PATH", "LD_PRELOAD"] {
            #expect(throws: RunnerError.self) {
                try EnvironmentAllowlist.validate(key: forbidden, value: "1")
            }
        }

        // File paths & traversal rejected in values
        #expect(throws: RunnerError.self) {
            try EnvironmentAllowlist.validate(key: "MTLD3D_CONFIG", value: "/tmp/evil")
        }
        #expect(throws: RunnerError.self) {
            try EnvironmentAllowlist.validate(key: "WINEDEBUG", value: "../escape")
        }
        #expect(throws: RunnerError.self) {
            try EnvironmentAllowlist.validate(key: "WINEMSYNC", value: "1\nINJECTED=1")
        }

        // Strict WINEDLLOVERRIDES syntax validation
        #expect(EnvironmentAllowlist.isValidWineDLLOverrides("d3d11=n,b;dxgi=n;foo=;ucrtbase,vcruntime140=n,b"))
        #expect(EnvironmentAllowlist.isValidWineDLLOverrides("version=native,builtin;winmm=d"))
        #expect(!EnvironmentAllowlist.isValidWineDLLOverrides(""))
        #expect(!EnvironmentAllowlist.isValidWineDLLOverrides("d3d11=/tmp/evil"))
        #expect(!EnvironmentAllowlist.isValidWineDLLOverrides("d3d11=invalid"))
        #expect(!EnvironmentAllowlist.isValidWineDLLOverrides("d3d11=n b"))
        #expect(!EnvironmentAllowlist.isValidWineDLLOverrides("..=n"))
        #expect(!EnvironmentAllowlist.isValidWineDLLOverrides("=n"))

        // Precedence: Runner Defaults < Bundled < User < Override < Runner-Owned Last
        let merged = try EnvironmentAllowlist.mergeEnvironment(
            runnerDefaults: ["WINEMSYNC": "0", "WINEDEBUG": "-all"],
            bundledProfileEnv: ["WINEMSYNC": "1", "VKD3D_FEATURE_LEVEL": "12_0"],
            userProfileEnv: ["VKD3D_FEATURE_LEVEL": "12_1"],
            overrideEnv: ["WINEDLLOVERRIDES": "d3d11=n,b", "MTL_HUD_ENABLED": "1"],
            runnerOwnedLast: ["WINEPREFIX": "/isolated/prefix", "WINELOADER": "/signed/wine", "LAR_SESSION_ID": "sess-1"]
        )
        #expect(merged["WINEMSYNC"] == "1")
        #expect(merged["WINEDEBUG"] == "-all")
        #expect(merged["VKD3D_FEATURE_LEVEL"] == "12_1")
        #expect(merged["WINEDLLOVERRIDES"] == "d3d11=n,b")
        #expect(merged["MTL_HUD_ENABLED"] == "1")
        #expect(merged["WINEPREFIX"] == "/isolated/prefix")
        #expect(merged["WINELOADER"] == "/signed/wine")
        #expect(merged["LAR_SESSION_ID"] == "sess-1")
    }

    // MARK: 2. Honest Display Policy Matrix

    @Test("DisplayPolicyEngine reports honest Approximate support and computes below-menu-bar frames")
    func testDisplayPolicyMatrix() {
        for runner in RunnerID.allCases {
            #expect(DisplayPolicyEngine.support(for: .desktopWindow, runnerID: runner) == .supported)
            let menuBar = DisplayPolicyEngine.resolve(requested: .fullscreenWithMenuBar, runnerID: runner)
            #expect(menuBar.support == .approximate)
            #expect(menuBar.note != nil)
        }
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .nativeMacOS) == .approximate)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .retroArch) == .supported)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .dolphin) == .supported)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .ppsspp) == .supported)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .windowsProton) == .supported)

        let metrics = DisplayScreenMetrics(width: 1728, height: 1117, originX: 0, originY: 0, menuBarHeight: 37)
        let frame = metrics.belowMenuBarFrame
        #expect(frame.x == 0)
        #expect(frame.y == 37)
        #expect(frame.width == 1728)
        #expect(frame.height == 1080)
    }

    // MARK: 3. RuntimeManager Verification, SHA-256, Zip-Slip, Atomic Swap & Pinning

    @Test("RuntimeManager verifies real Protium signature when installed, blocks zip-slip/hash mismatch, and supports rollback + pinning")
    func testRuntimeManagerVerificationSafetyAndRollback() async throws {
        let root = try makeTempDir("runtimes")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)

        // Real non-destructive Protium code signature check if installed on this Mac
        let realManager = RuntimeManager(paths: paths, hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true))
        if FileManager.default.fileExists(atPath: RuntimeManager.protiumRuntimeDefaultPath + "/bin/wine") {
            let status = await realManager.resolveWindowsProtonRuntime()
            if case let .ready(_, resolvedPath, source) = status {
                #expect(source == .externalProtium)
                #expect(resolvedPath.contains("Protium.app"))
            } else {
                Issue.record("Expected local Protium runtime to verify cleanly, got \(status)")
            }
        }

        // Mock manager for archive install / rollback / pin tests
        let manager = RuntimeManager(
            paths: paths,
            hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true),
            codeSignVerifier: AlwaysPassCodeSignVerifier()
        )

        // Create clean v1 and v2 tar.gz archives
        let srcV1 = root.appendingPathComponent("src-v1", isDirectory: true)
        let srcV2 = root.appendingPathComponent("src-v2", isDirectory: true)
        try FileManager.default.createDirectory(at: srcV1.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: srcV2.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data("v1".utf8).write(to: srcV1.appendingPathComponent("bin/tool"))
        try Data("v2".utf8).write(to: srcV2.appendingPathComponent("bin/tool"))

        let archiveV1 = root.appendingPathComponent("v1.tar.gz")
        let archiveV2 = root.appendingPathComponent("v2.tar.gz")
        try createTarGz(from: srcV1, to: archiveV1)
        try createTarGz(from: srcV2, to: archiveV2)

        let shaV1 = try RuntimeManager.sha256Hex(ofFileAt: archiveV1)
        let shaV2 = try RuntimeManager.sha256Hex(ofFileAt: archiveV2)

        // Wrong SHA-256 rejected
        await #expect(throws: RuntimeManagerError.self) {
            try await manager.installVerifiedArchive(
                archiveURL: archiveV1,
                expectedSHA256: String(repeating: "0", count: 64),
                runtimeID: "demo-rt",
                version: "1.0"
            )
        }

        // Install v1 -> upgrade to v2 -> rollback to v1
        let installedV1 = try await manager.installVerifiedArchive(
            archiveURL: archiveV1,
            expectedSHA256: shaV1,
            runtimeID: "demo-rt",
            version: "1.0"
        )
        #expect(try String(contentsOf: paths.runtimesDirectory.appendingPathComponent("demo-rt/current/bin/tool"), encoding: .utf8) == "v1")

        _ = try await manager.installVerifiedArchive(
            archiveURL: archiveV2,
            expectedSHA256: shaV2,
            runtimeID: "demo-rt",
            version: "2.0"
        )
        #expect(try String(contentsOf: paths.runtimesDirectory.appendingPathComponent("demo-rt/current/bin/tool"), encoding: .utf8) == "v2")
        #expect(await manager.hasPreviousVersion(runtimeID: "demo-rt"))

        let rolledTarget = try await manager.rollback(runtimeID: "demo-rt")
        #expect(rolledTarget == "1.0")
        #expect(try String(contentsOf: paths.runtimesDirectory.appendingPathComponent("demo-rt/current/bin/tool"), encoding: .utf8) == "v1")

        // Pinning `current` (resolves to 1.0) blocks overwriting 1.0!
        await manager.pinRuntimePath(paths.runtimesDirectory.appendingPathComponent("demo-rt/current").path)
        await #expect(throws: RuntimeManagerError.runtimeInUse("demo-rt")) {
            try await manager.installVerifiedArchive(
                archiveURL: archiveV1,
                expectedSHA256: shaV1,
                runtimeID: "demo-rt",
                version: "1.0"
            )
        }
        await manager.unpinRuntimePath(installedV1.path)

        // Zip-slip: symlink escaping stagingDir (including dangling symlink!) MUST be blocked
        let evilSrc = root.appendingPathComponent("evil-src", isDirectory: true)
        try FileManager.default.createDirectory(at: evilSrc, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: evilSrc.appendingPathComponent("escape-link").path,
            withDestinationPath: "../../../nonexistent-outside-target"
        )
        let evilArchive = root.appendingPathComponent("evil.tar.gz")
        try createTarGz(from: evilSrc, to: evilArchive)
        let evilSHA = try RuntimeManager.sha256Hex(ofFileAt: evilArchive)
        await #expect(throws: RuntimeManagerError.self) {
            try await manager.installVerifiedArchive(
                archiveURL: evilArchive,
                expectedSHA256: evilSHA,
                runtimeID: "evil-rt",
                version: "1.0"
            )
        }
    }

    // MARK: 4. Wine Prefix Symlink Isolation

    @Test("WinePrefixIsolator replaces existing, dangling, and depth-3 outside symlinks with isolated real directories")
    func testWinePrefixSymlinkIsolation() throws {
        let root = try makeTempDir("wine-prefix")
        defer { try? FileManager.default.removeItem(at: root) }

        let outsideDir = root.appendingPathComponent("outside-home-docs", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let userDir = prefix.appendingPathComponent("drive_c/users/steamuser", isDirectory: true)
        let roamingDir = userDir.appendingPathComponent("AppData/Roaming", isDirectory: true)
        try FileManager.default.createDirectory(at: roamingDir, withIntermediateDirectories: true)

        // 1. Existing external target
        try FileManager.default.createSymbolicLink(
            atPath: userDir.appendingPathComponent("Documents").path,
            withDestinationPath: outsideDir.path
        )
        // 2. Dangling external target
        try FileManager.default.createSymbolicLink(
            atPath: userDir.appendingPathComponent("Desktop").path,
            withDestinationPath: "/nonexistent/outside-desktop-path"
        )
        // 3. Depth-3 escaping relative symlink inside AppData/Roaming
        try FileManager.default.createSymbolicLink(
            atPath: roamingDir.appendingPathComponent("LeakedSaves").path,
            withDestinationPath: "../../../../../../outside-home-docs"
        )
        // 4. Safe internal symlink staying inside prefix
        try FileManager.default.createDirectory(at: userDir.appendingPathComponent("LocalData"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: userDir.appendingPathComponent("SafeAlias").path,
            withDestinationPath: "LocalData"
        )

        let replaced = try WinePrefixIsolator.isolatePrefix(at: prefix)
        #expect(replaced == 3)

        // Verify all 3 replaced entries are now real directories (NOT symlinks)
        for rel in ["drive_c/users/steamuser/Documents", "drive_c/users/steamuser/Desktop", "drive_c/users/steamuser/AppData/Roaming/LeakedSaves"] {
            let attrs = try FileManager.default.attributesOfItem(atPath: prefix.appendingPathComponent(rel).path)
            #expect((attrs[.type] as? FileAttributeType) == .typeDirectory)
        }
        // Safe internal symlink untouched
        let safeAttrs = try FileManager.default.attributesOfItem(atPath: userDir.appendingPathComponent("SafeAlias").path)
        #expect((safeAttrs[.type] as? FileAttributeType) == .typeSymbolicLink)

        // Prefix permissions are 0700
        let prefixPerms = (try FileManager.default.attributesOfItem(atPath: prefix.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(prefixPerms == 0o700)
    }

    // MARK: 5. RetroArch Isolated Per-Session Config

    @Test("RetroArchConfigIsolator strips conflicting keys and #include, writes Lar keys first at 0600, and never mutates base config")
    func testRetroArchConfigIsolation() throws {
        let root = try makeTempDir("retroarch-cfg")
        defer { try? FileManager.default.removeItem(at: root) }

        let userCfg = root.appendingPathComponent("user-retroarch.cfg")
        let userCoreOpts = root.appendingPathComponent("user-core-options.cfg")
        let originalBase = """
        config_save_on_exit = "true"
        rgui_config_directory = "/tmp/real-user-config-dir"
        video_fullscreen = "true"
        cheevos_enable = "true"
        cheevos_token = "old-leaked-secret"
        #include "extra-sidecar.cfg"
        #INCLUDE "upper-sidecar.cfg"
        audio_volume = "0.000000"
        input_driver = "cocoa"
        """
        try originalBase.write(to: userCfg, atomically: true, encoding: .utf8)
        try "snes9x_blargg = \"disabled\"\n".write(to: userCoreOpts, atomically: true, encoding: .utf8)

        let runRoot = root.appendingPathComponent("RunTmp", isDirectory: true)
        let result = try RetroArchConfigIsolator.prepareSessionConfig(
            sessionID: "sess-ra-1",
            ephemeralRunRoot: runRoot,
            userBaseConfigURL: userCfg,
            userCoreOptionsURL: userCoreOpts,
            displayPolicy: .fullscreenWithMenuBar,
            screenMetrics: DisplayScreenMetrics(width: 1512, height: 982, menuBarHeight: 37),
            credentialHandoff: RunnerCredentialHandoff(
                retroAchievementsUsername: "player1",
                retroAchievementsToken: "ephemeral-token-xyz",
                retroAchievementsHardcore: true
            )
        )

        // Permissions: 0700 directory, 0600 config file
        let dirPerms = (try FileManager.default.attributesOfItem(atPath: result.sessionDirectory.path)[.posixPermissions] as? NSNumber)?.intValue
        let cfgPerms = (try FileManager.default.attributesOfItem(atPath: result.configURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirPerms == 0o700)
        #expect(cfgPerms == 0o600)

        let generated = try String(contentsOf: result.configURL, encoding: .utf8)
        let lines = generated.split(separator: "\n").map(String.init)
        // Lar's keys are FIRST at the top (RetroArch keeps first occurrence!)
        #expect(lines.first == "config_save_on_exit = \"false\"")
        #expect(generated.contains("rgui_config_directory = \"\(result.savedConfigsDirectory.path)\""))
        #expect(generated.contains("cheevos_token = \"ephemeral-token-xyz\""))
        #expect(generated.contains("cheevos_hardcore_mode_enable = \"true\""))
        #expect(generated.contains("video_windowed_position_y = \"37\""))
        #expect(generated.contains("video_windowed_position_height = \"945\""))
        // Conflicting keys & #include completely stripped
        #expect(!generated.contains("old-leaked-secret"))
        #expect(!generated.contains("/tmp/real-user-config-dir"))
        #expect(!generated.lowercased().contains("#include"))
        #expect(lines.filter { $0.hasPrefix("config_save_on_exit") }.count == 1)
        #expect(lines.filter { $0.hasPrefix("video_fullscreen") }.count == 1)
        // Benign user preferences preserved
        #expect(generated.contains("audio_volume = \"0.000000\""))
        #expect(generated.contains("input_driver = \"cocoa\""))
        // User's original config untouched!
        #expect(try String(contentsOf: userCfg, encoding: .utf8) == originalBase)
    }

    // MARK: 6. ExecutableResolver & Runner Launch Plans

    @Test("ExecutableResolver excludes redistributables, contains profile targets, and routes Steam vs Lar-owned installs")
    func testExecutableResolverAndRunnerPlans() async throws {
        let root = try makeTempDir("resolver")
        defer { try? FileManager.default.removeItem(at: root) }

        let gameDir = root.appendingPathComponent("EldenRing", isDirectory: true)
        try FileManager.default.createDirectory(at: gameDir.appendingPathComponent("_CommonRedist/vcredist"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gameDir.appendingPathComponent("Game"), withIntermediateDirectories: true)
        try Data().write(to: gameDir.appendingPathComponent("_CommonRedist/vcredist/vcredist_x64.exe"))
        try Data().write(to: gameDir.appendingPathComponent("UnityCrashHandler64.exe"))
        try Data().write(to: gameDir.appendingPathComponent("unins000.exe"))
        try Data().write(to: gameDir.appendingPathComponent("Game/eldenring.exe"))
        try Data().write(to: gameDir.appendingPathComponent("Game/start_protected_game.exe"))

        let ranked = ExecutableResolver.rankedCandidates(in: gameDir.path, variant: .windows, gameTitle: "ELDEN RING")
        #expect(ranked.count == 2)
        #expect(ranked.first?.hasSuffix("eldenring.exe") == true)

        // Profile target escape rejected
        #expect(throws: RunnerError.self) {
            try ExecutableResolver.resolveContainedProfileTarget("../../etc/passwd", inside: gameDir.path)
        }
        #expect(throws: RunnerError.self) {
            try ExecutableResolver.resolveContainedProfileTarget("/bin/sh", inside: gameDir.path)
        }

        // NativeMacOSRunner routes install_owner == .steam to steam://rungameid/<appId>
        let nativeRunner = NativeMacOSRunner(hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true))
        let steamGame = GameRecord(
            canonicalKey: "steam:1145360",
            title: "Hades",
            source: .steam,
            platformSystem: .macOS,
            steamAppID: 1145360
        )
        let steamInstall = GameInstallation(
            gameID: steamGame.id,
            buildVariant: .macOS,
            installOwner: .steam,
            installPath: gameDir.path
        )
        let plan = try await nativeRunner.prepareLaunch(
            game: steamGame,
            installation: steamInstall,
            displayPolicy: .desktopWindow,
            profile: nil,
            override: nil,
            credentialHandoff: nil
        )
        if case let .openURL(url) = plan.action {
            #expect(url.absoluteString == "steam://rungameid/1145360")
        } else {
            Issue.record("Expected steam://rungameid URL for Steam-owned macOS install")
        }

        // SwitchRunner never installs
        let rtManager = RuntimeManager(paths: LarGamesPaths(applicationSupportRoot: root))
        let switchRunner = SwitchRunner(runtimeManager: rtManager)
        await #expect(throws: RunnerError.self) {
            _ = try await switchRunner.install(request: InstallRequest(game: steamGame, preferredBuild: .rom)) { _ in }
        }
    }

    // MARK: 7. ProcessSessionMonitor Lifecycle, Locks, Sleep Subtraction & Startup Reattachment

    @Test("ProcessSessionMonitor tracks real child exit, enforces duplicate & shared save locks, subtracts sleep, and reattaches after restart")
    func testProcessSessionMonitorFullLifecycle() async throws {
        let root = try makeTempDir("sessions")
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let rtManager = RuntimeManager(paths: paths)
        let mockWorkspace = MockWorkspaceBridge()
        let clock = MutableClock(Date(timeIntervalSince1970: 1_700_000_000))

        let game1 = GameRecord(canonicalKey: "rom:gba:hash1", title: "Metroid Fusion", source: .rom, platformSystem: .gameBoyAdvance)
        let game2 = GameRecord(canonicalKey: "rom:gba:hash2", title: "Metroid Zero Mission", source: .rom, platformSystem: .gameBoyAdvance)
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: game1.canonicalKey,
                title: game1.title,
                source: .rom,
                platformSystem: .gameBoyAdvance,
                buildVariant: .rom,
                installOwner: .user,
                installPath: root.appendingPathComponent("fusion.gba").path
            ),
            DiscoveredGameItem(
                canonicalKey: game2.canonicalKey,
                title: game2.title,
                source: .rom,
                platformSystem: .gameBoyAdvance,
                buildVariant: .rom,
                installOwner: .user,
                installPath: root.appendingPathComponent("zm.gba").path
            ),
        ], scannedScopes: [])

        let fetchedGames = try await repo.fetchLibraryGames()
        let entry1 = try #require(fetchedGames.first { $0.game.canonicalKey == game1.canonicalKey })
        let entry2 = try #require(fetchedGames.first { $0.game.canonicalKey == game2.canonicalKey })
        let g1ID = entry1.game.id
        let g2ID = entry2.game.id
        let inst1ID = try #require(entry1.installations.first?.id)
        let inst2ID = try #require(entry2.installations.first?.id)
        let sharedSaveRoot = root.appendingPathComponent("shared-gba-saves").path

        let monitor = ProcessSessionMonitor(
            repository: repo,
            runtimeManager: rtManager,
            paths: paths,
            workspace: mockWorkspace,
            nowProvider: { clock.now() }
        )
        await monitor.startupReconcile()

        // Create ephemeral dir for session 1 so we verify recursive deletion on exit
        let sessionID1 = "sess-live-1"
        let ephemDir1 = paths.ephemeralRunDirectory.appendingPathComponent(sessionID1, isDirectory: true)
        try FileManager.default.createDirectory(at: ephemDir1, withIntermediateDirectories: true)
        try Data("token".utf8).write(to: ephemDir1.appendingPathComponent("retroarch.cfg"))

        let plan1 = LaunchPlan(
            sessionID: sessionID1,
            gameID: g1ID,
            installationID: inst1ID,
            runnerID: .retroArch,
            action: .spawnProcess(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["15"],
                workingDirectory: root,
                environment: ["LAR_SESSION_ID": sessionID1]
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            ephemeralSessionDirectory: ephemDir1,
            protectedSaveRoots: [sharedSaveRoot]
        )

        let active = try await monitor.launch(plan: plan1)
        #expect(active.status == .running)
        #expect(await monitor.isGameLocked(g1ID))
        #expect(await monitor.isSaveContainerLocked(sharedSaveRoot))

        // Duplicate launch of g1 rejected
        await #expect(throws: RunnerError.gameAlreadyRunning(gameID: g1ID)) {
            try await monitor.launch(plan: plan1)
        }

        // Launch of g2 sharing `sharedSaveRoot` rejected!
        let plan2 = LaunchPlan(
            sessionID: "sess-conflict-2",
            gameID: g2ID,
            installationID: inst2ID,
            runnerID: .retroArch,
            action: .spawnProcess(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["1"], workingDirectory: root, environment: [:]),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            protectedSaveRoots: [sharedSaveRoot]
        )
        await #expect(throws: RunnerError.saveContainerLocked(path: sharedSaveRoot)) {
            try await monitor.launch(plan: plan2)
        }

        // Simulate 120s play + 90s system sleep -> net duration should be 30s!
        clock.advance(by: 20)
        await mockWorkspace.fireWillSleep()
        try await Task.sleep(for: .milliseconds(30))
        clock.advance(by: 90)
        await mockWorkspace.fireDidWake()
        try await Task.sleep(for: .milliseconds(30))
        clock.advance(by: 10)

        await monitor.stopSession(gameID: g1ID)
        // Wait briefly for kernel exit notification to finalize session
        for _ in 0..<50 {
            if !(await monitor.isGameLocked(g1ID)) { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(!(await monitor.isGameLocked(g1ID)))
        #expect(!(await monitor.isSaveContainerLocked(sharedSaveRoot)))
        #expect(!FileManager.default.fileExists(atPath: ephemDir1.path))

        let sessions = try await repo.fetchPlaySessions(gameID: g1ID)
        let finished = try #require(sessions.first { $0.id == sessionID1 })
        #expect(finished.status == .completed)
        #expect(finished.sleepExcludedSeconds == 90)
        #expect(finished.durationSeconds == 30)

        // Test restart reattachment with a real running child + an ambiguous steamHandoff + a dead orphan
        let survivor = Process()
        survivor.executableURL = URL(fileURLWithPath: "/bin/sleep")
        survivor.arguments = ["20"]
        try survivor.run()
        defer { if survivor.isRunning { survivor.terminate() } }

        let survivorPID = survivor.processIdentifier
        let survivorStart = try #require(DarwinProcessInspector.processStartTime(pid: survivorPID))
        let pinnedPath = root.appendingPathComponent("Runtimes/demo/1.0").path
        let survivorEphem = paths.ephemeralRunDirectory.appendingPathComponent("sess-reattach", isDirectory: true)
        let orphanEphem = paths.ephemeralRunDirectory.appendingPathComponent("sess-dead-orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: survivorEphem, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orphanEphem, withIntermediateDirectories: true)

        try await repo.insertPlaySession(PlaySessionRecord(
            id: "sess-reattach",
            gameID: g1ID,
            runnerID: .retroArch,
            startedAt: clock.now(),
            status: .running,
            launchStrategy: .childProcess,
            trackedPID: survivorPID,
            trackedPIDStartTime: survivorStart,
            pinnedRuntimePath: pinnedPath,
            protectedSaveRoots: [sharedSaveRoot]
        ))
        try await repo.insertPlaySession(PlaySessionRecord(
            id: "sess-dead-orphan",
            gameID: g2ID,
            runnerID: .retroArch,
            startedAt: clock.now(),
            status: .running,
            launchStrategy: .childProcess,
            trackedPID: 999_991,
            trackedPIDStartTime: 100.0
        ))

        let monitor2 = ProcessSessionMonitor(
            repository: repo,
            runtimeManager: rtManager,
            paths: paths,
            workspace: mockWorkspace,
            nowProvider: { clock.now() }
        )
        await monitor2.startupReconcile()

        // Survivor reattached & runtime pinned; dead orphan finalized & ephemeral dir swept!
        #expect(await monitor2.isGameLocked(g1ID))
        #expect(await rtManager.isRuntimePathPinned(pinnedPath))
        #expect(FileManager.default.fileExists(atPath: survivorEphem.path))
        #expect(!FileManager.default.fileExists(atPath: orphanEphem.path))

        let deadRow = try #require((try await repo.fetchPlaySessions(gameID: g2ID)).first { $0.id == "sess-dead-orphan" })
        #expect(deadRow.status == .interrupted)

        // Terminate survivor and confirm reattached DispatchSource finalizes it cleanly
        survivor.terminate()
        for _ in 0..<50 {
            if !(await monitor2.isGameLocked(g1ID)) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!(await monitor2.isGameLocked(g1ID)))
        #expect(!(await rtManager.isRuntimePathPinned(pinnedPath)))
        #expect(!FileManager.default.fileExists(atPath: survivorEphem.path))

        // Ambiguous steam:// handoff keeps save locks after UI Cancel Launch until explicitly aborted
        let steamPlan = LaunchPlan(
            sessionID: "sess-steam-handoff",
            gameID: g2ID,
            installationID: inst2ID,
            runnerID: .nativeMacOS,
            action: .openURL(URL(string: "steam://rungameid/1145360")!),
            completionStrategy: .steamHandoff(appID: 1145360, expectedBundleID: "com.supergiantgames.Hades"),
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            protectedSaveRoots: [sharedSaveRoot],
            trackedBundleID: "com.supergiantgames.Hades"
        )
        _ = try await monitor2.launch(plan: steamPlan)
        await monitor2.cancelLaunchingUI(gameID: g2ID, confirmAbortedByUser: false)
        // Save container STILL locked!
        #expect(await monitor2.isSaveContainerLocked(sharedSaveRoot))
        // Explicit user confirmation releases lock and marks interrupted
        await monitor2.cancelLaunchingUI(gameID: g2ID, confirmAbortedByUser: true)
        #expect(!(await monitor2.isSaveContainerLocked(sharedSaveRoot)))
    }

    // MARK: 8. SteamWebAPIClient & DepotDownloaderInstaller

    @Test("SteamWebAPIClient syncs owned games + caches platforms, and DepotDownloader isolates HOME at 0700")
    func testSteamWebAPIAndDepotDownloaderSpec() async throws {
        let root = try makeTempDir("steam-svc")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)

        let callCounter = MutableClock(Date()) // reuse lock-free-safe box via actor or simple counter
        _ = callCounter
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func inc() { lock.lock(); count += 1; lock.unlock() }
            func get() -> Int { lock.lock(); defer { lock.unlock() }; return count }
        }
        let storeCalls = Counter()

        let mockHTTP = MockSteamHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("GetOwnedGames") {
                let json = """
                {"response":{"games":[{"appid":1245620,"name":"ELDEN RING","playtime_forever":120},{"appid":1145360,"name":"Hades","playtime_forever":45}]}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            } else if urlStr.contains("appdetails") {
                storeCalls.inc()
                let json = """
                {"1245620":{"success":true,"data":{"platforms":{"windows":true,"mac":false,"linux":false}}}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
        }

        let steamClient = SteamWebAPIClient(httpClient: mockHTTP)
        let owned = try await steamClient.fetchOwnedGames(steamID64: "76561198000000000", apiKey: "TESTKEY")
        #expect(owned.count == 2)
        #expect(owned.first { $0.appID == 1245620 }?.playtimeSeconds == 7200)

        let platforms1 = try await steamClient.fetchPlatformAvailability(appID: 1245620, minIntervalSeconds: 0)
        let platforms2 = try await steamClient.fetchPlatformAvailability(appID: 1245620, minIntervalSeconds: 0)
        #expect(platforms1 == SteamPlatformSupport(supportsMacOS: false, supportsWindows: true))
        #expect(platforms2 == platforms1)
        #expect(storeCalls.get() == 1) // Cached!

        // Persist owned games to SQLite
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        try await repo.upsertOwnedSteamGames(owned)
        let library = try await repo.fetchLibraryGames()
        #expect(library.count == 2)
        #expect(library.first { $0.game.steamAppID == 1245620 }?.installations.isEmpty == true)

        // DepotDownloader isolation spec: 0700 SteamSession HOME, -qr, -os windows, zero password in argv
        let installer = DepotDownloaderInstaller(depotDownloaderPath: "/usr/local/bin/DepotDownloader", paths: paths)
        let spec = try installer.prepareProcessSpec(appID: 1245620, buildVariant: .windows)
        #expect(spec.arguments.contains("-qr"))
        #expect(spec.arguments.contains("-remember-password"))
        #expect(spec.arguments.contains("-os"))
        #expect(spec.arguments.contains("windows"))
        #expect(!spec.arguments.contains("-password"))
        #expect(spec.environment["HOME"] == paths.steamSessionDirectory.path)
        #expect(spec.installDirectory.path.hasSuffix("Library/Steam/1245620/windows"))
        let perms = (try FileManager.default.attributesOfItem(atPath: spec.steamSessionDirectory.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o700)
    }

    // MARK: - Helper

    private func createTarGz(from directory: URL, to archiveURL: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-czf", archiveURL.path, "-C", directory.path, "."]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
    }
}

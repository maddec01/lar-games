import CoreImage
import Foundation
import Testing
import Vision
@testable import LarGamesCore

private actor MockWorkspaceBridge: WorkspaceSessionBridge {
    var openedURLs: [URL] = []
    var runningPIDsByBundle: [String: Int32] = [:]
    var onAppLaunched: (@Sendable (String?, Int32) -> Void)?
    var onAppTerminated: (@Sendable (String?, Int32) -> Void)?
    var onSystemWillSleep: (@Sendable (Date) -> Void)?
    var onSystemDidWake: (@Sendable (Date) -> Void)?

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
        onSystemWillSleep: @escaping @Sendable (Date) -> Void,
        onSystemDidWake: @escaping @Sendable (Date) -> Void
    ) async {
        self.onAppLaunched = onAppLaunched
        self.onAppTerminated = onAppTerminated
        self.onSystemWillSleep = onSystemWillSleep
        self.onSystemDidWake = onSystemDidWake
    }

    func fireWillSleep(at date: Date) {
        onSystemWillSleep?(date)
    }

    func fireDidWake(at date: Date) {
        onSystemDidWake?(date)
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

        // Precedence: Sanitized Host Baseline < Runner Defaults < Bundled < User < Override < Runner-Owned Last
        let fakeHost: [String: String] = [
            "HOME": "/Users/testuser",
            "TMPDIR": "/tmp/test-tmp",
            "PATH": "/usr/bin:/bin",
            "USER": "testuser",
            "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib",
            "WINEPREFIX": "/tmp/host-wine",
            "SDL_DYNAMIC_API": "/tmp/evil-sdl.dylib",
        ]
        let merged = try EnvironmentAllowlist.mergeEnvironment(
            hostEnvironment: fakeHost,
            runnerDefaults: ["WINEMSYNC": "0", "WINEDEBUG": "-all"],
            bundledProfileEnv: ["WINEMSYNC": "1", "VKD3D_FEATURE_LEVEL": "12_0"],
            userProfileEnv: ["VKD3D_FEATURE_LEVEL": "12_1"],
            overrideEnv: ["WINEDLLOVERRIDES": "d3d11=n,b", "MTL_HUD_ENABLED": "1"],
            runnerOwnedLast: ["WINEPREFIX": "/isolated/prefix", "WINELOADER": "/signed/wine", "LAR_SESSION_ID": "sess-1"]
        )
        #expect(merged["HOME"] == "/Users/testuser")
        #expect(merged["TMPDIR"] == "/tmp/test-tmp")
        #expect(merged["PATH"] == "/usr/bin:/bin")
        #expect(merged["USER"] == "testuser")
        #expect(merged["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(merged["SDL_DYNAMIC_API"] == nil)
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
            let menuBar = DisplayPolicyEngine.resolve(requested: .fullscreenWithMenuBar, runnerID: runner)
            if runner == .retroArch {
                #expect(menuBar.support == .supported)
                #expect(menuBar.note == nil)
            } else {
                #expect(menuBar.support == .approximate)
                #expect(menuBar.note != nil)
            }
        }
        #expect(DisplayPolicyEngine.support(for: .desktopWindow, runnerID: .retroArch) == .supported)
        #expect(DisplayPolicyEngine.support(for: .desktopWindow, runnerID: .dolphin) == .supported)
        #expect(DisplayPolicyEngine.support(for: .desktopWindow, runnerID: .ppsspp) == .supported)
        #expect(DisplayPolicyEngine.support(for: .desktopWindow, runnerID: .windowsProton) == .approximate)
        #expect(DisplayPolicyEngine.support(for: .desktopWindow, runnerID: .nativeMacOS) == .approximate)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .nativeMacOS) == .approximate)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .windowsProton) == .approximate)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .retroArch) == .supported)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .dolphin) == .supported)
        #expect(DisplayPolicyEngine.support(for: .couchFullscreen, runnerID: .ppsspp) == .supported)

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
            if case let .ready(_, resolvedPath, source, isVerified) = status {
                #expect(source == .externalProtium)
                #expect(isVerified == true)
                #expect(resolvedPath.contains("Protium.app"))
            } else {
                Issue.record("Expected local Protium runtime to verify cleanly, got \(status)")
            }
        }

        // Ad-hoc spoofed Team ID binary MUST be rejected by SystemCodeSignVerifier (-R anchor apple generic)
        let spoofBin = root.appendingPathComponent("spoof-wine")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: spoofBin)
        let spoofSign = Process()
        spoofSign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        spoofSign.arguments = ["--force", "--sign", "-", "--identifier", "com.spoof.wine", "--team-identifier", RuntimeManager.protiumExpectedTeamID, spoofBin.path]
        spoofSign.standardOutput = FileHandle.nullDevice
        spoofSign.standardError = FileHandle.nullDevice
        try spoofSign.run()
        spoofSign.waitUntilExit()
        let realVerifier = SystemCodeSignVerifier()
        let spoofResult = await realVerifier.verifyBinary(
            atPath: spoofBin.path,
            expectedTeamID: RuntimeManager.protiumExpectedTeamID,
            requiredEntitlements: []
        )
        #expect(!spoofResult.isValid)

        // Missing lsteamclient.so MUST fail resolveWindowsProtonRuntime (never silently skipped!)
        let incompleteProton = root.appendingPathComponent("incomplete-proton", isDirectory: true)
        try FileManager.default.createDirectory(at: incompleteProton.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: incompleteProton.appendingPathComponent("bin/wine"))
        try Data("x".utf8).write(to: incompleteProton.appendingPathComponent("bin/wineserver"))
        let incompleteMgr = RuntimeManager(
            paths: paths,
            hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true),
            codeSignVerifier: AlwaysPassCodeSignVerifier(),
            protiumRuntimeOverridePath: incompleteProton.path
        )
        let incompleteStatus = await incompleteMgr.resolveWindowsProtonRuntime()
        if case .invalidSignature = incompleteStatus {
            // Expected!
        } else {
            Issue.record("Expected invalidSignature when lsteamclient.so is missing, got \(incompleteStatus)")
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

        // Managed emulator install via symlinked `current` resolves & reference-counted nested pinning protects `<version>`!
        let emuSrc = root.appendingPathComponent("emu-src", isDirectory: true)
        let appMacOS = emuSrc.appendingPathComponent("PPSSPP.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: appMacOS, withIntermediateDirectories: true)
        let fakeBin = appMacOS.appendingPathComponent("PPSSPP")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin.path)
        let emuArchive = root.appendingPathComponent("ppsspp.tar.gz")
        try createTarGz(from: emuSrc, to: emuArchive)
        let emuSHA = try RuntimeManager.sha256Hex(ofFileAt: emuArchive)
        _ = try await manager.installVerifiedArchive(archiveURL: emuArchive, expectedSHA256: emuSHA, runtimeID: "ppsspp", version: "1.18.0")
        let resolvedEmu = await manager.resolveEmulatorApp(names: ["PPSSPP"], managedID: "ppsspp")
        if case let .ready(_, appPath, source, verified) = resolvedEmu {
            #expect(source == .managed)
            #expect(verified == false)
            #expect(appPath.contains("/ppsspp/1.18.0/PPSSPP.app"))
            // Two concurrent sessions pin nested `.app`; first exiting does NOT unpin the second!
            await manager.pinRuntimePath(appPath, sessionID: "s1")
            await manager.pinRuntimePath(appPath, sessionID: "s2")
            await manager.unpinRuntimePath(appPath, sessionID: "s1")
            await #expect(throws: RuntimeManagerError.runtimeInUse("ppsspp")) {
                try await manager.installVerifiedArchive(archiveURL: emuArchive, expectedSHA256: emuSHA, runtimeID: "ppsspp", version: "1.18.0")
            }
            await manager.unpinRuntimePath(appPath, sessionID: "s2")
        } else {
            Issue.record("Expected managed PPSSPP.app to resolve through symlinked current, got \(resolvedEmu)")
        }

        // Pinning `current` (resolves to 1.0) blocks overwriting 1.0!
        await manager.pinRuntimePath(paths.runtimesDirectory.appendingPathComponent("demo-rt/current").path, sessionID: "s-demo")
        await #expect(throws: RuntimeManagerError.runtimeInUse("demo-rt")) {
            try await manager.installVerifiedArchive(
                archiveURL: archiveV1,
                expectedSHA256: shaV1,
                runtimeID: "demo-rt",
                version: "1.0"
            )
        }
        await manager.unpinRuntimePath(installedV1.path, sessionID: "s-demo")

        // Zip-slip: 2-hop dangling symlink chain (`a/hop1 -> ..` + `a/escape -> hop1/../outside`) MUST be blocked!
        let evilSrc = root.appendingPathComponent("evil-src", isDirectory: true)
        let evilSub = evilSrc.appendingPathComponent("a", isDirectory: true)
        try FileManager.default.createDirectory(at: evilSub, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: evilSub.appendingPathComponent("hop1").path,
            withDestinationPath: ".."
        )
        try FileManager.default.createSymbolicLink(
            atPath: evilSub.appendingPathComponent("escape").path,
            withDestinationPath: "hop1/../nonexistent-outside-target"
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
        // 4. 2-hop dangling symlink chain escaping prefix via `hop1 -> ../../..` + `chain -> hop1/../outside-dangling`
        try FileManager.default.createSymbolicLink(
            atPath: userDir.appendingPathComponent("hop1").path,
            withDestinationPath: "../../.."
        )
        try FileManager.default.createSymbolicLink(
            atPath: userDir.appendingPathComponent("ChainEscape").path,
            withDestinationPath: "hop1/../nonexistent-outside-dangling"
        )
        // 5. Safe internal symlink staying inside prefix
        try FileManager.default.createDirectory(at: userDir.appendingPathComponent("LocalData"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: userDir.appendingPathComponent("SafeAlias").path,
            withDestinationPath: "LocalData"
        )

        let replaced = try WinePrefixIsolator.isolatePrefix(at: prefix)
        #expect(replaced == 4)

        // Verify all 4 replaced entries are now real directories (NOT symlinks)
        for rel in [
            "drive_c/users/steamuser/Documents",
            "drive_c/users/steamuser/Desktop",
            "drive_c/users/steamuser/AppData/Roaming/LeakedSaves",
            "drive_c/users/steamuser/ChainEscape",
        ] {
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

        // Effective RetroArch save directories honor custom external paths & `~` expansion + per-core `.opt` seeding!
        let customSaveCfg = root.appendingPathComponent("config/retroarch.cfg")
        let coreOptDir = root.appendingPathComponent("config/Snes9x", isDirectory: true)
        try FileManager.default.createDirectory(at: coreOptDir, withIntermediateDirectories: true)
        try "snes9x_aspect = \"4:3\"\n".write(to: coreOptDir.appendingPathComponent("Snes9x.opt"), atomically: true, encoding: .utf8)
        try """
        savefile_directory = "/Volumes/PORTABLE/Emulation/Saves/RetroArch"
        savestate_directory = "~/CustomStates"
        """.write(to: customSaveCfg, atomically: true, encoding: .utf8)

        let resolvedDirs = RetroArchConfigIsolator.resolveEffectiveSaveDirectories(
            userBaseConfigURL: customSaveCfg,
            userRetroArchRoot: root,
            romURL: root.appendingPathComponent("Chrono.sfc"),
            homeDirectoryPath: "/Users/example"
        )
        #expect(resolvedDirs.savesDir == "/Volumes/PORTABLE/Emulation/Saves/RetroArch")
        #expect(resolvedDirs.statesDir == "/Users/example/CustomStates")

        let seeded = try RetroArchConfigIsolator.prepareSessionConfig(
            sessionID: "sess-ra-opt",
            ephemeralRunRoot: runRoot,
            userBaseConfigURL: customSaveCfg,
            userCoreOptionsURL: userCoreOpts,
            displayPolicy: .desktopWindow,
            credentialHandoff: nil
        )
        #expect(FileManager.default.fileExists(atPath: seeded.savedConfigsDirectory.appendingPathComponent("Snes9x/Snes9x.opt").path))
    }

    @Test("RetroArch per-core overrides and shader presets are kept, without the keys Lar Games manages")
    func testRetroArchCoreOverrides() throws {
        let root = try makeTempDir("retroarch-overrides")
        defer { try? FileManager.default.removeItem(at: root) }
        let coreDir = root.appendingPathComponent("config/Snes9x", isDirectory: true)
        let shader = root.appendingPathComponent("shaders/crt.slangp")
        try FileManager.default.createDirectory(at: coreDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shader.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "shaders = 0".write(to: shader, atomically: true, encoding: .utf8)
        try """
        video_driver = "glcore"
        video_fullscreen = "true"
        cheevos_token = "secret"
        savefile_directory = "/elsewhere"
        #include "more.cfg"
        """.write(to: coreDir.appendingPathComponent("Snes9x.cfg"), atomically: true, encoding: .utf8)
        try "#reference \"../../shaders/crt.slangp\"\nname = \"CRT\""
            .write(to: coreDir.appendingPathComponent("Snes9x.slangp"), atomically: true, encoding: .utf8)

        let result = try RetroArchConfigIsolator.prepareSessionConfig(
            sessionID: "overrides",
            ephemeralRunRoot: root.appendingPathComponent("RunTmp", isDirectory: true),
            userBaseConfigURL: root.appendingPathComponent("config/retroarch.cfg"),
            userCoreOptionsURL: root.appendingPathComponent("config/options.cfg"),
            displayPolicy: .desktopWindow,
            credentialHandoff: nil
        )
        let seeded = result.savedConfigsDirectory.appendingPathComponent("Snes9x", isDirectory: true)
        let override = try String(contentsOf: seeded.appendingPathComponent("Snes9x.cfg"), encoding: .utf8)
        #expect(override == "video_driver = \"glcore\"")
        let preset = try String(contentsOf: seeded.appendingPathComponent("Snes9x.slangp"), encoding: .utf8)
        #expect(preset == "#reference \"\(shader.standardizedFileURL.path)\"\nname = \"CRT\"")
    }

    @Test("A half-finished Windows setup is repaired before launch, keeping the files already there")
    func testWinePrefixRepair() async throws {
        let root = try makeTempDir("wine-repair")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let prefix = root.appendingPathComponent("prefix", isDirectory: true)
        let runtime = root.appendingPathComponent("runtime", isDirectory: true)
        func put(_ base: URL, _ path: String, _ text: String = "") throws {
            let url = base.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try put(runtime, "lib/wine/i386-windows/kernel32.dll")
        // Like Wine, skips setup while its marker exists.
        try put(runtime, "bin/wine", """
        #!/bin/sh
        echo run >> "$WINEPREFIX/runs"
        [ -n "$FAIL" ] && exit 1
        [ -e "$WINEPREFIX/.update-timestamp" ] && exit 0
        mkdir -p "$WINEPREFIX/drive_c/windows/syswow64"
        touch "$WINEPREFIX/drive_c/windows/syswow64/kernel32.dll" "$WINEPREFIX/.update-timestamp"
        """)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runtime.appendingPathComponent("bin/wine").path)
        try put(prefix, "system.reg")
        try put(prefix, ".update-timestamp")
        try put(prefix, "drive_c/windows/system32/kernel32.dll")
        try put(prefix, "drive_c/users/steamuser/save.dat", "progress")
        let environment = ["WINEPREFIX": prefix.path, "PATH": "/usr/bin:/bin"]

        #expect(WinePrefixPreparer.needsSetup(prefixURL: prefix, runtimeURL: runtime))
        await #expect(throws: RunnerError.self) {
            try await WinePrefixPreparer.prepare(
                prefixURL: prefix, runtimeURL: runtime, environment: environment.merging(["FAIL": "1"]) { $1 }
            )
        }
        #expect(WinePrefixPreparer.needsSetup(prefixURL: prefix, runtimeURL: runtime))

        for _ in 0..<2 {
            try await WinePrefixPreparer.prepare(prefixURL: prefix, runtimeURL: runtime, environment: environment)
        }
        #expect(!WinePrefixPreparer.needsSetup(prefixURL: prefix, runtimeURL: runtime))
        #expect(try String(contentsOf: prefix.appendingPathComponent("drive_c/users/steamuser/save.dat"), encoding: .utf8) == "progress")
        // One failed run, one repair, and nothing once the prefix is healthy.
        #expect(try String(contentsOf: prefix.appendingPathComponent("runs"), encoding: .utf8) == "run\nrun\n")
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

        // Concurrent double-launch race check: ONLY ONE succeeds, the second throws and cleans up its RunTmp dir!
        let raceEphem = paths.ephemeralRunDirectory.appendingPathComponent("sess-race-loser", isDirectory: true)
        try FileManager.default.createDirectory(at: raceEphem, withIntermediateDirectories: true)
        try Data("ephemeral-token".utf8).write(to: raceEphem.appendingPathComponent("retroarch.cfg"))
        let plan1Dup = LaunchPlan(
            sessionID: "sess-race-loser",
            gameID: g1ID,
            installationID: inst1ID,
            runnerID: .retroArch,
            action: .spawnProcess(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["15"], workingDirectory: root, environment: [:]),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            ephemeralSessionDirectory: raceEphem,
            protectedSaveRoots: [sharedSaveRoot]
        )
        async let launchA: Result<ActiveSessionState, any Error> = {
            do { return .success(try await monitor.launch(plan: plan1)) } catch { return .failure(error) }
        }()
        async let launchB: Result<ActiveSessionState, any Error> = {
            do { return .success(try await monitor.launch(plan: plan1Dup)) } catch { return .failure(error) }
        }()
        let (resA, resB) = await (launchA, launchB)
        let successes = [resA, resB].filter { if case .success = $0 { return true }; return false }
        let failures = [resA, resB].filter { if case .failure = $0 { return true }; return false }
        #expect(successes.count == 1)
        #expect(failures.count == 1)
        if case .failure = resB {
            // Rejected launch MUST immediately delete its ephemeral RunTmp directory!
            #expect(!FileManager.default.fileExists(atPath: raceEphem.path))
        }
        #expect(await monitor.isGameLocked(g1ID))
        #expect(await monitor.isSaveContainerLocked(sharedSaveRoot))
        // Symlink alias and nested subdirectory of locked save root MUST also report locked!
        let symlinkAlias = root.appendingPathComponent("save-alias")
        try FileManager.default.createDirectory(atPath: sharedSaveRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symlinkAlias.path, withDestinationPath: sharedSaveRoot)
        #expect(await monitor.isSaveContainerLocked(symlinkAlias.path))
        #expect(await monitor.isSaveContainerLocked(sharedSaveRoot + "/nested-slot"))

        // Launch of g2 sharing `sharedSaveRoot` (via symlink alias!) rejected!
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
            protectedSaveRoots: [symlinkAlias.path]
        )
        await #expect(throws: RunnerError.self) {
            try await monitor.launch(plan: plan2)
        }

        // Simulate 120s play + 90s system sleep -> net duration should be 30s AND sleep persists to SQLite on wake!
        clock.advance(by: 20)
        await mockWorkspace.fireWillSleep(at: clock.now())
        try await Task.sleep(for: .milliseconds(30))
        clock.advance(by: 90)
        await mockWorkspace.fireDidWake(at: clock.now())
        try await Task.sleep(for: .milliseconds(40))
        clock.advance(by: 10)

        let activeSessionID = (try? resA.get().sessionID) ?? (try? resB.get().sessionID) ?? sessionID1
        await monitor.stopSession(gameID: g1ID)
        for _ in 0..<50 {
            if !(await monitor.isGameLocked(g1ID)) { break }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(!(await monitor.isGameLocked(g1ID)))
        #expect(!(await monitor.isSaveContainerLocked(sharedSaveRoot)))
        #expect(!FileManager.default.fileExists(atPath: ephemDir1.path))

        let sessions = try await repo.fetchPlaySessions(gameID: g1ID)
        let finished = try #require(sessions.first { $0.id == activeSessionID })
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
        // Dead session from 3 days ago with updatedAt = startedAt + 600s and 120s sleep MUST record 480s (NOT 72h!)
        let threeDaysAgo = clock.now().addingTimeInterval(-3 * 86_400)
        try await repo.insertPlaySession(PlaySessionRecord(
            id: "sess-dead-orphan",
            gameID: g2ID,
            runnerID: .retroArch,
            startedAt: threeDaysAgo,
            sleepExcludedSeconds: 120,
            status: .running,
            launchStrategy: .childProcess,
            trackedPID: 999_991,
            trackedPIDStartTime: 100.0,
            updatedAt: threeDaysAgo.addingTimeInterval(600)
        ))

        let monitor2 = ProcessSessionMonitor(
            repository: repo,
            runtimeManager: rtManager,
            paths: paths,
            workspace: mockWorkspace,
            nowProvider: { clock.now() }
        )
        await monitor2.startupReconcile()

        // Survivor reattached & runtime pinned; dead orphan finalized with accurate 480s duration & ephemeral dir swept!
        #expect(await monitor2.isGameLocked(g1ID))
        #expect(await rtManager.isRuntimePathPinned(pinnedPath))
        #expect(FileManager.default.fileExists(atPath: survivorEphem.path))
        #expect(!FileManager.default.fileExists(atPath: orphanEphem.path))

        let deadRow = try #require((try await repo.fetchPlaySessions(gameID: g2ID)).first { $0.id == "sess-dead-orphan" })
        #expect(deadRow.status == .interrupted)
        #expect(deadRow.durationSeconds == 480)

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

    // MARK: 9. Live WineServer Restart Reattachment, Nested BundleID, Emulator Flags & Resilient Profiles

    @Test("Startup reattaches live wineserver on dead launcher PID, resolves nested bundleID, and merges user overrides into emulator runners")
    func testWineServerReattachmentAndProfileLayering() async throws {
        let root = try makeTempDir("ws-reattach")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)

        // 1. Resilient user compatibility-overrides.json (omitting optional launchArgs/envVars) merges into PPSSPP & Dolphin!
        try FileManager.default.createDirectory(at: paths.compatibilityOverridesURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let userOverridesJSON = """
        [
          {"id":"user-psp-1","canonicalKey":"rom:psp:hash1","title":"Crisis Core","envVars":{"MTL_HUD_ENABLED":"1"}}
        ]
        """
        try Data(userOverridesJSON.utf8).write(to: paths.compatibilityOverridesURL)
        let profileStore = CompatibilityProfileStore(userOverridesURL: paths.compatibilityOverridesURL)
        let pspGame = GameRecord(canonicalKey: "rom:psp:hash1", title: "Crisis Core", source: .rom, platformSystem: .psp)
        let merged = try #require(profileStore.mergedProfile(for: pspGame))
        #expect(merged.envVars["MTL_HUD_ENABLED"] == "1")
        #expect(merged.launchArgs.isEmpty)

        // Fake PPSSPP.app & Dolphin.app + ROMs to verify `--windowed --xres --yres`, `RenderWindow*`, and sanitized host env!
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let ppssppBin = appsDir.appendingPathComponent("PPSSPPSDL.app/Contents/MacOS/PPSSPPSDL")
        let dolphinBin = appsDir.appendingPathComponent("Dolphin.app/Contents/MacOS/Dolphin")
        try FileManager.default.createDirectory(at: ppssppBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dolphinBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        for b in [ppssppBin, dolphinBin] {
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: b)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: b.path)
        }
        let pspROM = root.appendingPathComponent("cc.iso")
        let gcROM = root.appendingPathComponent("windwaker.iso")
        try Data("rom".utf8).write(to: pspROM)
        try Data("rom".utf8).write(to: gcROM)

        let rtMgr = RuntimeManager(paths: paths, applicationsDirectory: appsDir)
        let metrics = DisplayScreenMetrics(width: 1728, height: 1117, originX: 0, originY: 0, menuBarHeight: 37)
        let ppssppRunner = PPSSPPRunner(runtimeManager: rtMgr, paths: paths, profileStore: profileStore, screenMetricsProvider: { metrics })
        let pspPlan = try await ppssppRunner.prepareLaunch(
            game: pspGame,
            installation: GameInstallation(gameID: pspGame.id, buildVariant: .rom, installOwner: .user, installPath: pspROM.path),
            displayPolicy: .fullscreenWithMenuBar,
            profile: nil,
            override: nil,
            credentialHandoff: nil
        )
        if case let .spawnProcess(_, args, _, env) = pspPlan.action {
            #expect(args.contains("--windowed"))
            if let cfgArg = args.first(where: { $0.hasPrefix("--appendconfig=") }) {
                let cfgPath = String(cfgArg.dropFirst("--appendconfig=".count))
                let ini = try String(contentsOfFile: cfgPath, encoding: .utf8)
                #expect(ini.contains("FullScreen = False"))
                #expect(ini.contains("WindowY = 37"))
                #expect(ini.contains("WindowWidth = 1728"))
                #expect(ini.contains("WindowHeight = 1080"))
            } else {
                Issue.record("Expected --appendconfig=<path> single-argument flag for PPSSPP 1.19+/2.x compatibility")
            }
            #expect(pspPlan.ephemeralSessionDirectory != nil)
            #expect(env["MTL_HUD_ENABLED"] == "1")
            #expect(env["HOME"] != nil)
        } else {
            Issue.record("Expected spawnProcess for PPSSPP")
        }

        let gcGame = GameRecord(canonicalKey: "rom:gc:hash1", title: "Wind Waker", source: .rom, platformSystem: .gameCube)
        let dolphinRunner = DolphinRunner(runtimeManager: rtMgr, profileStore: profileStore, screenMetricsProvider: { metrics })
        let gcPlan = try await dolphinRunner.prepareLaunch(
            game: gcGame,
            installation: GameInstallation(gameID: gcGame.id, buildVariant: .rom, installOwner: .user, installPath: gcROM.path),
            displayPolicy: .fullscreenWithMenuBar,
            profile: nil,
            override: nil,
            credentialHandoff: nil
        )
        if case let .spawnProcess(_, args, _, env) = gcPlan.action {
            #expect(args.contains("Dolphin.Display.Fullscreen=False"))
            #expect(args.contains("Dolphin.Display.RenderToMain=False"))
            #expect(args.contains("Dolphin.Display.RenderWindowAutoSize=False"))
            #expect(args.contains("Dolphin.Display.RenderWindowWidth=1728"))
            #expect(args.contains("Dolphin.Display.RenderWindowHeight=1080"))
            #expect(env["HOME"] != nil)
        } else {
            Issue.record("Expected spawnProcess for Dolphin")
        }

        // 2. NativeMacOSRunner resolves CFBundleIdentifier from nested `<Game>.app/Contents/MacOS/<Binary>`
        let nestedApp = root.appendingPathComponent("SteamGame/Hades.app")
        let nestedBin = nestedApp.appendingPathComponent("Contents/MacOS/Hades")
        try FileManager.default.createDirectory(at: nestedBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: nestedBin)
        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.supergiantgames.Hades</string></dict></plist>
        """
        try Data(infoPlist.utf8).write(to: nestedApp.appendingPathComponent("Contents/Info.plist"))
        let nativeRunner = NativeMacOSRunner(hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true))
        let hadesGame = GameRecord(canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS, steamAppID: 1145360)
        let hadesPlan = try await nativeRunner.prepareLaunch(
            game: hadesGame,
            installation: GameInstallation(
                gameID: hadesGame.id,
                buildVariant: .macOS,
                installOwner: .steam,
                installPath: root.appendingPathComponent("SteamGame").path,
                executablePath: nestedBin.path
            ),
            displayPolicy: .desktopWindow,
            profile: nil,
            override: nil,
            credentialHandoff: nil
        )
        #expect(hadesPlan.trackedBundleID == "com.supergiantgames.Hades")

        // 3. Real live `wineserver` restart reattachment via F_GETLK when launcher PID is dead!
        let realWS = RuntimeManager.protiumRuntimeDefaultPath + "/bin/wineserver"
        if FileManager.default.isExecutableFile(atPath: realWS) {
            let prefixDir = root.appendingPathComponent("wine-reattach-prefix", isDirectory: true)
            try FileManager.default.createDirectory(at: prefixDir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: prefixDir.path)

            let startWS = Process()
            startWS.executableURL = URL(fileURLWithPath: realWS)
            startWS.arguments = ["-p10"]
            var wsEnv = EnvironmentAllowlist.sanitizedHostEnvironment()
            wsEnv["WINEPREFIX"] = prefixDir.path
            startWS.environment = wsEnv
            startWS.standardOutput = FileHandle.nullDevice
            startWS.standardError = FileHandle.nullDevice
            try startWS.run()
            startWS.waitUntilExit()

            defer {
                let killWS = Process()
                killWS.executableURL = URL(fileURLWithPath: realWS)
                killWS.arguments = ["-k"]
                killWS.environment = wsEnv
                killWS.standardOutput = FileHandle.nullDevice
                killWS.standardError = FileHandle.nullDevice
                try? killWS.run()
                killWS.waitUntilExit()
            }

            let db = try SQLiteDatabase(path: paths.databaseURL.path)
            let repo = LibraryRepository(database: db)
            let winGame = GameRecord(canonicalKey: "steam:1245620", title: "ELDEN RING", source: .steam, platformSystem: .windows, steamAppID: 1245620)
            try await repo.reconcileDiscoveredItems([
                DiscoveredGameItem(
                    canonicalKey: winGame.canonicalKey,
                    title: winGame.title,
                    source: .steam,
                    platformSystem: .windows,
                    steamAppID: 1245620,
                    buildVariant: .windows,
                    installOwner: .lar,
                    installPath: root.path
                ),
            ], scannedScopes: [])
            let storedID = try #require((try await repo.fetchLibraryGames()).first?.game.id)
            let prefixSaveRoot = prefixDir.appendingPathComponent("drive_c/users").path

            try await repo.insertPlaySession(PlaySessionRecord(
                id: "sess-ws-live",
                gameID: storedID,
                runnerID: .windowsProton,
                startedAt: Date().addingTimeInterval(-3),
                status: .running,
                launchStrategy: .winePrefix,
                trackedPID: 999_992, // Dead launcher PID!
                trackedPIDStartTime: 100.0,
                trackedWinePrefix: prefixDir.path,
                protectedSaveRoots: [prefixSaveRoot]
            ))

            let monitor = ProcessSessionMonitor(
                repository: repo,
                runtimeManager: RuntimeManager(paths: paths, hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true)),
                paths: paths
            )
            await monitor.startupReconcile()

            // Even with a dead launcher PID, live wineserver MUST be reattached and save locks MUST stay held!
            #expect(await monitor.isGameLocked(storedID))
            #expect(await monitor.isSaveContainerLocked(prefixSaveRoot))

            // Stopping the session runs `wineserver -k` (~2.3s graceful shutdown) and keeps locks held until wineserver exits!
            await monitor.stopSession(gameID: storedID)
            #expect(await monitor.isGameLocked(storedID))
            #expect(await monitor.isSaveContainerLocked(prefixSaveRoot))
            for _ in 0..<240 {
                if !(await monitor.isGameLocked(storedID)) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(!(await monitor.isGameLocked(storedID)))
            #expect(!(await monitor.isSaveContainerLocked(prefixSaveRoot)))
        }
    }

    // MARK: 10. Real 29x29 Steam QR Parser + Vision Decode, Pre-Cancel No-Spawn, Tilde Save Path & RetroArch Cleanup

    @Test("DepotQRParser decodes real 29x29 Steam QR blocks (both full and inverted half-block), pre-cancelled install never spawns, and tilde save paths expand")
    func testQRParsingPreCancelAndSavePathExpansion() async throws {
        let root = try makeTempDir("qr-cancel")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)

        // 1. Generate a real 29x29+ Steam-length QR code via CoreImage, serialize to BOTH full-block and inverted half-block text,
        //    parse with DepotQRParser, render dark-on-white, and verify Apple Vision decodes the exact Steam URL!
        let payload = "https://s.team/q/1/12345678901234567890"
        let qrFilter = try #require(CIFilter(name: "CIQRCodeGenerator"))
        qrFilter.setValue(Data(payload.utf8), forKey: "inputMessage")
        qrFilter.setValue("M", forKey: "inputCorrectionLevel")
        let ciImage = try #require(qrFilter.outputImage)
        let ciCtx = CIContext()
        let cgQR = try #require(ciCtx.createCGImage(ciImage, from: ciImage.extent))
        let w = cgQR.width
        let h = cgQR.height
        #expect(w >= 29 && h >= 29)

        var rawPixels = [UInt8](repeating: 255, count: w * h)
        let grayCtx = try #require(CGContext(
            data: &rawPixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        grayCtx.draw(cgQR, in: CGRect(x: 0, y: 0, width: w, height: h))
        let isDark: (Int, Int) -> Bool = { r, c in rawPixels[r * w + c] < 128 }

        // Variant A: Full-block `██`/`  ` with 2-module quiet zone
        var fullLines = ["Connecting to Steam3...", "Use the Steam Mobile App to sign in:"]
        let qz = 2
        for r in -qz..<(h + qz) {
            var line = ""
            for c in -qz..<(w + qz) {
                let dark = (r >= 0 && r < h && c >= 0 && c < w) ? isDark(r, c) : false
                line += dark ? "██" : "  "
            }
            fullLines.append(line)
        }

        // Variant B: Inverted half-block (`█` = light quiet zone, ` ` = dark module, typical of dark terminals!)
        var halfLines = ["Scan QR:"]
        let totalH = h + qz * 2
        let totalW = w + qz * 2
        let isLightAt: (Int, Int) -> Bool = { rr, cc in
            let r = rr - qz
            let c = cc - qz
            guard r >= 0 && r < h && c >= 0 && c < w else { return true }
            return !isDark(r, c)
        }
        for rr in stride(from: 0, to: totalH, by: 2) {
            var line = ""
            for cc in 0..<totalW {
                let topLight = isLightAt(rr, cc)
                let botLight = (rr + 1 < totalH) ? isLightAt(rr + 1, cc) : true
                switch (topLight, botLight) {
                case (true, true): line.append("█")
                case (true, false): line.append("▀")
                case (false, true): line.append("▄")
                case (false, false): line.append(" ")
                }
            }
            halfLines.append(line)
        }

        // Variant C: Zero-quiet-zone normal full-block QR with ANSI escapes (must NOT falsely invert!)
        var noQuietLines = ["\u{1B}[32mScan now:\u{1B}[0m"]
        for r in 0..<h {
            var line = "\u{1B}[0m"
            for c in 0..<w {
                line += isDark(r, c) ? "██" : "  "
            }
            noQuietLines.append(line)
        }

        var referenceMatrix: DepotQRParser.QRMatrix?
        for (idx, variantLines) in [fullLines, halfLines, noQuietLines].enumerated() {
            let matrix = try #require(DepotQRParser.extractQRMatrix(from: variantLines))
            #expect(matrix.width >= 29 && matrix.height >= 29 && matrix.width == matrix.height)
            #expect(DepotQRParser.isAwaitingQRSignIn(lines: variantLines))
            #expect(DepotQRParser.isAwaitingQRSignIn(lines: variantLines + ["Waiting for Steam Mobile App confirmation..."]))
            #expect(!DepotQRParser.isAwaitingQRSignIn(lines: variantLines + ["Downloading depot 1245621 (24.50%)"]))

            if idx == 0 {
                referenceMatrix = matrix
                // Render dark-on-white CGImage with 4-module quiet zone and verify Apple Vision decodes the exact Steam URL once.
                let scale = 6
                let pad = 4
                let imgW = (matrix.width + pad * 2) * scale
                let imgH = (matrix.height + pad * 2) * scale
                let renderCtx = try #require(CGContext(
                    data: nil, width: imgW, height: imgH,
                    bitsPerComponent: 8, bytesPerRow: imgW * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                renderCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                renderCtx.fill(CGRect(x: 0, y: 0, width: imgW, height: imgH))
                renderCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
                for row in 0..<matrix.height {
                    let y = (matrix.height - 1 - row + pad) * scale
                    for col in 0..<matrix.width where matrix.modules[row][col] {
                        renderCtx.fill(CGRect(x: (col + pad) * scale, y: y, width: scale, height: scale))
                    }
                }
                let rendered = try #require(renderCtx.makeImage())
                let req = VNDetectBarcodesRequest()
                let handler = VNImageRequestHandler(cgImage: rendered, options: [:])
                try handler.perform([req])
                let decoded = req.results?.first?.payloadStringValue
                #expect(decoded == payload)
            } else {
                #expect(matrix.modules == referenceMatrix?.modules)
            }
        }

        // 1b. Live DepotDownloader raw QR stdout line MUST emit friendly waiting message, NOT "█████"!
        let qrEmitter = root.appendingPathComponent("qr-emitter.sh")
        try Data("#!/bin/sh\nprintf '████████████████████████████████\\n'\nexit 0\n".utf8).write(to: qrEmitter)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: qrEmitter.path)
        let qrInstaller = DepotDownloaderInstaller(depotDownloaderPath: qrEmitter.path, paths: paths)
        final class MsgBox: @unchecked Sendable {
            private let lock = NSLock()
            var messages: [String] = []
            func append(_ m: String) { lock.withLock { messages.append(m) } }
            func all() -> [String] { lock.withLock { messages } }
        }
        let msgBox = MsgBox()
        _ = try await qrInstaller.installDepot(appID: 999001, gameID: "g-qr", title: "QR Demo", buildVariant: .windows) { prog in
            msgBox.append(prog.message)
        }
        #expect(msgBox.all().contains("Waiting for Steam Mobile App QR confirmation…"))
        #expect(!msgBox.all().contains(where: { $0.contains("████") }))

        // 2. Pre-cancelled DepotDownloaderInstaller.installDepot MUST NOT spawn the binary OR create Library/Steam/<appID>!
        let markerFile = root.appendingPathComponent("should-not-exist.txt")
        let fakeDepot = root.appendingPathComponent("fake-depot.sh")
        try Data("#!/bin/sh\ntouch '\(markerFile.path)'\nexit 0\n".utf8).write(to: fakeDepot)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeDepot.path)
        let installer = DepotDownloaderInstaller(depotDownloaderPath: fakeDepot.path, paths: paths)

        let cancelledTask = Task<InstallOutcome?, any Error> {
            // Cancel before invoking installDepot
            withUnsafeCurrentTask { $0?.cancel() }
            return try await installer.installDepot(appID: 1245620, gameID: "g1", title: "Test", buildVariant: .windows) { _ in }
        }
        do {
            let outcome = try await cancelledTask.value
            #expect(outcome == .cancelled)
        } catch is CancellationError {
            // Expected!
        }
        #expect(!FileManager.default.fileExists(atPath: markerFile.path))
        #expect(!FileManager.default.fileExists(atPath: paths.applicationSupportRoot.appendingPathComponent("Library/Steam/1245620").path))

        // 3. Tilde expansion in customSavePaths across Native AND Switch runners!
        let nativeRunner = NativeMacOSRunner(hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true))
        let dummyGame = GameRecord(canonicalKey: "standalone:demo", title: "Demo", source: .standalone, platformSystem: .macOS)
        let dummyInstall = GameInstallation(gameID: dummyGame.id, buildVariant: .macOS, installOwner: .user, installPath: root.path)
        let tildeOverride = GameOverride(gameID: dummyGame.id, customSavePaths: ["~/MyCustomSaves"])
        let specs = try await nativeRunner.savePathSpecs(for: dummyGame, installation: dummyInstall, override: tildeOverride)
        let expectedPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MyCustomSaves").standardizedFileURL.path
        #expect(specs.first?.path == expectedPath)

        let switchRunner = SwitchRunner(runtimeManager: RuntimeManager(paths: paths))
        let switchGame = GameRecord(canonicalKey: "rom:switch:demo", title: "Switch Demo", source: .rom, platformSystem: .nintendoSwitch)
        let switchInst = GameInstallation(gameID: switchGame.id, buildVariant: .rom, installOwner: .user, installPath: root.appendingPathComponent("demo.nsp").path)
        let switchSpecs = try await switchRunner.savePathSpecs(for: switchGame, installation: switchInst, override: tildeOverride)
        #expect(switchSpecs.first?.path == expectedPath)

        // 4. RetroArchRunner invalid env override leaves ZERO orphaned RunTmp/<sessionId> directory!
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let raBin = appsDir.appendingPathComponent("RetroArch.app/Contents/MacOS/RetroArch")
        let raCores = root.appendingPathComponent("RA/cores", isDirectory: true)
        try FileManager.default.createDirectory(at: raBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: raCores, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: raBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: raBin.path)
        try Data("core".utf8).write(to: raCores.appendingPathComponent("snes9x_libretro.dylib"))
        let snesROM = root.appendingPathComponent("chrono.sfc")
        try Data("rom".utf8).write(to: snesROM)
        let raRunner = RetroArchRunner(
            runtimeManager: RuntimeManager(paths: paths, applicationsDirectory: appsDir),
            paths: paths,
            userConfigDirectory: root.appendingPathComponent("RA", isDirectory: true)
        )
        let badOverride = GameOverride(gameID: dummyGame.id, envVars: ["DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib"])
        let snesGame = GameRecord(canonicalKey: "rom:snes:1", title: "Chrono", source: .rom, platformSystem: .snes)
        let snesInst = GameInstallation(gameID: snesGame.id, buildVariant: .rom, installOwner: .user, installPath: snesROM.path)
        await #expect(throws: RunnerError.self) {
            _ = try await raRunner.prepareLaunch(
                game: snesGame,
                installation: snesInst,
                displayPolicy: .desktopWindow,
                profile: nil,
                override: badOverride,
                credentialHandoff: RunnerCredentialHandoff(retroAchievementsUsername: "u", retroAchievementsToken: "secret-token")
            )
        }
        let runTmpContents = (try? FileManager.default.contentsOfDirectory(atPath: paths.ephemeralRunDirectory.path)) ?? []
        #expect(runTmpContents.isEmpty)
    }

    @Test("All bundled CompatibilityProfiles and LudusaviManifestEntries are unique, valid, and strictly allowlisted")
    func testBundledCompatibilityProfilesAndLudusaviManifests() throws {
        let profiles = CompatibilityProfileStore.defaultBundledProfiles
        #expect(profiles.count >= 20)

        var seenProfileIDs: Set<String> = []
        var seenCanonicalKeys: Set<String> = []
        var seenProfileAppIDs: Set<Int> = []
        for profile in profiles {
            #expect(!profile.id.isEmpty)
            #expect(!profile.title.isEmpty)
            #expect(seenProfileIDs.insert(profile.id).inserted)
            if let key = profile.canonicalKey {
                #expect(seenCanonicalKeys.insert(key).inserted)
            }
            if let appID = profile.steamAppID {
                #expect(appID > 0)
                #expect(seenProfileAppIDs.insert(appID).inserted)
                if let key = profile.canonicalKey {
                    #expect(key == "steam:\(appID)")
                }
            }
            if profile.preferredBuild == .macOS {
                #expect(profile.runnerID == .nativeMacOS)
            } else if profile.preferredBuild == .windows {
                #expect(profile.runnerID == .windowsProton)
            }
            for (k, v) in profile.envVars {
                try EnvironmentAllowlist.validate(key: k, value: v)
                #expect(!EnvironmentAllowlist.runnerOwnedKeys.contains(k))
            }
        }

        let manifests = LudusaviManifestStore.curatedEntries
        #expect(manifests.count >= 20)

        let allowedPlaceholders = ["<winAppData>", "<winLocalAppData>", "<winDocuments>", "<home>", "<game>", "<xdgConfig>"]
        var seenManifestAppIDs: Set<Int> = []
        let dummyHome = URL(fileURLWithPath: "/Users/testuser", isDirectory: true)
        let dummyPaths = LarGamesPaths(applicationSupportRoot: URL(fileURLWithPath: "/tmp/lar-manifest-check", isDirectory: true))
        let store = LudusaviManifestStore(entries: manifests)

        for entry in manifests {
            #expect(entry.steamAppID > 0)
            #expect(!entry.title.isEmpty)
            #expect(seenManifestAppIDs.insert(entry.steamAppID).inserted)
            #expect(!entry.windowsPaths.isEmpty || !entry.macOSPaths.isEmpty)

            for rawTemplate in (entry.windowsPaths + entry.macOSPaths) {
                #expect(!rawTemplate.split(separator: "/").contains(".."))
                #expect(!rawTemplate.hasPrefix("/"))
                #expect(allowedPlaceholders.contains { rawTemplate.hasPrefix($0) })
            }

            let game = GameRecord(
                canonicalKey: "steam:\(entry.steamAppID)",
                title: entry.title,
                source: .steam,
                platformSystem: .macOS,
                steamAppID: entry.steamAppID
            )
            let gameInstallRoot = "/tmp/lar-games/\(entry.steamAppID)"
            let expectedPrefixRoot = dummyPaths.prefixesDirectory.appendingPathComponent(game.id, isDirectory: true).standardizedFileURL.path
            if !entry.windowsPaths.isEmpty {
                let winInst = GameInstallation(
                    gameID: game.id,
                    buildVariant: .windows,
                    installOwner: .lar,
                    installPath: gameInstallRoot
                )
                let expanded = store.expandPaths(for: game, installation: winInst, paths: dummyPaths, homeDirectory: dummyHome)
                #expect(expanded.specs.count == entry.windowsPaths.count)
                for spec in expanded.specs {
                    #expect(!spec.path.contains("<"))
                    #expect(!spec.path.contains(">"))
                    #expect(spec.path.hasPrefix(expectedPrefixRoot + "/") || spec.path.hasPrefix(gameInstallRoot + "/"))
                    #expect(spec.rootID.hasPrefix("ludusavi-windows-"))
                }
            }
            if !entry.macOSPaths.isEmpty {
                let macInst = GameInstallation(
                    gameID: game.id,
                    buildVariant: .macOS,
                    installOwner: .steam,
                    installPath: gameInstallRoot
                )
                let expanded = store.expandPaths(for: game, installation: macInst, paths: dummyPaths, homeDirectory: dummyHome)
                #expect(expanded.specs.count == entry.macOSPaths.count)
                for spec in expanded.specs {
                    #expect(!spec.path.contains("<"))
                    #expect(!spec.path.contains(">"))
                    #expect(spec.path.hasPrefix(dummyHome.path + "/") || spec.path.hasPrefix(gameInstallRoot + "/"))
                    #expect(spec.rootID.hasPrefix("ludusavi-macos-"))
                }
            }
        }
    }

    // MARK: 10. Steam QR Auth, MacGlantine Detection, Runtime Updates & Uninstall/Reinstall

    @Test("Steam QR auth uses MobileApp platform, handles empty pending, client_id rotation, refresh-only completion, and token expiry recovery")
    func testSteamQRAuthPollingRotationAndRefresh() async throws {
        let header = Data("{\"alg\":\"EdDSA\",\"typ\":\"JWT\"}".utf8).base64EncodedString()
        let freshPayload = Data("{\"sub\":\"76561198012345678\",\"exp\":4102444800}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let freshJWT = "\(header).\(freshPayload).sig"
        let expiredPayload = Data("{\"sub\":\"76561198012345678\",\"exp\":1000}".utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let expiredJWT = "\(header).\(expiredPayload).sig"

        #expect(SteamWebAPIClient.parseSteamID64FromJWT(freshJWT) == "76561198012345678")
        #expect(!SteamWebAPIClient.isJWTExpired(freshJWT))
        #expect(SteamWebAPIClient.isJWTExpired(expiredJWT))
        // Fail closed on malformed / missing-exp JWTs!
        #expect(SteamWebAPIClient.isJWTExpired("not-a-jwt"))

        final class PollSequence: @unchecked Sendable {
            private let lock = NSLock()
            private var pollIndex = 0
            private var refreshCalls = 0
            func nextPoll() -> Int {
                lock.lock(); defer { lock.unlock() }
                pollIndex += 1
                return pollIndex
            }
            func recordRefresh() -> Int {
                lock.lock(); defer { lock.unlock() }
                refreshCalls += 1
                return refreshCalls
            }
        }
        let seq = PollSequence()

        let mockClient = MockSteamHTTPClient { req in
            let url = req.url?.absoluteString ?? ""
            let bodyText = req.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
            if url.contains("BeginAuthSessionViaQR") {
                #expect(bodyText.contains("platform_type%22%3A3") || bodyText.contains("\"platform_type\":3"))
                // Use a high-bit uint64 (> Int64.max) just like ~50% of real Valve Steam QR sessions!
                let json = """
                {"response":{"client_id":"13964569031132167823","challenge_url":"https://s.team/q/1/13964569031132167823","request_id":"req/123==","interval":5}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            } else if url.contains("PollAuthSessionStatus") {
                let decodedBody = bodyText.removingPercentEncoding ?? bodyText
                let step = seq.nextPoll()
                switch step {
                case 1:
                    // MUST send 64-bit `client_id` strictly as a JSON string (never unquoted int!) and preserve `/`!
                    #expect(decodedBody.contains("\"client_id\":\"13964569031132167823\""))
                    #expect(decodedBody.contains("\"request_id\":\"req/123==\""))
                    // Empty response {} on HTTP 200 MUST be pending, NOT expired!
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"response\":{}}".utf8))
                case 2:
                    // client_id rotation even without new_challenge_url!
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"response\":{\"new_client_id\":\"14964569031132167899\"}}".utf8))
                default:
                    #expect(decodedBody.contains("\"client_id\":\"14964569031132167899\""))
                    // Refresh-only completion (no access_token in poll body -> client must call GenerateAccessTokenForApp!)
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"response\":{\"refresh_token\":\"\(freshJWT)\",\"account_name\":\"larplayer\"}}".utf8))
                }
            } else if url.contains("GenerateAccessTokenForApp") {
                let decodedBody = bodyText.removingPercentEncoding ?? bodyText
                #expect(decodedBody.contains("\"steamid\":\"76561198012345678\""))
                let n = seq.recordRefresh()
                if n <= 2 {
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"response\":{\"access_token\":\"\(freshJWT)\"}}".utf8))
                }
                return ArtworkHTTPResponse(statusCode: 401, headers: [:], data: Data())
            } else if url.contains("GetOwnedGames") {
                #expect(url.contains("access_token="))
                let json = """
                {"response":{"games":[{"appid":1145360,"name":"Hades","playtime_forever":180,"rtime_last_played":1700000000}]}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
        }

        let steam = SteamWebAPIClient(httpClient: mockClient)
        var challenge = try await steam.beginQRAuthSession()
        #expect(challenge.clientID == "13964569031132167823")

        // Poll 1: empty {} -> pending(nil)
        let poll1 = try await steam.pollQRAuthSession(challenge: challenge)
        #expect(poll1 == SteamQRPollOutcome.pending(updatedChallenge: nil))

        // Poll 2: client_id rotation without new_challenge_url
        let poll2 = try await steam.pollQRAuthSession(challenge: challenge)
        if case let .pending(updated?) = poll2 {
            #expect(updated.clientID == "14964569031132167899")
            #expect(updated.challengeURL == "https://s.team/q/1/13964569031132167823")
            challenge = updated
        } else {
            Issue.record("Expected client_id rotation")
        }

        // Poll 3: refresh-only response exchanges for access_token
        let poll3 = try await steam.pollQRAuthSession(challenge: challenge)
        if case let .completed(tokens) = poll3 {
            #expect(tokens.steamID64 == "76561198012345678")
            #expect(tokens.accessToken == freshJWT)
            let owned = try await steam.fetchOwnedGames(steamID64: tokens.steamID64, credential: .accessToken(tokens.accessToken))
            #expect(owned.count == 1)
            #expect(owned[0].lastPlayedAt == Date(timeIntervalSince1970: 1_700_000_000))
        } else {
            Issue.record("Expected completed Steam QR outcome")
        }

        // Verify AchievementsService.resolveSteamCredentialResult recovers when access_token is missing (refresh-only)
        // and reports .sessionExpired when refresh is rejected!
        let db = try SQLiteDatabase(path: ":memory:")
        let repo = LibraryRepository(database: db, deviceID: "test-dev")
        let refreshOnlySecrets = InMemorySecretStore(initial: [
            KeychainAccount.steamRefreshToken: freshJWT,
        ])
        let achSvc = AchievementsService(httpClient: mockClient, secretStore: refreshOnlySecrets, repository: repo)
        let recovered = await achSvc.resolveSteamCredentialResult(steamID64: "76561198012345678")
        #expect(recovered == AchievementsService.SteamCredentialResolution.available(.accessToken(freshJWT)))

        // Expire access token and trigger failing refresh (#3 -> HTTP 401) -> .sessionExpired
        try refreshOnlySecrets.setSecret(expiredJWT, forAccount: KeychainAccount.steamAccessToken)
        let expiredRes = await achSvc.resolveSteamCredentialResult(steamID64: "76561198012345678")
        #expect(expiredRes == AchievementsService.SteamCredentialResolution.sessionExpired)

        // Offline / network error during token refresh MUST return .temporarilyUnavailable (NEVER .sessionExpired)!
        let offlineClient = MockSteamHTTPClient { _ in
            throw URLError(.notConnectedToInternet)
        }
        let offlineAchSvc = AchievementsService(httpClient: offlineClient, secretStore: refreshOnlySecrets, repository: repo)
        let offlineRes = await offlineAchSvc.resolveSteamCredentialResult(steamID64: "76561198012345678")
        if case .temporarilyUnavailable = offlineRes {
            // Expected
        } else {
            Issue.record("Expected .temporarilyUnavailable when offline, got \(offlineRes)")
        }
    }

    @Test("MacGlantine detection prefers MacGlantine and builds glantine-cli launch arguments")
    func testMacGlantineDetectionAndLaunch() async throws {
        let root = try makeTempDir("macglantine")
        defer { try? FileManager.default.removeItem(at: root) }
        let appsDir = root.appendingPathComponent("Apps", isDirectory: true)
        let macOSDir = appsDir.appendingPathComponent("MacGlantine.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        for bin in ["glantine", "glantine-cli"] {
            let url = macOSDir.appendingPathComponent(bin)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let romURL = root.appendingPathComponent("zelda.nsp")
        try Data("nsp".utf8).write(to: romURL)

        let rtMgr = RuntimeManager(paths: LarGamesPaths(applicationSupportRoot: root), applicationsDirectory: appsDir)
        let switchRunner = SwitchRunner(runtimeManager: rtMgr)
        let switchStatus = await switchRunner.runtimeStatus()
        #expect(switchStatus.isReady)
        #expect(switchStatus.resolvedPath?.hasSuffix("MacGlantine.app") == true)

        let switchGame = GameRecord(canonicalKey: "rom:switch:h1", title: "Tears", source: .rom, platformSystem: .nintendoSwitch)
        let switchPlan = try await switchRunner.prepareLaunch(
            game: switchGame,
            installation: GameInstallation(gameID: switchGame.id, buildVariant: .rom, installOwner: .user, installPath: romURL.path),
            displayPolicy: .couchFullscreen,
            profile: nil,
            override: nil,
            credentialHandoff: nil
        )
        if case let .spawnProcess(exe, args, _, _) = switchPlan.action {
            #expect(exe.lastPathComponent == "glantine-cli")
            #expect(args == ["--fullscreen", "-g", romURL.path])
        } else {
            Issue.record("Expected spawnProcess for MacGlantine glantine-cli")
        }
    }

    @Test("RuntimeUpdateService compares semver, Dolphin hotfixes, and prereleases accurately")
    func testRuntimeVersionComparison() {
        #expect(RuntimeUpdateService.isNewerVersion("v0.3.3", than: "0.3.1"))
        #expect(RuntimeUpdateService.isNewerVersion("DepotDownloader_3.5.0", than: "3.4.0"))
        #expect(RuntimeUpdateService.isNewerVersion("2609b", than: "2609a"))
        #expect(RuntimeUpdateService.isNewerVersion("2609a", than: "2609"))
        #expect(RuntimeUpdateService.isNewerVersion("0.7.5b4", than: "0.7.5b3"))
        #expect(RuntimeUpdateService.isNewerVersion("0.7.5", than: "0.7.5b4"))
        #expect(RuntimeUpdateService.compareVersions("0.7.5-beta.4", "0.7.5b4") == .orderedSame)
        #expect(!RuntimeUpdateService.isNewerVersion("2612", than: "2612"))
        #expect(!RuntimeUpdateService.isNewerVersion("2609a", than: "2609b"))
    }

    @Test("RuntimeUpdateService resolves in-app managed Protium and MacGlantine installers and managed Protium bundle layout")
    func testManagedProtiumAndMacGlantineUpdatesAndResolution() async throws {
        let root = try makeTempDir("rt-protium-glantine")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let shaHex = String(repeating: "a", count: 64)

        let mockHTTP = MockSteamHTTPClient { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("0xLeathery/protium") {
                let json = """
                [
                  {
                    "tag_name": "v0.7.5-beta.4",
                    "prerelease": true,
                    "draft": false,
                    "html_url": "https://github.com/0xLeathery/protium/releases/tag/v0.7.5-beta.4",
                    "assets": [
                      {
                        "name": "Protium-0.7.5-beta.4.dmg",
                        "browser_download_url": "https://github.com/0xLeathery/protium/releases/download/v0.7.5-beta.4/Protium-0.7.5-beta.4.dmg",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  },
                  {
                    "tag_name": "v0.7.3",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/0xLeathery/protium/releases/tag/v0.7.3",
                    "assets": [
                      {
                        "name": "Protium-0.7.3.dmg",
                        "browser_download_url": "https://github.com/0xLeathery/protium/releases/download/v0.7.3/Protium-0.7.3.dmg",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  }
                ]
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            if url.contains("ScriptType/MacGlantine") {
                let json = """
                [
                  {
                    "tag_name": "v0.3.4",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/ScriptType/MacGlantine/releases/tag/v0.3.4",
                    "assets": [
                      {
                        "name": "MacGlantine-v0.3.4-macos-arm64.zip",
                        "browser_download_url": "https://github.com/ScriptType/MacGlantine/releases/download/v0.3.4/MacGlantine-v0.3.4-macos-arm64.zip"
                      }
                    ]
                  },
                  {
                    "tag_name": "v0.3.3",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/ScriptType/MacGlantine/releases/tag/v0.3.3",
                    "assets": [
                      {
                        "name": "MacGlantine-v0.3.3-macos-arm64.zip",
                        "browser_download_url": "https://github.com/ScriptType/MacGlantine/releases/download/v0.3.3/MacGlantine-v0.3.3-macos-arm64.zip",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  }
                ]
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            if url.contains("hrydgard/ppsspp") {
                let json = """
                [
                  {
                    "tag_name": "v2.1.0",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/hrydgard/ppsspp/releases/tag/v2.1.0",
                    "assets": [
                      {
                        "name": "PPSSPP-macOS-v2.1.0.zip",
                        "browser_download_url": "https://github.com/hrydgard/ppsspp/releases/download/v2.1.0/PPSSPP-macOS-v2.1.0.zip"
                      }
                    ]
                  },
                  {
                    "tag_name": "v2.0.2",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/hrydgard/ppsspp/releases/tag/v2.0.2",
                    "assets": [
                      {
                        "name": "PPSSPP-macOS-v2.0.2.zip",
                        "browser_download_url": "https://github.com/hrydgard/ppsspp/releases/download/v2.0.2/PPSSPP-macOS-v2.0.2.zip",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  }
                ]
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            if url.contains("SteamRE/DepotDownloader") {
                let json = """
                [
                  {
                    "tag_name": "DepotDownloader_3.5.0",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.5.0",
                    "assets": [
                      {
                        "name": "DepotDownloader-macos-arm64.zip",
                        "browser_download_url": "https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.5.0/DepotDownloader-macos-arm64.zip"
                      }
                    ]
                  },
                  {
                    "tag_name": "DepotDownloader_3.4.0",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0",
                    "assets": [
                      {
                        "name": "DepotDownloader-macos-arm64.zip",
                        "browser_download_url": "https://github.com/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/DepotDownloader-macos-arm64.zip",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  }
                ]
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
        }

        let rtMgr = RuntimeManager(
            paths: paths,
            hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 3, isAppleSilicon: true),
            codeSignVerifier: AlwaysPassCodeSignVerifier(),
            protiumRuntimeOverridePath: root.appendingPathComponent("NoExternalProtium").path,
            applicationsDirectory: root.appendingPathComponent("EmptyApps", isDirectory: true)
        )
        let updater = RuntimeUpdateService(runtimeManager: rtMgr, httpClient: mockHTTP)

        // Protium missing -> .installAvailable with DMG URL & SHA-256
        let protiumMissing = await updater.checkProtiumUpdate(status: .missing(guidance: ""))
        if case let .installAvailable(ver, url?, _, sha) = protiumMissing.state {
            #expect(ver == "0.7.5-beta.4")
            #expect(url.lastPathComponent == "Protium-0.7.5-beta.4.dmg")
            #expect(sha == shaHex)
        } else {
            Issue.record("Expected Protium .installAvailable, got \(protiumMissing.state)")
        }

        // Protium installed at 0.7.5b4 -> .upToDate against v0.7.5-beta.4
        let protiumCurrent = await updater.checkProtiumUpdate(
            status: .ready(version: "0.7.5b4", path: "/tmp/Protium.app/Contents/SharedSupport/runtime", source: .managed, isCodeSignVerified: true)
        )
        #expect(protiumCurrent.state == .upToDate(latestVersion: "0.7.5-beta.4"))

        // MacGlantine missing -> .installAvailable with arm64 zip & SHA-256
        let switchMissing = await updater.checkSwitchRecommendation(status: .missing(guidance: ""))
        if case let .installAvailable(ver, url?, _, sha) = switchMissing.state {
            #expect(ver == "0.3.3")
            #expect(url.lastPathComponent == "MacGlantine-v0.3.3-macos-arm64.zip")
            #expect(sha == shaHex)
        } else {
            Issue.record("Expected MacGlantine .installAvailable, got \(switchMissing.state)")
        }

        // MacGlantine installed at 0.3.1 in /Applications -> .updateAvailable to 0.3.3 in-app
        let switchOutdated = await updater.checkSwitchRecommendation(
            status: .ready(version: "0.3.1", path: "/Applications/MacGlantine.app", source: .systemApplication)
        )
        if case let .updateAvailable(ver, url?, _, sha) = switchOutdated.state {
            #expect(ver == "0.3.3")
            #expect(url.lastPathComponent == "MacGlantine-v0.3.3-macos-arm64.zip")
            #expect(sha == shaHex)
        } else {
            Issue.record("Expected MacGlantine .updateAvailable, got \(switchOutdated.state)")
        }

        // PPSSPP & DepotDownloader fall back to the newest verifiable release when the latest omits a SHA-256 digest
        let ppssppFallback = await updater.checkPPSSPPUpdate(status: .missing(guidance: ""))
        if case let .installAvailable(ver, url?, _, sha) = ppssppFallback.state {
            #expect(ver == "2.0.2")
            #expect(url.lastPathComponent == "PPSSPP-macOS-v2.0.2.zip")
            #expect(sha == shaHex)
        } else {
            Issue.record("Expected PPSSPP fallback to verifiable 2.0.2, got \(ppssppFallback.state)")
        }

        let depotFallback = await updater.checkDepotDownloaderUpdate(status: .missing(guidance: ""))
        if case let .installAvailable(ver, url?, _, sha) = depotFallback.state {
            #expect(ver == "3.4.0")
            #expect(url.lastPathComponent == "DepotDownloader-macos-arm64.zip")
            #expect(sha == shaHex)
        } else {
            Issue.record("Expected DepotDownloader fallback to verifiable 3.4.0, got \(depotFallback.state)")
        }

        // Managed Protium.app bundle layout under Runtimes/proton-arm64/current/Protium.app/Contents/SharedSupport/runtime
        let managedRuntimeDir = paths.runtimesDirectory
            .appendingPathComponent("proton-arm64/0.7.5-beta.4/Protium.app/Contents/SharedSupport/runtime", isDirectory: true)
        try FileManager.default.createDirectory(at: managedRuntimeDir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: managedRuntimeDir.appendingPathComponent("lib/wine/aarch64-unix"), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: managedRuntimeDir.appendingPathComponent("bin/wine"))
        try Data("#!/bin/sh\n".utf8).write(to: managedRuntimeDir.appendingPathComponent("bin/wineserver"))
        try Data("so".utf8).write(to: managedRuntimeDir.appendingPathComponent("lib/wine/aarch64-unix/lsteamclient.so"))
        try FileManager.default.createSymbolicLink(
            atPath: paths.runtimesDirectory.appendingPathComponent("proton-arm64/current").path,
            withDestinationPath: "0.7.5-beta.4"
        )

        let resolvedProton = await rtMgr.resolveWindowsProtonRuntime()
        if case let .ready(ver, path, source, verified) = resolvedProton {
            #expect(ver == "0.7.5-beta.4")
            #expect(source == .managed)
            #expect(verified)
            #expect(path.hasSuffix("Protium.app/Contents/SharedSupport/runtime"))
        } else {
            Issue.record("Expected managed Protium.app runtime to resolve, got \(resolvedProton)")
        }
    }

    @Test("StreamingDownloadDelegate handles early completion before setContinuation and preserves blocked redirect errors")
    func testStreamingDownloadDelegateEarlyCompletionAndRedirectError() async throws {
        let root = try makeTempDir("rt-stream-delegate")
        defer { try? FileManager.default.removeItem(at: root) }
        let dest = root.appendingPathComponent("artifact.zip")
        let delegate = StreamingDownloadDelegate(
            allowedHosts: ["github.com"],
            destination: dest,
            maxBytes: 1024 * 1024,
            onProgress: nil
        )
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let dummyTask = session.downloadTask(with: URL(string: "https://github.com/test/file.zip")!)

        // Simulate a disallowed redirect arriving BEFORE continuation is attached.
        let redirectResp = HTTPURLResponse(
            url: URL(string: "https://github.com/test/file.zip")!,
            statusCode: 302,
            httpVersion: nil,
            headerFields: ["Location": "https://evil.example.com/payload.zip"]
        )!
        let allowedRedirectRequest: URLRequest? = await withCheckedContinuation { cont in
            delegate.urlSession(
                session,
                task: dummyTask,
                willPerformHTTPRedirection: redirectResp,
                newRequest: URLRequest(url: URL(string: "https://evil.example.com/payload.zip")!)
            ) { req in
                cont.resume(returning: req)
            }
        }
        #expect(allowedRedirectRequest == nil)

        // Simulate URLSession delivering cancellation completion BEFORE setContinuation runs.
        delegate.urlSession(session, task: dummyTask, didCompleteWithError: URLError(.cancelled))

        // setContinuation must resume immediately (never hang) and surface .invalidDownloadURL (not HTTP 302 / cancelled).
        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                delegate.setContinuation(cont)
            }
            Issue.record("Expected invalidDownloadURL error")
        } catch let error as RuntimeManagerError {
            if case let .invalidDownloadURL(badURL) = error {
                #expect(badURL.contains("evil.example.com"))
            } else {
                Issue.record("Expected .invalidDownloadURL, got \(error)")
            }
        }
    }

    @Test("RuntimeManager enforces portable Cores symlink confinement, honors pre-promotion cancellation, and prunes versions older than previous")
    func testPortableCoresConfinementCancellationAndPruning() async throws {
        let root = try makeTempDir("rt-confinement-prune")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let portableRoot = root.appendingPathComponent("Portable", isDirectory: true)
        let outsideDir = root.appendingPathComponent("Outside", isDirectory: true)
        try fm.createDirectory(at: portableRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        // Symlink Portable/Cores -> Outside must be rejected by anchoredRetroArchCoresDirectory().
        try fm.createSymbolicLink(
            atPath: portableRoot.appendingPathComponent("Cores").path,
            withDestinationPath: outsideDir.path
        )
        let portablePaths = LarGamesPaths(applicationSupportRoot: root.appendingPathComponent("AppSupport"))
            .withCustomRuntimesRoot(portableRoot)
        let portableMgr = RuntimeManager(paths: portablePaths, applicationsDirectory: root.appendingPathComponent("Apps"))
        do {
            _ = try await portableMgr.anchoredRetroArchCoresDirectory()
            Issue.record("Expected symlinked portable Cores directory to be rejected")
        } catch let error as RuntimeManagerError {
            if case .unsafeArchiveEntry = error {
                // expected
            } else {
                Issue.record("Expected .unsafeArchiveEntry, got \(error)")
            }
        }

        // Pre-cancelled archive install must throw CancellationError without creating runtime directory.
        let localPaths = LarGamesPaths(applicationSupportRoot: root.appendingPathComponent("LocalAppSupport"))
        let localMgr = RuntimeManager(paths: localPaths, applicationsDirectory: root.appendingPathComponent("Apps"))
        let fakeArchive = root.appendingPathComponent("fake.zip")
        try Data("zip-bytes".utf8).write(to: fakeArchive)
        let cancelledTask = Task {
            try await localMgr.installVerifiedArchive(
                archiveURL: fakeArchive,
                expectedSHA256: String(repeating: "0", count: 64),
                runtimeID: "ppsspp",
                version: "2.0.2"
            )
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // expected
        }
        #expect(!fm.fileExists(atPath: localPaths.runtimesDirectory.appendingPathComponent("ppsspp/current").path))

        // pruneVersionsOlderThanPrevious keeps current + previous and removes older versions.
        let rtDir = localPaths.runtimesDirectory.appendingPathComponent("ppsspp", isDirectory: true)
        for ver in ["1.0.0", "1.5.0", "2.0.0"] {
            try fm.createDirectory(at: rtDir.appendingPathComponent(ver, isDirectory: true), withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(atPath: rtDir.appendingPathComponent("previous").path, withDestinationPath: "1.5.0")
        try fm.createSymbolicLink(atPath: rtDir.appendingPathComponent("current").path, withDestinationPath: "2.0.0")
        try await localMgr.pruneVersionsOlderThanPrevious(runtimeID: "ppsspp")
        #expect(!fm.fileExists(atPath: rtDir.appendingPathComponent("1.0.0").path))
        #expect(fm.fileExists(atPath: rtDir.appendingPathComponent("1.5.0").path))
        #expect(fm.fileExists(atPath: rtDir.appendingPathComponent("2.0.0").path))
    }

    @Test("RuntimeUpdateService blocks untrusted hosts and core zip-slip archives before extraction")
    func testRuntimeNetworkPolicyAndCoreZipSlip() async throws {
        let root = try makeTempDir("rt-net-sec")
        defer { try? FileManager.default.removeItem(at: root) }
        let rtMgr = RuntimeManager(paths: LarGamesPaths(applicationSupportRoot: root), applicationsDirectory: root.appendingPathComponent("Apps"))
        let noopHTTP = MockSteamHTTPClient { _ in ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data()) }
        let updater = RuntimeUpdateService(runtimeManager: rtMgr, httpClient: noopHTTP)

        do {
            _ = try await updater.installManagedRuntime(
                id: "ppsspp",
                version: "2.0.2",
                downloadURL: URL(string: "https://evil.example.com/ppsspp.zip")!
            ) { _ in }
            Issue.record("Expected untrusted download URL to be blocked")
        } catch let err as RuntimeManagerError {
            if case .invalidDownloadURL = err {
                // Expected exact case
            } else {
                Issue.record("Expected .invalidDownloadURL, got \(err)")
            }
        }

        // Build an actual zip-slip archive containing `../escape.dylib` in pure Swift (no external python3 dependency)
        // and verify pre-extraction rejection!
        let badCoreArchive = root.appendingPathComponent("zipslip.zip")
        try Self.writeStoredZipArchive(entryName: "../escape.dylib", content: Data("bad".utf8), to: badCoreArchive)

        let coresDest = root.appendingPathComponent("Cores", isDirectory: true)
        do {
            _ = try RuntimeUpdateService.installCoreFromArchive(
                zipURL: badCoreArchive,
                coreName: "escape.dylib",
                destinationDirectory: coresDest
            )
            Issue.record("Expected ../ zip-slip core archive to be rejected")
        } catch let err as RuntimeManagerError {
            if case .unsafeArchiveEntry = err {
                // Expected exact case
            } else {
                Issue.record("Expected .unsafeArchiveEntry, got \(err)")
            }
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("escape.dylib").path))
    }

    @Test("RuntimeManager enforces pin-safe uninstall and atomic same-version reinstall")
    func testManagedRuntimePinSafeUninstallAndAtomicReinstall() async throws {
        let root = try makeTempDir("rt-uninstall")
        defer { try? FileManager.default.removeItem(at: root) }
        let rtMgr = RuntimeManager(paths: LarGamesPaths(applicationSupportRoot: root), applicationsDirectory: root.appendingPathComponent("Apps"))

        let pkgSrc = root.appendingPathComponent("depot-pkg", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgSrc, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho v1\n".utf8).write(to: pkgSrc.appendingPathComponent("DepotDownloader"))
        let archive = root.appendingPathComponent("depot.tar.gz")
        try createTarGz(from: pkgSrc, to: archive)
        let sha = try RuntimeManager.sha256Hex(ofFileAt: archive)
        let installedDest = try await rtMgr.installVerifiedArchive(
            archiveURL: archive,
            expectedSHA256: sha,
            runtimeID: "depotdownloader-arm64",
            version: "3.4.0"
        )
        #expect(FileManager.default.fileExists(atPath: installedDest.path))

        // Failed reinstall (hash mismatch) MUST preserve existing working runtime untouched!
        do {
            _ = try await rtMgr.installVerifiedArchive(
                archiveURL: archive,
                expectedSHA256: String(repeating: "0", count: 64),
                runtimeID: "depotdownloader-arm64",
                version: "3.4.0"
            )
            Issue.record("Expected hash mismatch failure")
        } catch is RuntimeManagerError {
            #expect(FileManager.default.fileExists(atPath: installedDest.appendingPathComponent("DepotDownloader").path))
        }

        // Same-version valid reinstall swaps atomically via RENAME_SWAP!
        try Data("#!/bin/sh\necho v2\n".utf8).write(to: pkgSrc.appendingPathComponent("DepotDownloader"))
        let archive2 = root.appendingPathComponent("depot2.tar.gz")
        try createTarGz(from: pkgSrc, to: archive2)
        let sha2 = try RuntimeManager.sha256Hex(ofFileAt: archive2)
        let reinstalledDest = try await rtMgr.installVerifiedArchive(
            archiveURL: archive2,
            expectedSHA256: sha2,
            runtimeID: "depotdownloader-arm64",
            version: "3.4.0"
        )
        let scriptContent = try String(contentsOf: reinstalledDest.appendingPathComponent("DepotDownloader"), encoding: .utf8)
        #expect(scriptContent.contains("v2"))

        // If symlink swap fails AFTER the directory swap, rollback MUST atomically restore the previous version (`v2`)!
        let runtimeRoot = reinstalledDest.deletingLastPathComponent()
        let currentLink = runtimeRoot.appendingPathComponent("current")
        try FileManager.default.removeItem(at: currentLink)
        // A non-empty directory at `current` causes `Darwin.rename(tempLink, currentLink)` to fail with EISDIR.
        try FileManager.default.createDirectory(at: currentLink, withIntermediateDirectories: true)
        try Data("blocker".utf8).write(to: currentLink.appendingPathComponent("keep"))

        try Data("#!/bin/sh\necho v3-should-rollback\n".utf8).write(to: pkgSrc.appendingPathComponent("DepotDownloader"))
        let archive3 = root.appendingPathComponent("depot3.tar.gz")
        try createTarGz(from: pkgSrc, to: archive3)
        let sha3 = try RuntimeManager.sha256Hex(ofFileAt: archive3)
        do {
            _ = try await rtMgr.installVerifiedArchive(
                archiveURL: archive3,
                expectedSHA256: sha3,
                runtimeID: "depotdownloader-arm64",
                version: "3.4.0"
            )
            Issue.record("Expected symlink replacement failure when `current` is a non-empty directory")
        } catch is RuntimeManagerError {
            let restoredContent = try String(contentsOf: reinstalledDest.appendingPathComponent("DepotDownloader"), encoding: .utf8)
            #expect(restoredContent.contains("v2"))
            #expect(!restoredContent.contains("v3-should-rollback"))
            let entries = try FileManager.default.contentsOfDirectory(atPath: runtimeRoot.path)
            #expect(!entries.contains { $0.contains(".incoming-") })
        }
        // Clean up the artificial directory blocker and restore the symlink for uninstall tests below.
        try FileManager.default.removeItem(at: currentLink)
        try FileManager.default.createSymbolicLink(atPath: currentLink.path, withDestinationPath: "3.4.0")

        // Pinned uninstall MUST refuse with .runtimeInUse, unpinned uninstall succeeds!
        await rtMgr.pinRuntimePath(reinstalledDest.path, sessionID: "sess-1")
        do {
            try await rtMgr.uninstallManagedRuntime(runtimeID: "depotdownloader-arm64")
            Issue.record("Expected uninstall to refuse while runtime is pinned by active session")
        } catch let err as RuntimeManagerError {
            if case .runtimeInUse = err {
                // Expected
            } else {
                Issue.record("Expected .runtimeInUse, got \(err)")
            }
        }

        await rtMgr.unpinRuntimePath(reinstalledDest.path, sessionID: "sess-1")
        try await rtMgr.uninstallManagedRuntime(runtimeID: "depotdownloader-arm64")
        #expect(!FileManager.default.fileExists(atPath: reinstalledDest.path))
    }

    @Test("DarwinProcessInspector enumerates the full live macOS process list without PID-count truncation")
    func testDarwinProcessEnumeration() {
        let pids = DarwinProcessInspector.enumerateAllLivePIDs()
        #expect(pids.contains(getpid()))
        #expect(pids.count >= 50)
    }

    @Test("Steam token refresh treats transient EResult rate-limit as temporarilyUnavailable, not sessionExpired")
    func testSteamRefreshTransientEResultDoesNotExpireSession() async throws {
        let root = try makeTempDir("steam-eresult")
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try SQLiteDatabase(path: root.appendingPathComponent("test.sqlite").path)
        let repo = LibraryRepository(database: db, deviceID: "test-dev")
        let secrets = InMemorySecretStore()
        try secrets.setSecret("refresh_tok_abc", forAccount: KeychainAccount.steamRefreshToken)

        // HTTP 200 with empty body + `x-eresult: 84` (RateLimitExceeded) -> MUST be `.temporarilyUnavailable`, NOT `.sessionExpired`!
        let rateLimitedHTTP = MockSteamHTTPClient { _ in
            ArtworkHTTPResponse(statusCode: 200, headers: ["x-eresult": "84"], data: Data("{\"response\":{}}".utf8))
        }
        let rateLimitedSvc = AchievementsService(httpClient: rateLimitedHTTP, secretStore: secrets, repository: repo)
        let res1 = await rateLimitedSvc.resolveSteamCredentialResult(steamID64: "76561198000000001")
        if case .temporarilyUnavailable = res1 {
            // Expected!
        } else {
            Issue.record("Expected .temporarilyUnavailable for EResult 84, got \(res1)")
        }

        // HTTP 200 with empty body + `x-eresult: 27` (Expired) -> MUST be `.sessionExpired`!
        let expiredHTTP = MockSteamHTTPClient { _ in
            ArtworkHTTPResponse(statusCode: 200, headers: ["x-eresult": "27"], data: Data("{\"response\":{}}".utf8))
        }
        let expiredSvc = AchievementsService(httpClient: expiredHTTP, secretStore: secrets, repository: repo)
        let res2 = await expiredSvc.resolveSteamCredentialResult(steamID64: "76561198000000001")
        #expect(res2 == .sessionExpired)
    }

    @Test("Steam account isolation predicate enforces ownership across All Games, Favorites, Platforms, Steam Library, and Couch Mode")
    func testSteamAccountIsolationForSteamLibraryAndCouchModeFallback() {
        let installedSteam = LibraryGame(
            game: GameRecord(canonicalKey: "steam:100", title: "Installed Steam", source: .steam, platformSystem: .windows, steamAppID: 100, isFavorite: true, steamOwnerAccountID: nil),
            installations: [GameInstallation(gameID: "g1", buildVariant: .windows, installOwner: .steam, installPath: "/tmp/g1")]
        )
        let acctBOwned = LibraryGame(
            game: GameRecord(canonicalKey: "steam:200", title: "Account B Owned", source: .steam, platformSystem: .windows, steamAppID: 200, isFavorite: true, steamOwnerAccountID: "76561198000000002")
        )
        let acctAPreservedOwnerlessFav = LibraryGame(
            game: GameRecord(canonicalKey: "steam:300", title: "Account A Preserved Favorite", source: .steam, platformSystem: .windows, steamAppID: 300, isFavorite: true, steamOwnerAccountID: nil)
        )
        let acctAOwned = LibraryGame(
            game: GameRecord(canonicalKey: "steam:400", title: "Account A Owned", source: .steam, platformSystem: .windows, steamAppID: 400, isFavorite: true, steamOwnerAccountID: "76561198000000001")
        )
        let nonSteamROM = LibraryGame(
            game: GameRecord(canonicalKey: "rom:snes:smw", title: "Super Mario World", source: .rom, platformSystem: .snes, isFavorite: true)
        )
        let all = [installedSteam, acctBOwned, acctAPreservedOwnerlessFav, acctAOwned, nonSteamROM]

        // Account B signed in: Steam Library sees installed Steam + Account B owned ONLY.
        let steamForB = LibraryGame.visibleSteamGames(in: all, activeSteamID64: "76561198000000002", isSteamConnected: true)
        #expect(Set(steamForB.map(\.game.title)) == ["Installed Steam", "Account B Owned"])

        // Populated non-Steam shelves (All Games, Favorites, Windows platform) MUST ALSO exclude Account A's
        // uninstalled ownerless favorite & Account A owned titles when Account B is signed in!
        let allGamesForB = LibraryGame.visibleLibraryGames(in: all, activeSteamID64: "76561198000000002", isSteamConnected: true)
        #expect(Set(allGamesForB.map(\.game.title)) == ["Installed Steam", "Account B Owned", "Super Mario World"])

        let favoritesForB = allGamesForB.filter { $0.game.isFavorite }
        #expect(Set(favoritesForB.map(\.game.title)) == ["Installed Steam", "Account B Owned", "Super Mario World"])

        let windowsForB = allGamesForB.filter { $0.game.platformSystem == .windows }
        #expect(Set(windowsForB.map(\.game.title)) == ["Installed Steam", "Account B Owned"])

        // Signed out: All Games & Favorites see installed Steam + non-Steam ONLY (no uninstalled Steam rows).
        let allGamesSignedOut = LibraryGame.visibleLibraryGames(in: all, activeSteamID64: "", isSteamConnected: false)
        #expect(Set(allGamesSignedOut.map(\.game.title)) == ["Installed Steam", "Super Mario World"])

        let steamSignedOut = LibraryGame.visibleSteamGames(in: all, activeSteamID64: "", isSteamConnected: false)
        #expect(steamSignedOut.map(\.game.title) == ["Installed Steam"])
    }

    @Test("SteamCredentialCoordinator serializes concurrent refresh against sign-out, API-key switch, and deletion failures")
    func testSteamCredentialCoordinatorSerializesRefreshSignOutAPIKeyAndDeletionFailures() async throws {
        final class ControllableSecretStore: SecretStore, @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [String: String] = [:]
            var failingDeleteAccounts: Set<String> = []

            func setSecret(_ value: String, forAccount account: String) throws {
                lock.withLock { storage[account] = value }
            }
            func secret(forAccount account: String) throws -> String? {
                lock.withLock { storage[account] }
            }
            func deleteSecret(forAccount account: String) throws {
                try lock.withLock {
                    if failingDeleteAccounts.contains(account) {
                        throw KeychainStoreError.unexpectedStatus(errSecAuthFailed)
                    }
                    storage.removeValue(forKey: account)
                }
            }
            func hasSecret(forAccount account: String) -> Bool {
                lock.withLock { storage[account] != nil }
            }
        }

        let root = try makeTempDir("steam-coord")
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try SQLiteDatabase(path: root.appendingPathComponent("test.sqlite").path)
        let repo = LibraryRepository(database: db, deviceID: "test-dev")

        // Construct an expired JWT (`exp = 1000`) and a fresh JWT (`exp = 4102444800`).
        func makeJWT(sub: String, exp: Int) -> String {
            let hdr = Data("{\"alg\":\"none\"}".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let pay = Data("{\"sub\":\"\(sub)\",\"exp\":\(exp)}".utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "\(hdr).\(pay).sig"
        }
        let expiredAccess = makeJWT(sub: "76561198000000001", exp: 1000)
        let freshAccess = makeJWT(sub: "76561198000000001", exp: 4_102_444_800)

        actor AsyncGate {
            private var opened = false
            private var waiters: [CheckedContinuation<Void, Never>] = []
            func wait() async {
                if opened { return }
                await withCheckedContinuation { cont in
                    if opened {
                        cont.resume()
                    } else {
                        waiters.append(cont)
                    }
                }
            }
            func open() {
                opened = true
                let list = waiters
                waiters.removeAll()
                for w in list { w.resume() }
            }
        }
        struct AsyncMockHTTP: ArtworkHTTPClient {
            let handler: @Sendable (URLRequest) async throws -> ArtworkHTTPResponse
            func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse {
                try await handler(request)
            }
        }

        // Case A: Concurrent refresh paused mid-flight while `signOutSteam()` runs -> refresh MUST NOT resurrect credentials!
        do {
            let store = ControllableSecretStore()
            let coord = SteamCredentialCoordinator(secretStore: store)
            try coord.saveQRSession(steamID64: "76561198000000001", accountName: "AcctA", accessToken: expiredAccess, refreshToken: "refresh_A")

            let enteredRefresh = AsyncGate()
            let allowRefreshReturn = AsyncGate()
            let http = AsyncMockHTTP { _ in
                await enteredRefresh.open()
                await allowRefreshReturn.wait()
                let json = "{\"response\":{\"access_token\":\"\(freshAccess)\",\"refresh_token\":\"refresh_A_rot\"}}"
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, credentialCoordinator: coord, repository: repo)
            let refreshTask = Task { await svc.resolveSteamCredentialResult(steamID64: "76561198000000001") }
            await enteredRefresh.wait()
            try coord.signOutSteam()
            await allowRefreshReturn.open()
            let outcome = await refreshTask.value
            #expect(outcome == .notSignedIn)
            #expect(try store.secret(forAccount: KeychainAccount.steamAccessToken) == nil)
            #expect(try store.secret(forAccount: KeychainAccount.steamRefreshToken) == nil)
        }

        // Case B: Concurrent refresh paused mid-flight while `saveWebAPIKeySession()` replaces QR -> MUST keep API key, zero QR tokens!
        do {
            let store = ControllableSecretStore()
            let coord = SteamCredentialCoordinator(secretStore: store)
            try coord.saveQRSession(steamID64: "76561198000000001", accountName: "AcctA", accessToken: expiredAccess, refreshToken: "refresh_A")

            let enteredRefresh = AsyncGate()
            let allowRefreshReturn = AsyncGate()
            let http = AsyncMockHTTP { _ in
                await enteredRefresh.open()
                await allowRefreshReturn.wait()
                let json = "{\"response\":{\"access_token\":\"\(freshAccess)\",\"refresh_token\":\"refresh_A_rot\"}}"
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, credentialCoordinator: coord, repository: repo)
            let refreshTask = Task { await svc.resolveSteamCredentialResult(steamID64: "76561198000000001") }
            await enteredRefresh.wait()
            try coord.saveWebAPIKeySession(steamID64: "76561198000000002", apiKey: "KEY_B")
            await allowRefreshReturn.open()
            let outcome = await refreshTask.value
            #expect(outcome == .available(.webAPIKey("KEY_B")))
            #expect(try store.secret(forAccount: KeychainAccount.steamWebAPIKey) == "KEY_B")
            #expect(try store.secret(forAccount: KeychainAccount.steamAccessToken) == nil)
            #expect(try store.secret(forAccount: KeychainAccount.steamRefreshToken) == nil)
        }

        // Case C: Injected Keychain deletion failure during `saveWebAPIKeySession` rolls back cleanly and throws!
        do {
            let store = ControllableSecretStore()
            let coord = SteamCredentialCoordinator(secretStore: store)
            try coord.saveQRSession(steamID64: "76561198000000001", accountName: "AcctA", accessToken: expiredAccess, refreshToken: "refresh_A")
            store.failingDeleteAccounts = [KeychainAccount.steamRefreshToken]

            do {
                try coord.saveWebAPIKeySession(steamID64: "76561198000000002", apiKey: "KEY_B")
                Issue.record("Expected Keychain deletion failure during saveWebAPIKeySession")
            } catch is SteamCredentialCoordinatorError {
                #expect(try store.secret(forAccount: KeychainAccount.steamAccessToken) == expiredAccess)
                #expect(try store.secret(forAccount: KeychainAccount.steamRefreshToken) == "refresh_A")
                #expect(try store.secret(forAccount: KeychainAccount.steamWebAPIKey) == nil)
            }
        }

        // Case D: Injected Keychain deletion failure during `signOutSteam` still attempts remaining accounts, bumps generation, and throws!
        do {
            let store = ControllableSecretStore()
            let coord = SteamCredentialCoordinator(secretStore: store)
            try coord.saveQRSession(steamID64: "76561198000000001", accountName: "AcctA", accessToken: expiredAccess, refreshToken: "refresh_A")
            let genBefore = coord.currentGeneration()
            store.failingDeleteAccounts = [KeychainAccount.steamAccessToken]

            do {
                try coord.signOutSteam()
                Issue.record("Expected Keychain deletion failure during signOutSteam")
            } catch let err as SteamCredentialCoordinatorError {
                #expect(err.localizedDescription.contains(KeychainAccount.steamAccessToken))
                #expect(coord.currentGeneration() != genBefore)
                #expect(try store.secret(forAccount: KeychainAccount.steamRefreshToken) == nil)
                #expect(try store.secret(forAccount: KeychainAccount.steamAccessToken) == expiredAccess)
            }
        }
    }

    @Test("Portable drive custom runtimes root resolves emulators, cores, inspection summary, and RetroArch libretro_directory")
    func testPortableDriveRuntimesAndCoresPlugAndPlay() async throws {
        let fm = FileManager.default
        let appSupport = try makeTempDir("local-support")
        let portableDrive = try makeTempDir("portable-ssd")
        defer {
            try? fm.removeItem(at: appSupport)
            try? fm.removeItem(at: portableDrive)
        }

        let portablePaths = LarGamesPaths(applicationSupportRoot: appSupport, customRuntimesRoot: portableDrive)
        #expect(portablePaths.isUsingCustomRuntimesRoot)
        #expect(portablePaths.isCustomRuntimesRootAvailable)
        #expect(portablePaths.runtimesDirectory == portableDrive.appendingPathComponent("Runtimes", isDirectory: true))
        #expect(portablePaths.retroArchCoresDirectory == portableDrive.appendingPathComponent("Cores", isDirectory: true))

        // Install a mock managed RetroArch app + GBA core on the portable drive
        let raPkg = portableDrive.appendingPathComponent("pkg-src/RetroArch.app/Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: raPkg, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: raPkg.appendingPathComponent("RetroArch"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: raPkg.appendingPathComponent("RetroArch").path)
        let archive = portableDrive.appendingPathComponent("ra.tar.gz")
        try createTarGz(from: portableDrive.appendingPathComponent("pkg-src"), to: archive)
        let sha = try RuntimeManager.sha256Hex(ofFileAt: archive)

        let rtMgr = RuntimeManager(paths: portablePaths, applicationsDirectory: appSupport.appendingPathComponent("EmptyApps"))
        _ = try await rtMgr.installVerifiedArchive(archiveURL: archive, expectedSHA256: sha, runtimeID: "retroarch", version: "1.22.2")
        try fm.createDirectory(at: portablePaths.retroArchCoresDirectory, withIntermediateDirectories: true)
        try Data("core".utf8).write(to: portablePaths.retroArchCoresDirectory.appendingPathComponent("mgba_libretro.dylib"))

        // Plug into a "second Mac" (brand-new ApplicationSupport + RuntimeManager pointed at the portable drive)
        let secondMacSupport = try makeTempDir("second-mac")
        defer { try? fm.removeItem(at: secondMacSupport) }
        let secondMacPaths = LarGamesPaths(applicationSupportRoot: secondMacSupport, customRuntimesRoot: portableDrive)

        let inspection = RuntimeManager.inspectPortableFolder(at: portableDrive)
        #expect(inspection.foundRuntimes.contains("RetroArch 1.22.2"))
        #expect(inspection.coreCount == 1)

        // 1. Tampered/unsigned portable RetroArch MUST be rejected by real codesign verification before launch!
        let strictRtMgr = RuntimeManager(paths: secondMacPaths, applicationsDirectory: secondMacSupport.appendingPathComponent("EmptyApps"))
        let romURL = portableDrive.appendingPathComponent("Pokemon.gba")
        try Data("rom".utf8).write(to: romURL)
        let game = GameRecord(canonicalKey: "rom:gba:test", title: "Pokemon", source: .rom, platformSystem: .gameBoyAdvance)
        let inst = GameInstallation(gameID: game.id, buildVariant: .rom, installOwner: .user, installPath: romURL.path)
        let strictRunner = RetroArchRunner(runtimeManager: strictRtMgr, paths: secondMacPaths, userConfigDirectory: secondMacSupport.appendingPathComponent("EmptyRA"))
        do {
            _ = try await strictRunner.prepareLaunch(game: game, installation: inst, displayPolicy: .fullscreenWithMenuBar, profile: nil, override: nil, credentialHandoff: nil)
            Issue.record("Expected unsigned/tampered portable RetroArch to be rejected by verifyManagedEmulatorIntegrity")
        } catch let RunnerError.runtimeUnavailable(reason) {
            #expect(reason.contains("signature") || reason.contains("verification"))
        }

        // 2. Properly signed managed RetroArch on the second Mac MUST succeed, resolve portable core, & isolate config!
        struct PassingCodeSignVerifier: CodeSignVerifying {
            func verifyBinary(atPath path: String, expectedTeamID: String?, requiredEntitlements: [String]) async -> CodeSignCheckResult {
                CodeSignCheckResult(isValid: true, teamID: expectedTeamID, entitlements: Set(requiredEntitlements), detail: "Verified")
            }
        }
        let verifiedMock = PassingCodeSignVerifier()
        let secondMacRtMgr = RuntimeManager(paths: secondMacPaths, codeSignVerifier: verifiedMock, applicationsDirectory: secondMacSupport.appendingPathComponent("EmptyApps"))
        let resolvedRA = await secondMacRtMgr.resolveEmulatorApp(names: ["RetroArch"], managedID: "retroarch")
        #expect(resolvedRA.isReady)
        let resolvedCore = await secondMacRtMgr.resolveRetroArchCorePath(coreName: "mgba_libretro.dylib")
        #expect(resolvedCore?.path == portablePaths.retroArchCoresDirectory.appendingPathComponent("mgba_libretro.dylib").path)

        let runner = RetroArchRunner(runtimeManager: secondMacRtMgr, paths: secondMacPaths, userConfigDirectory: secondMacSupport.appendingPathComponent("EmptyRA"))
        let plan = try await runner.prepareLaunch(game: game, installation: inst, displayPolicy: .fullscreenWithMenuBar, profile: nil, override: nil, credentialHandoff: nil)
        if case let .spawnProcess(_, args, _, _) = plan.action {
            #expect(args.contains(portablePaths.retroArchCoresDirectory.appendingPathComponent("mgba_libretro.dylib").path))
            if let cfgIdx = args.firstIndex(of: "--config"), cfgIdx + 1 < args.count {
                let cfgText = try String(contentsOfFile: args[cfgIdx + 1], encoding: .utf8)
                #expect(cfgText.contains("libretro_directory = \"\(portablePaths.retroArchCoresDirectory.path)\""))
                #expect(cfgText.contains("menu_show_online_updater = \"false\""))
            } else {
                Issue.record("Expected --config in RetroArch args")
            }
        } else {
            Issue.record("Expected .spawnProcess")
        }

        // 3. Symlink escape inside portable Cores/ MUST be rejected by canonical containment!
        let outsideDylib = secondMacSupport.appendingPathComponent("evil.dylib")
        try Data("evil".utf8).write(to: outsideDylib)
        let escapedCore = portablePaths.retroArchCoresDirectory.appendingPathComponent("snes9x_libretro.dylib")
        try fm.createSymbolicLink(at: escapedCore, withDestinationURL: outsideDylib)
        #expect(await secondMacRtMgr.resolveRetroArchCorePath(coreName: "snes9x_libretro.dylib") == nil)

        // 4. Disconnected portable drive MUST report clear missing guidance and fail fast on install without downloading!
        let missingDrive = secondMacSupport.appendingPathComponent("UnpluggedDrive/LarGames", isDirectory: true)
        let unpluggedPaths = LarGamesPaths(applicationSupportRoot: secondMacSupport, customRuntimesRoot: missingDrive)
        #expect(unpluggedPaths.isUsingCustomRuntimesRoot)
        #expect(!unpluggedPaths.isCustomRuntimesRootAvailable)
        let unpluggedRtMgr = RuntimeManager(paths: unpluggedPaths, applicationsDirectory: secondMacSupport.appendingPathComponent("EmptyApps"))
        let unpluggedStatus = await unpluggedRtMgr.resolveEmulatorApp(names: ["RetroArch"], managedID: "retroarch")
        if case let .missing(guidance) = unpluggedStatus {
            #expect(guidance.lowercased().contains("disconnected") || guidance.lowercased().contains("reconnect"))
        } else {
            Issue.record("Expected .missing with disconnect guidance when portable drive is absent")
        }

        // 5. Redirected parent directories (`Runtimes`, `Runtimes/<id>`, `Cores` symlinked outside portable root)
        // MUST be rejected across discovery, rollback, and uninstall — NEVER deleting external files!
        let externalVaultDir = try makeTempDir("external-victim")
        defer { try? fm.removeItem(at: externalVaultDir) }
        let victimFile = externalVaultDir.appendingPathComponent("do-not-delete.txt")
        try Data("precious".utf8).write(to: victimFile)

        let tamperedPortable = try makeTempDir("tampered-portable")
        defer { try? fm.removeItem(at: tamperedPortable) }
        let tamperedPaths = LarGamesPaths(applicationSupportRoot: secondMacSupport, customRuntimesRoot: tamperedPortable)
        let tamperedMgr = RuntimeManager(paths: tamperedPaths, codeSignVerifier: verifiedMock, applicationsDirectory: secondMacSupport.appendingPathComponent("EmptyApps"))

        // 5a. Symlinked `Cores/` pointing outside portable root -> core lookup MUST reject!
        let extCore = externalVaultDir.appendingPathComponent("mgba_libretro.dylib")
        try Data("core".utf8).write(to: extCore)
        try fm.createSymbolicLink(at: tamperedPaths.retroArchCoresDirectory, withDestinationURL: externalVaultDir)
        #expect(await tamperedMgr.resolveRetroArchCorePath(coreName: "mgba_libretro.dylib") == nil)

        // 5b. Symlinked `Runtimes/` pointing outside portable root -> discovery & uninstall MUST reject and preserve external files!
        let extRAApp = externalVaultDir.appendingPathComponent("retroarch/1.0/RetroArch.app/Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: extRAApp, withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: extRAApp.appendingPathComponent("RetroArch"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extRAApp.appendingPathComponent("RetroArch").path)
        try fm.createSymbolicLink(atPath: externalVaultDir.appendingPathComponent("retroarch/current").path, withDestinationPath: "1.0")
        try fm.createSymbolicLink(at: tamperedPaths.runtimesDirectory, withDestinationURL: externalVaultDir)

        #expect(!(await tamperedMgr.resolveEmulatorApp(names: ["RetroArch"], managedID: "retroarch")).isReady)
        do {
            try await tamperedMgr.uninstallManagedRuntime(runtimeID: "retroarch")
            Issue.record("Expected uninstallManagedRuntime to refuse symlinked Runtimes parent")
        } catch RuntimeManagerError.unsafeArchiveEntry {
            // Expected
        }
        #expect(fm.fileExists(atPath: victimFile.path))
        #expect(fm.fileExists(atPath: extRAApp.appendingPathComponent("RetroArch").path))

        // 5c. Real `Runtimes/` containing a symlinked `Runtimes/dolphin` -> uninstall MUST refuse and preserve external target!
        try fm.removeItem(at: tamperedPaths.runtimesDirectory)
        try fm.createDirectory(at: tamperedPaths.runtimesDirectory, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: tamperedPaths.runtimesDirectory.appendingPathComponent("dolphin"),
            withDestinationURL: externalVaultDir
        )
        do {
            try await tamperedMgr.uninstallManagedRuntime(runtimeID: "dolphin")
            Issue.record("Expected uninstallManagedRuntime to refuse symlinked Runtimes/dolphin")
        } catch RuntimeManagerError.unsafeArchiveEntry {
            // Expected
        }
        #expect(fm.fileExists(atPath: victimFile.path))

        // 5d. Symlinked `Runtimes/.staging` pointing outside portable root -> install MUST reject & leave external storage untouched!
        let beforeExternalEntries = Set((try? fm.contentsOfDirectory(atPath: externalVaultDir.path)) ?? [])
        try fm.createSymbolicLink(
            at: tamperedPaths.runtimesDirectory.appendingPathComponent(".staging"),
            withDestinationURL: externalVaultDir
        )
        do {
            _ = try await tamperedMgr.installVerifiedArchive(archiveURL: archive, expectedSHA256: sha, runtimeID: "retroarch", version: "1.22.2")
            Issue.record("Expected installVerifiedArchive to refuse symlinked Runtimes/.staging")
        } catch RuntimeManagerError.unsafeArchiveEntry {
            // Expected
        }
        let afterExternalEntries = Set((try? fm.contentsOfDirectory(atPath: externalVaultDir.path)) ?? [])
        #expect(afterExternalEntries == beforeExternalEntries)
        #expect(fm.fileExists(atPath: victimFile.path))
    }

    @Test("KeychainStore migrates legacy per-account items and never overwrites unreadable or corrupted vaults")
    func testKeychainStoreLegacyMigrationAndUnreadableVaultProtection() throws {
        final class FakeKeychainBackend: KeychainBackend, @unchecked Sendable {
            private let lock = NSLock()
            var dataProtection: Bool
            var failDataProtectionWritesWithMissingEntitlement = false
            var items: [String: String] = [:]
            var loginItems: [String: String] = [:]
            var lockedAccounts: Set<String> = []
            var writeCount: Int = 0
            var deleteCount: Int = 0

            init(dataProtection: Bool = true) { self.dataProtection = dataProtection }

            func isDataProtectionAvailable(service: String, probeAccount: String) -> Bool {
                dataProtection
            }

            func readRawItem(service: String, account: String, useDataProtection: Bool) throws -> String? {
                try lock.withLock {
                    if lockedAccounts.contains(account) {
                        throw KeychainStoreError.unreadableVault(errSecInteractionNotAllowed)
                    }
                    return useDataProtection ? items[account] : (loginItems[account] ?? items[account])
                }
            }

            func writeRawItem(_ data: Data, service: String, account: String, useDataProtection: Bool) throws {
                try lock.withLock {
                    if useDataProtection && failDataProtectionWritesWithMissingEntitlement {
                        throw KeychainStoreError.unexpectedStatus(errSecMissingEntitlement)
                    }
                    if lockedAccounts.contains(account) {
                        throw KeychainStoreError.unreadableVault(errSecInteractionNotAllowed)
                    }
                    guard let s = String(data: data, encoding: .utf8) else {
                        throw KeychainStoreError.invalidUTF8Data
                    }
                    if useDataProtection {
                        items[account] = s
                    } else {
                        loginItems[account] = s
                    }
                    writeCount += 1
                }
            }

            func deleteRawItem(service: String, account: String, useDataProtection: Bool) throws {
                lock.withLock {
                    if useDataProtection {
                        items.removeValue(forKey: account)
                    } else {
                        loginItems.removeValue(forKey: account)
                        items.removeValue(forKey: account)
                    }
                    deleteCount += 1
                }
            }
        }

        // Case 1: Transparent legacy migration into `vault.v1` + cleanup of old per-account items
        do {
            let backend = FakeKeychainBackend(dataProtection: true)
            backend.items[KeychainAccount.steamID64] = "76561198000000042"
            backend.items[KeychainAccount.retroAchievementsToken] = "ra_tok_123"
            let store = KeychainStore(service: "works.lar.games.test", backend: backend)

            #expect(try store.secret(forAccount: KeychainAccount.steamID64) == "76561198000000042")
            #expect(try store.secret(forAccount: KeychainAccount.retroAchievementsToken) == "ra_tok_123")
            #expect(backend.items[KeychainStore.vaultAccount] != nil)
            #expect(backend.items[KeychainAccount.steamID64] == nil)
            #expect(backend.items[KeychainAccount.retroAchievementsToken] == nil)
        }

        // Case 2: Unreadable `vault.v1` (`errSecInteractionNotAllowed`) MUST throw and NEVER overwrite stored secrets!
        do {
            let backend = FakeKeychainBackend(dataProtection: false)
            backend.items[KeychainStore.vaultAccount] = "{\"\(KeychainAccount.steamID64)\":\"76561198000000099\"}"
            backend.lockedAccounts.insert(KeychainStore.vaultAccount)
            let store = KeychainStore(service: "works.lar.games.test", backend: backend)

            do {
                _ = try store.secret(forAccount: KeychainAccount.steamID64)
                Issue.record("Expected unreadableVault error on locked vault.v1")
            } catch KeychainStoreError.unreadableVault {
                // Expected
            }
            do {
                try store.setSecret("new_val", forAccount: KeychainAccount.screenScraperUsername)
                Issue.record("Expected setSecret to refuse overwriting a locked vault.v1")
            } catch KeychainStoreError.unreadableVault {
                // Expected
            }
            #expect(backend.writeCount == 0)
            #expect(backend.deleteCount == 0)
            // Unlocking restores intact original vault!
            backend.lockedAccounts.remove(KeychainStore.vaultAccount)
            #expect(try store.secret(forAccount: KeychainAccount.steamID64) == "76561198000000099")
        }

        // Case 3: Corrupted `vault.v1` JSON MUST throw and NEVER silently wipe!
        do {
            let backend = FakeKeychainBackend(dataProtection: true)
            backend.items[KeychainStore.vaultAccount] = "{not-valid-json"
            let store = KeychainStore(service: "works.lar.games.test", backend: backend)

            do {
                _ = try store.secret(forAccount: KeychainAccount.steamID64)
                Issue.record("Expected corruptedVaultData error")
            } catch KeychainStoreError.corruptedVaultData {
                // Expected
            }
            do {
                try store.setSecret("x", forAccount: KeychainAccount.steamID64)
                Issue.record("Expected setSecret to refuse overwriting corrupted vault.v1")
            } catch KeychainStoreError.corruptedVaultData {
                // Expected
            }
            #expect(backend.writeCount == 0)
            #expect(backend.items[KeychainStore.vaultAccount] == "{not-valid-json")
        }

        // Case 4: Developer ID binary where `SecItemCopyMatching` returned -25300 (so DP looked available)
        // but `SecItemAdd` fails with `errSecMissingEntitlement` (-34018) MUST downgrade to Login Keychain!
        do {
            let backend = FakeKeychainBackend(dataProtection: true)
            backend.failDataProtectionWritesWithMissingEntitlement = true
            let store = KeychainStore(service: "works.lar.games.test", backend: backend)

            try store.setSecret("76561198000000777", forAccount: KeychainAccount.steamID64)
            #expect(try store.secret(forAccount: KeychainAccount.steamID64) == "76561198000000777")
            #expect(backend.items[KeychainStore.vaultAccount] == nil)
            #expect(backend.loginItems[KeychainStore.vaultAccount] != nil)
            #expect(backend.writeCount == 1)

            // Fresh store reading from Login Keychain tier finds the saved secret.
            backend.dataProtection = false
            let reloaded = KeychainStore(service: "works.lar.games.test", backend: backend)
            #expect(try reloaded.secret(forAccount: KeychainAccount.steamID64) == "76561198000000777")
        }
    }

    @Test("LocalEncryptedSecretStore encrypts at rest with 0600 permissions, reloads cleanly without Keychain, and protects corrupted vaults")
    func testLocalEncryptedSecretStoreEncryptionPermissionsAndCorruptionSafety() throws {
        let root = try makeTempDir("local-enc-vault")
        defer { try? FileManager.default.removeItem(at: root) }
        let authDir = root.appendingPathComponent("Auth", isDirectory: true)

        let store = LocalEncryptedSecretStore(directory: authDir)
        #expect(try store.secret(forAccount: KeychainAccount.steamID64) == nil)
        #expect(!store.hasSecret(forAccount: KeychainAccount.steamID64))

        try store.setSecret("76561198000012345", forAccount: KeychainAccount.steamID64)
        try store.setSecret("super_secret_token_xyz", forAccount: KeychainAccount.retroAchievementsToken)

        // Verify disk files exist, are 0700/0600, and DO NOT contain plaintext secrets!
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: authDir.path)
        let vaultAttrs = try FileManager.default.attributesOfItem(atPath: store.vaultURL.path)
        let keyAttrs = try FileManager.default.attributesOfItem(atPath: store.keyURL.path)
        #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)
        #expect((vaultAttrs[.posixPermissions] as? Int) == 0o600)
        #expect((keyAttrs[.posixPermissions] as? Int) == 0o600)

        let rawDisk = try Data(contentsOf: store.vaultURL)
        #expect(rawDisk.range(of: Data("super_secret_token_xyz".utf8)) == nil)
        #expect(rawDisk.range(of: Data("76561198000012345".utf8)) == nil)

        // Fresh instance decrypts & reads both secrets cleanly with zero Keychain calls.
        let reloaded = LocalEncryptedSecretStore(directory: authDir)
        #expect(try reloaded.secret(forAccount: KeychainAccount.steamID64) == "76561198000012345")
        #expect(try reloaded.secret(forAccount: KeychainAccount.retroAchievementsToken) == "super_secret_token_xyz")

        // Deleting all entries removes vault.enc cleanly.
        try reloaded.deleteSecret(forAccount: KeychainAccount.steamID64)
        try reloaded.deleteSecret(forAccount: KeychainAccount.retroAchievementsToken)
        #expect(!FileManager.default.fileExists(atPath: store.vaultURL.path))

        // Corrupted vault.enc MUST throw and NEVER be silently overwritten!
        try Data("corrupted-ciphertext".utf8).write(to: store.vaultURL)
        let corrupted = LocalEncryptedSecretStore(directory: authDir)
        do {
            _ = try corrupted.secret(forAccount: KeychainAccount.steamID64)
            Issue.record("Expected corruptedVaultData on tampered vault.enc")
        } catch KeychainStoreError.corruptedVaultData {
            // Expected
        }
        do {
            try corrupted.setSecret("overwrite", forAccount: KeychainAccount.steamID64)
            Issue.record("Expected setSecret to refuse overwriting corrupted vault.enc")
        } catch KeychainStoreError.corruptedVaultData {
            // Expected
        }
        #expect(try Data(contentsOf: store.vaultURL) == Data("corrupted-ciphertext".utf8))
    }

    @Test("Steam QR achievements propagate schema errors, survive duplicate keys, fall back to GetTopAchievements, and never hit legacy 403")
    func testSteamQRAchievementFailurePropagationDuplicateKeysAndFallback() async throws {
        let root = try makeTempDir("steam-ach-edge")
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try SQLiteDatabase(path: root.appendingPathComponent("test.sqlite").path)
        let repo = LibraryRepository(database: db, deviceID: "test-dev")

        try await repo.upsertOwnedSteamGames([SteamOwnedGame(appID: 1145360, title: "Hades", playtimeSeconds: 3600, lastPlayedAt: nil)], accountID: "76561198000000001")
        let libGame = try #require(try await repo.fetchLibraryGames().first)

        let hdr = Data("{\"alg\":\"none\"}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let pay = Data("{\"sub\":\"76561198000000001\",\"exp\":4102444800}".utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let validJWT = "\(hdr).\(pay).sig"

        let store = InMemorySecretStore()
        try store.setSecret(validJWT, forAccount: KeychainAccount.steamAccessToken)
        try store.setSecret("refresh_tok", forAccount: KeychainAccount.steamRefreshToken)

        struct MockHTTP: ArtworkHTTPClient {
            let handler: @Sendable (URLRequest) async throws -> ArtworkHTTPResponse
            func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse {
                try await handler(request)
            }
        }
        final class AtomicBoolFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var flag = false
            var value: Bool { lock.withLock { flag } }
            func set() { lock.withLock { flag = true } }
        }

        // Case 0: Happy-path `IPlayerService/GetGameAchievements` + `GetUserAchievements` internal_key join
        do {
            let http = MockHTTP { req in
                let url = req.url?.absoluteString ?? ""
                if url.contains("GetGameAchievements") {
                    let json = """
                    {"response":{"achievements":[
                        {"internal_name":"ACH_1","localized_name":"Escaped Tartarus","localized_desc":"Clear Tartarus","internal_key":256},
                        {"internal_name":"ACH_2","localized_name":"Escaped Asphodel","localized_desc":"Clear Asphodel","internal_key":257}
                    ]}}
                    """
                    return ArtworkHTTPResponse(statusCode: 200, headers: ["x-eresult": "1"], data: Data(json.utf8))
                }
                if url.contains("GetUserAchievements") {
                    let json = """
                    {"response":{"achievements":[
                        {"internal_key":256,"unlocked":true,"unlock_time":1700000000},
                        {"internal_key":257,"unlocked":false,"unlock_time":0}
                    ]}}
                    """
                    return ArtworkHTTPResponse(statusCode: 200, headers: ["x-eresult": "1"], data: Data(json.utf8))
                }
                return ArtworkHTTPResponse(statusCode: 403, headers: [:], data: Data())
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, repository: repo)
            let upserted = try await svc.syncSteamAchievements(for: libGame.game, steamID64: "76561198000000002")
            #expect(upserted == 2)
            let rows = try await repo.fetchAchievements(forGameID: libGame.id, steamAccountID: "76561198000000002", raAccountID: nil)
            #expect(rows.count == 2)
            #expect(rows.first(where: { $0.externalID == "ACH_1" })?.unlockedAt == Date(timeIntervalSince1970: 1_700_000_000))
            #expect(rows.first(where: { $0.externalID == "ACH_2" })?.isUnlocked == false)
        }

        // Case 1: Schema transport/5xx failure MUST surface an error (never succeed silently with 0!)
        do {
            let legacyCalled = AtomicBoolFlag()
            let http = MockHTTP { req in
                let url = req.url?.absoluteString ?? ""
                if url.contains("ISteamUserStats/GetPlayerAchievements") {
                    legacyCalled.set()
                    return ArtworkHTTPResponse(statusCode: 403, headers: [:], data: Data())
                }
                if url.contains("GetGameAchievements") {
                    return ArtworkHTTPResponse(statusCode: 503, headers: [:], data: Data())
                }
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"response\":{}}".utf8))
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, repository: repo)
            let outcome = await svc.syncSingleGameDetailed(libGame, steamID64: "76561198000000001")
            #expect(outcome.errorMessage != nil)
            #expect(!outcome.sessionExpired)
            #expect(!legacyCalled.value)
        }

        // Case 2: Duplicate `internal_key` in schema + `GetUserAchievements` returning eResult 15 -> falls back to `GetTopAchievementsForGames` without crashing and never calls legacy endpoint!
        do {
            let legacyCalled = AtomicBoolFlag()
            let http = MockHTTP { req in
                let url = req.url?.absoluteString ?? ""
                if url.contains("ISteamUserStats/GetPlayerAchievements") {
                    legacyCalled.set()
                    return ArtworkHTTPResponse(statusCode: 403, headers: [:], data: Data())
                }
                if url.contains("GetGameAchievements") {
                    let json = """
                    {"response":{"achievements":[
                        {"internal_name":"ACH_1","localized_name":"Escaped Tartarus","localized_desc":"Clear Tartarus","internal_key":256},
                        {"internal_name":"ACH_1_DUP","localized_name":"Duplicate Key","localized_desc":"Dup","internal_key":256}
                    ]}}
                    """
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
                }
                if url.contains("GetUserAchievements") {
                    return ArtworkHTTPResponse(statusCode: 200, headers: ["x-eresult": "15"], data: Data("{\"response\":{}}".utf8))
                }
                if url.contains("GetTopAchievementsForGames") {
                    let json = """
                    {"response":{"games":[{"appid":1145360,"total_achievements":1,"achievements":[
                        {"statid":256,"bit":0,"name":"Escaped Tartarus","desc":"Clear Tartarus","player_percent_unlocked":"70.0"}
                    ]}]}}
                    """
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
                }
                return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, repository: repo)
            let outcome = await svc.syncSingleGameDetailed(libGame, steamID64: "76561198000000001")
            #expect(outcome.errorMessage == nil)
            #expect(!outcome.sessionExpired)
            #expect(!legacyCalled.value)
            let rows = try await repo.fetchAchievements(forGameID: libGame.id, steamAccountID: "76561198000000001", raAccountID: nil)
            #expect(rows.count == 2)
            #expect(rows.filter(\.isUnlocked).count == 1)
            #expect(rows.first(where: { $0.externalID == "ACH_1" })?.isUnlocked == true)
        }

        // Case 3: Revoked token returning HTTP 401 on `GetGameAchievements` MUST set `sessionExpired = true`!
        do {
            let http = MockHTTP { req in
                let url = req.url?.absoluteString ?? ""
                if url.contains("GetGameAchievements") {
                    return ArtworkHTTPResponse(statusCode: 401, headers: ["x-eresult": "27"], data: Data())
                }
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"response\":{}}".utf8))
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, repository: repo)
            let outcome = await svc.syncSingleGameDetailed(libGame, steamID64: "76561198000000001")
            #expect(outcome.sessionExpired)
            #expect(outcome.errorMessage != nil)
        }

        // Case 4: Secondary fallback (`GetTopAchievementsForGames`) returning empty `games: []` OR unmatchable titles
        // MUST surface an error instead of committing a false 0-unlock success!
        for badTopJSON in [
            "{\"response\":{\"games\":[]}}",
            "{\"response\":{\"games\":[{\"appid\":1145360,\"total_achievements\":1,\"achievements\":[{\"statid\":999,\"bit\":0,\"name\":\"Nonexistent Achievement\"}]}]}}"
        ] {
            let http = MockHTTP { req in
                let url = req.url?.absoluteString ?? ""
                if url.contains("GetGameAchievements") {
                    let json = "{\"response\":{\"achievements\":[{\"internal_name\":\"ACH_1\",\"localized_name\":\"Escaped Tartarus\",\"localized_desc\":\"Clear Tartarus\",\"internal_key\":256}]}}"
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
                }
                if url.contains("GetUserAchievements") {
                    return ArtworkHTTPResponse(statusCode: 200, headers: ["x-eresult": "15"], data: Data("{\"response\":{}}".utf8))
                }
                if url.contains("GetTopAchievementsForGames") {
                    return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(badTopJSON.utf8))
                }
                return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
            }
            let svc = AchievementsService(httpClient: http, secretStore: store, repository: repo)
            let outcome = await svc.syncSingleGameDetailed(libGame, steamID64: "76561198000000001")
            #expect(outcome.errorMessage != nil)
            #expect(!outcome.sessionExpired)
        }
    }

    @Test("EmulatorSuggestionCatalog covers every emulated console with Apple Silicon native choices and one recommendation")
    func testEmulatorSuggestionCatalogAndPreferences() async throws {
        // Every emulated PlatformSystem (excluding .other) must have at least one suggested emulator
        // and exactly one marked isRecommended.
        for system in PlatformSystem.allCases where system.isEmulated && system != .other {
            let options = EmulatorSuggestionCatalog.options(for: system)
            #expect(!options.isEmpty, "Missing emulator suggestions for \(system.rawValue)")
            let recommended = options.filter(\.isRecommended)
            #expect(recommended.count == 1, "Expected exactly one recommendation for \(system.rawValue)")
            #expect(options.first?.isRecommended == true)
            for opt in options {
                #expect(opt.suggestion.runnerID.isEmulator)
                #expect(opt.suggestion.supportedSystems.contains(system))
            }
        }

        // Switch 1 offers MacGlantine (Switch 1 & 2, Recommended) plus individual Switch 1 (Ryubing) and others.
        let switch1 = EmulatorSuggestionCatalog.options(for: .nintendoSwitch)
        #expect(switch1.first?.suggestion.runnerID == .switchMetal)
        #expect(switch1.map(\.suggestion.runnerID).contains(.ryubing))
        #expect(switch1.map(\.suggestion.runnerID).contains(.lichii))
        #expect(switch1.map(\.suggestion.runnerID).contains(.eglantine))

        // Switch 2 offers MacGlantine (Recommended) + Lichii + Eglantine, never Switch 1-only Ryubing.
        let switch2 = EmulatorSuggestionCatalog.options(for: .nintendoSwitch2)
        #expect(switch2.first?.suggestion.runnerID == .switchMetal)
        #expect(!switch2.map(\.suggestion.runnerID).contains(.ryubing))
        #expect(switch2.map(\.suggestion.runnerID).contains(.lichii))

        // PS2 strictly uses Apple Silicon native ARMSX2 and Play! (zero Rosetta emulators).
        let ps2 = EmulatorSuggestionCatalog.options(for: .ps2)
        #expect(ps2.map(\.suggestion.runnerID) == [.armsx2, .playPS2])

        // Verify RunnerRegistry honors override > preferredSystemRunnerID > recommended suggestion.
        let root = try makeTempDir("runner-pref")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let rtMgr = RuntimeManager(paths: paths, applicationsDirectory: root.appendingPathComponent("Apps", isDirectory: true))
        let registry = RunnerRegistry(runtimeManager: rtMgr, paths: paths)

        let switchGame = GameRecord(canonicalKey: "rom:switch:1", title: "Odyssey", source: .rom, platformSystem: .nintendoSwitch)
        #expect(registry.resolveRunner(for: switchGame, installation: nil, override: nil)?.id == .switchMetal)
        #expect(registry.resolveRunner(for: switchGame, installation: nil, override: nil, preferredSystemRunnerID: .ryubing)?.id == .ryubing)
        let explicitOverride = GameOverride(gameID: switchGame.id, runnerID: .lichii)
        #expect(registry.resolveRunner(for: switchGame, installation: nil, override: explicitOverride, preferredSystemRunnerID: .ryubing)?.id == .lichii)

        // Verify nested managed `.app` resolution & StandaloneEmulatorRunner CLI launch arguments (Cemu `-f -g <rom>`).
        let nestedAppBin = paths.runtimesDirectory
            .appendingPathComponent("cemu/2.6/Cemu-macos-arm64/Cemu.app/Contents/MacOS/Cemu")
        try FileManager.default.createDirectory(at: nestedAppBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: nestedAppBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nestedAppBin.path)
        let currentLink = paths.runtimesDirectory.appendingPathComponent("cemu/current")
        try FileManager.default.createSymbolicLink(atPath: currentLink.path, withDestinationPath: "2.6")

        let romURL = root.appendingPathComponent("botw.wua")
        try Data("wua".utf8).write(to: romURL)
        let wiiUGame = GameRecord(canonicalKey: "rom:wiiu:1", title: "Breath", source: .rom, platformSystem: .wiiU)
        let cemuRunner = try #require(registry.runner(for: .cemu))
        let cemuPlan = try await cemuRunner.prepareLaunch(
            game: wiiUGame,
            installation: GameInstallation(gameID: wiiUGame.id, buildVariant: .rom, installOwner: .user, installPath: romURL.path),
            displayPolicy: .couchFullscreen,
            profile: nil,
            override: nil,
            credentialHandoff: nil
        )
        if case let .spawnProcess(exe, args, _, _) = cemuPlan.action {
            #expect(exe.lastPathComponent == "Cemu")
            #expect(args == ["-f", "-g", romURL.path])
        } else {
            Issue.record("Expected spawnProcess for Cemu standalone runner")
        }
    }

    @Test("RuntimeUpdateService.checkEmulatorUpdate prefers arm64 assets, rejects x86_64 builds, and falls back to external release pages")
    func testGenericEmulatorUpdateChecksAppleSiliconOnly() async throws {
        let root = try makeTempDir("emu-arm64-check")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let shaHex = String(repeating: "b", count: 64)

        let mockHTTP = MockSteamHTTPClient { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("azahar-emu/azahar") {
                let json = """
                [
                  {
                    "tag_name": "2121.0",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/azahar-emu/azahar/releases/tag/2121.0",
                    "assets": [
                      {
                        "name": "azahar-2121.0-macos-x86_64.zip",
                        "browser_download_url": "https://github.com/azahar-emu/azahar/releases/download/2121.0/azahar-2121.0-macos-x86_64.zip",
                        "digest": "sha256:\(shaHex)"
                      },
                      {
                        "name": "azahar-2121.0-macos-arm64.zip",
                        "browser_download_url": "https://github.com/azahar-emu/azahar/releases/download/2121.0/azahar-2121.0-macos-arm64.zip",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  }
                ]
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            if url.contains("ARMSX2/ARMSX2") {
                // Only x86_64 asset present -> MUST be rejected (manualRecommendation, never download Rosetta build!).
                let json = """
                [
                  {
                    "tag_name": "v1.0.0",
                    "prerelease": false,
                    "draft": false,
                    "html_url": "https://github.com/ARMSX2/ARMSX2/releases/tag/v1.0.0",
                    "assets": [
                      {
                        "name": "ARMSX2-macos-x86_64.tar.xz",
                        "browser_download_url": "https://github.com/ARMSX2/ARMSX2/releases/download/v1.0.0/ARMSX2-macos-x86_64.tar.xz",
                        "digest": "sha256:\(shaHex)"
                      }
                    ]
                  }
                ]
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
        }

        let rtMgr = RuntimeManager(paths: paths, applicationsDirectory: root.appendingPathComponent("Apps", isDirectory: true))
        let updater = RuntimeUpdateService(runtimeManager: rtMgr, httpClient: mockHTTP)

        let azaharInfo = await updater.checkEmulatorUpdate(for: .azahar, status: .missing(guidance: ""))
        if case let .installAvailable(ver, url?, _, sha) = azaharInfo.state {
            #expect(ver == "2121.0")
            #expect(url.lastPathComponent == "azahar-2121.0-macos-arm64.zip")
            #expect(sha == shaHex)
        } else {
            Issue.record("Expected Azahar .installAvailable with arm64 zip, got \(azaharInfo.state)")
        }

        // x86_64-only release must never return .installAvailable
        let armsx2Info = await updater.checkEmulatorUpdate(for: .armsx2, status: .missing(guidance: ""))
        if case .manualRecommendation = armsx2Info.state {
            // Expected
        } else {
            Issue.record("Expected ARMSX2 x86_64-only mock to return .manualRecommendation, got \(armsx2Info.state)")
        }

        // External Forgejo release page (Ryubing) returns .manualRecommendation with official URL
        let ryubingInfo = await updater.checkEmulatorUpdate(for: .ryubing, status: .missing(guidance: ""))
        if case let .manualRecommendation(_, pageURL, _) = ryubingInfo.state {
            #expect(pageURL.host == "git.ryujinx.app")
        } else {
            Issue.record("Expected Ryubing .manualRecommendation, got \(ryubingInfo.state)")
        }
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

    /// Writes a minimal valid stored (method 0) ZIP archive containing a single entry with arbitrary name
    /// (used for deterministic zip-slip tests without relying on `/usr/bin/python3` on CI runners).
    private static func writeStoredZipArchive(entryName: String, content: Data, to url: URL) throws {
        let nameBytes = Data(entryName.utf8)
        // IEEE 802.3 CRC-32
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in content {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? ((crc >> 1) ^ 0xEDB8_8320) : (crc >> 1)
            }
        }
        crc ^= 0xFFFF_FFFF

        func appendLE16(_ data: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 2))
        }
        func appendLE32(_ data: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            data.append(Data(bytes: &le, count: 4))
        }

        var zip = Data()
        // Local file header
        appendLE32(&zip, 0x0403_4B50)
        appendLE16(&zip, 20) // version needed
        appendLE16(&zip, 0)  // flags
        appendLE16(&zip, 0)  // compression = stored
        appendLE16(&zip, 0)  // mod time
        appendLE16(&zip, 0)  // mod date
        appendLE32(&zip, crc)
        appendLE32(&zip, UInt32(content.count))
        appendLE32(&zip, UInt32(content.count))
        appendLE16(&zip, UInt16(nameBytes.count))
        appendLE16(&zip, 0)  // extra len
        zip.append(nameBytes)
        zip.append(content)

        let centralOffset = UInt32(zip.count)
        // Central directory header
        appendLE32(&zip, 0x0201_4B50)
        appendLE16(&zip, 20) // version made by
        appendLE16(&zip, 20) // version needed
        appendLE16(&zip, 0)  // flags
        appendLE16(&zip, 0)  // compression = stored
        appendLE16(&zip, 0)  // mod time
        appendLE16(&zip, 0)  // mod date
        appendLE32(&zip, crc)
        appendLE32(&zip, UInt32(content.count))
        appendLE32(&zip, UInt32(content.count))
        appendLE16(&zip, UInt16(nameBytes.count))
        appendLE16(&zip, 0)  // extra len
        appendLE16(&zip, 0)  // comment len
        appendLE16(&zip, 0)  // disk number
        appendLE16(&zip, 0)  // internal attrs
        appendLE32(&zip, 0)  // external attrs
        appendLE32(&zip, 0)  // local header offset
        zip.append(nameBytes)

        let centralSize = UInt32(zip.count) - centralOffset
        // End of central directory record
        appendLE32(&zip, 0x0605_4B50)
        appendLE16(&zip, 0)  // disk number
        appendLE16(&zip, 0)  // central dir disk
        appendLE16(&zip, 1)  // entries on this disk
        appendLE16(&zip, 1)  // total entries
        appendLE32(&zip, centralSize)
        appendLE32(&zip, centralOffset)
        appendLE16(&zip, 0)  // comment len

        try zip.write(to: url, options: .atomic)
    }
}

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
            #expect(menuBar.support == .approximate)
            #expect(menuBar.note != nil)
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
        let ppssppRunner = PPSSPPRunner(runtimeManager: rtMgr, profileStore: profileStore, screenMetricsProvider: { metrics })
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
            #expect(args.contains("--xres"))
            #expect(args.contains("1728"))
            #expect(args.contains("--yres"))
            #expect(args.contains("1080"))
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

        for variantLines in [fullLines, halfLines, noQuietLines] {
            let matrix = try #require(DepotQRParser.extractQRMatrix(from: variantLines))
            #expect(matrix.width >= 29 && matrix.height >= 29 && matrix.width == matrix.height)
            #expect(DepotQRParser.isAwaitingQRSignIn(lines: variantLines))
            #expect(DepotQRParser.isAwaitingQRSignIn(lines: variantLines + ["Waiting for Steam Mobile App confirmation..."]))
            #expect(!DepotQRParser.isAwaitingQRSignIn(lines: variantLines + ["Downloading depot 1245621 (24.50%)"]))
            // Render dark-on-white CGImage with 4-module quiet zone and decode with Apple Vision!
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

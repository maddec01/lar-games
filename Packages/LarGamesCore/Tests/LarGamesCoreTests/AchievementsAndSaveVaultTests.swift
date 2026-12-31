import CryptoKit
import Foundation
import Testing
@testable import LarGamesCore

private final class MockAchievementsHTTPClient: ArtworkHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) throws -> ArtworkHTTPResponse
    private var recorded: [URLRequest] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> ArtworkHTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse {
        lock.withLock { recorded.append(request) }
        return try handler(request)
    }

    func requests() -> [URLRequest] {
        lock.withLock { recorded }
    }
}

@Suite("Unified Achievements and Safe Journaled Save Vault")
struct AchievementsAndSaveVaultTests {

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-pr5-\(name)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func md5Hex(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Builds a minimal valid ISO-9660 PSP image containing `PSP_GAME/PARAM.SFO` and `PSP_GAME/SYSDIR/EBOOT.BIN`.
    private func buildMinimalPSPISO(paramSFO: Data, eboot: Data) -> Data {
        let sector = 2048
        // Sectors: 0..15 empty, 16 PVD, 17 root dir, 18 PSP_GAME dir, 19 SYSDIR dir, 20 PARAM.SFO, 21 EBOOT.BIN
        var iso = Data(count: sector * 22)

        func putLE32(_ val: UInt32, at offset: Int) {
            iso[offset] = UInt8(val & 0xFF)
            iso[offset + 1] = UInt8((val >> 8) & 0xFF)
            iso[offset + 2] = UInt8((val >> 16) & 0xFF)
            iso[offset + 3] = UInt8((val >> 24) & 0xFF)
        }

        func makeDirRecord(name: String, lba: UInt32, size: UInt32, isDir: Bool) -> Data {
            let nameBytes = Array(name.utf8)
            var recLen = 33 + nameBytes.count
            if recLen % 2 == 1 { recLen += 1 }
            var rec = Data(count: recLen)
            rec[0] = UInt8(recLen)
            rec[2] = UInt8(lba & 0xFF)
            rec[3] = UInt8((lba >> 8) & 0xFF)
            rec[4] = UInt8((lba >> 16) & 0xFF)
            rec[5] = UInt8((lba >> 24) & 0xFF)
            rec[10] = UInt8(size & 0xFF)
            rec[11] = UInt8((size >> 8) & 0xFF)
            rec[12] = UInt8((size >> 16) & 0xFF)
            rec[13] = UInt8((size >> 24) & 0xFF)
            rec[25] = isDir ? 0x02 : 0x00
            rec[32] = UInt8(nameBytes.count)
            for (i, b) in nameBytes.enumerated() {
                rec[33 + i] = b
            }
            return rec
        }

        // Sector 16: Primary Volume Descriptor
        let pvd = 16 * sector
        iso[pvd] = 1
        let cd001 = Array("CD001".utf8)
        for (i, b) in cd001.enumerated() { iso[pvd + 1 + i] = b }
        putLE32(17, at: pvd + 156 + 2)
        putLE32(UInt32(sector), at: pvd + 156 + 10)

        // Sector 17: root directory containing PSP_GAME
        let pspGameRec = makeDirRecord(name: "PSP_GAME", lba: 18, size: UInt32(sector), isDir: true)
        iso.replaceSubrange((17 * sector)..<(17 * sector + pspGameRec.count), with: pspGameRec)

        // Sector 18: PSP_GAME containing PARAM.SFO and SYSDIR
        let sfoRec = makeDirRecord(name: "PARAM.SFO;1", lba: 20, size: UInt32(paramSFO.count), isDir: false)
        let sysRec = makeDirRecord(name: "SYSDIR", lba: 19, size: UInt32(sector), isDir: true)
        let sec18 = 18 * sector
        iso.replaceSubrange(sec18..<(sec18 + sfoRec.count), with: sfoRec)
        iso.replaceSubrange((sec18 + sfoRec.count)..<(sec18 + sfoRec.count + sysRec.count), with: sysRec)

        // Sector 19: SYSDIR containing EBOOT.BIN
        let ebootRec = makeDirRecord(name: "EBOOT.BIN;1", lba: 21, size: UInt32(eboot.count), isDir: false)
        iso.replaceSubrange((19 * sector)..<(19 * sector + ebootRec.count), with: ebootRec)

        // Sector 20: PARAM.SFO
        iso.replaceSubrange((20 * sector)..<(20 * sector + paramSFO.count), with: paramSFO)
        // Sector 21: EBOOT.BIN
        iso.replaceSubrange((21 * sector)..<(21 * sector + eboot.count), with: eboot)

        return iso
    }

    // MARK: 1. RetroAchievements Hasher (Cartridge Headers + N64 Swaps + PSP ISO)

    @Test("RetroAchievementsHasher strips iNES/SMC headers, normalizes N64 byte orders, and hashes PSP ISO PARAM.SFO + EBOOT.BIN")
    func testRetroAchievementsHashers() throws {
        let root = try makeTempDir("ra-hasher")
        defer { try? FileManager.default.removeItem(at: root) }

        // NES with 16-byte iNES header
        let nesBody = Data(repeating: 0xAB, count: 4096)
        var nesHeader = Data([0x4E, 0x45, 0x53, 0x1A]) + Data(repeating: 0x00, count: 12)
        nesHeader.append(nesBody)
        let nesURL = root.appendingPathComponent("mario.nes")
        try nesHeader.write(to: nesURL)
        let nesHash = try RetroAchievementsHasher.hashROM(at: nesURL, system: .nes)
        #expect(nesHash.raMD5 == md5Hex(nesBody))
        #expect(nesHash.canonicalKey == "rom:nes:\(md5Hex(nesBody))")

        // SNES with 512-byte SMC header vs headerless
        let snesBody = Data((0..<2048).map { UInt8($0 % 251) })
        let snesHeaderlessURL = root.appendingPathComponent("chrono.sfc")
        try snesBody.write(to: snesHeaderlessURL)
        var snesWithSMC = Data(repeating: 0xFF, count: 512)
        snesWithSMC.append(snesBody)
        let snesSMCURL = root.appendingPathComponent("chrono.smc")
        try snesWithSMC.write(to: snesSMCURL)
        let h1 = try RetroAchievementsHasher.hashROM(at: snesHeaderlessURL, system: .snes)
        let h2 = try RetroAchievementsHasher.hashROM(at: snesSMCURL, system: .snes)
        #expect(h1.raMD5 == md5Hex(snesBody))
        #expect(h2.raMD5 == h1.raMD5)

        // N64 `.z64`, `.v64` (16-bit byte-swapped), `.n64` (32-bit word-swapped)
        let z64Data = Data([0x80, 0x37, 0x12, 0x40, 0x11, 0x22, 0x33, 0x44])
        let v64Data = Data([0x37, 0x80, 0x40, 0x12, 0x22, 0x11, 0x44, 0x33])
        let n64Data = Data([0x40, 0x12, 0x37, 0x80, 0x44, 0x33, 0x22, 0x11])
        let zURL = root.appendingPathComponent("ocarina.z64")
        let vURL = root.appendingPathComponent("ocarina.v64")
        let nURL = root.appendingPathComponent("ocarina.n64")
        try z64Data.write(to: zURL)
        try v64Data.write(to: vURL)
        try n64Data.write(to: nURL)
        let hz = try RetroAchievementsHasher.hashROM(at: zURL, system: .n64)
        let hv = try RetroAchievementsHasher.hashROM(at: vURL, system: .n64)
        let hn = try RetroAchievementsHasher.hashROM(at: nURL, system: .n64)
        #expect(hz.raMD5 == md5Hex(z64Data))
        #expect(hv.raMD5 == hz.raMD5)
        #expect(hn.raMD5 == hz.raMD5)

        // PSP ISO (`PARAM.SFO || EBOOT.BIN`)
        let sfoBytes = Data("PSF\u{00}PSP_PARAM_SFO_CONTENT".utf8)
        let ebootBytes = Data("ELF_PSP_EBOOT_BINARY_PAYLOAD".utf8)
        let isoBytes = buildMinimalPSPISO(paramSFO: sfoBytes, eboot: ebootBytes)
        let isoURL = root.appendingPathComponent("crisis.iso")
        try isoBytes.write(to: isoURL)
        let pspHash = try RetroAchievementsHasher.hashROM(at: isoURL, system: .psp)
        #expect(pspHash.raMD5 == md5Hex(sfoBytes + ebootBytes))
    }

    // MARK: 2. RA One-Time Token Exchange, Dual Timestamps, Steam Sync & Conflicting RetroArch Config Zero-Leak Gate

    @Test("RA login discards password, syncs separate softcore/hardcore timestamps, promotes ROM, and RetroArch leaks zero tokens under Save Current/New Config")
    func testAchievementsAndRetroArchZeroLeakGate() async throws {
        let root = try makeTempDir("ach-ra-gate")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let secrets = InMemorySecretStore()

        // Create provisional SNES ROM + Steam game
        let romDir = root.appendingPathComponent("ROMs/SNES", isDirectory: true)
        try FileManager.default.createDirectory(at: romDir, withIntermediateDirectories: true)
        let romURL = romDir.appendingPathComponent("Super Metroid.sfc")
        let romBytes = Data(repeating: 0x42, count: 2048)
        try romBytes.write(to: romURL)
        let expectedROMMD5 = md5Hex(romBytes)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "rom-provisional:snes:folder1:Super Metroid.sfc",
                title: "Super Metroid",
                source: .rom,
                platformSystem: .snes,
                buildVariant: .rom,
                installOwner: .user,
                installPath: romURL.path
            ),
            DiscoveredGameItem(
                canonicalKey: "steam:1145360",
                title: "Hades",
                source: .steam,
                platformSystem: .macOS,
                steamAppID: 1145360,
                buildVariant: .macOS,
                installOwner: .steam,
                installPath: root.path
            ),
        ], scannedScopes: [])

        try secrets.setSecret("STEAM_TEST_KEY", forAccount: KeychainAccount.steamWebAPIKey)

        let mockHTTP = MockAchievementsHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("dorequest.php") && req.httpMethod == "POST" {
                let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
                #expect(body.contains("r=login"))
                #expect(body.contains("p=MySuperSecretPass%21"))
                // Password MUST NEVER appear in URL query string!
                #expect(!urlStr.contains("MySuperSecretPass"))
                return ArtworkHTTPResponse(
                    statusCode: 200,
                    headers: [:],
                    data: Data(#"{"Success":true,"User":"RetroHero","Token":"RA_TOKEN_999"}"#.utf8)
                )
            } else if urlStr.contains("r=gameid") && urlStr.contains(expectedROMMD5) {
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(#"{"Success":true,"GameID":428}"#.utf8))
            } else if urlStr.contains("API_GetGameInfoAndUserProgress.php") {
                let json = """
                {
                  "Achievements": {
                    "101": {
                      "ID": 101,
                      "Title": "First Morph Ball",
                      "Description": "Collect the Morph Ball",
                      "Points": 10,
                      "BadgeName": "12345",
                      "DateEarned": "2026-01-10 12:00:00",
                      "DateEarnedHardcore": "2026-01-12 18:30:00"
                    },
                    "102": {
                      "ID": 102,
                      "Title": "Softcore Only",
                      "Description": "Beat Ridley",
                      "Points": 25,
                      "BadgeName": "12346",
                      "DateEarned": "2026-01-11 09:00:00"
                    }
                  }
                }
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            } else if urlStr.contains("GetSchemaForGame") {
                let json = """
                {"game":{"availableGameStats":{"achievements":[{"name":"ACH_ESCAPE","displayName":"Is There No Escape?","description":"Clear Tartarus","icon":"https://cdn.example/hades.png"}]}}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            } else if urlStr.contains("GetPlayerAchievements") {
                let json = """
                {"playerstats":{"success":true,"achievements":[{"apiname":"ACH_ESCAPE","achieved":1,"unlocktime":1700000000}]}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
        }

        let service = AchievementsService(httpClient: mockHTTP, secretStore: secrets, repository: repo)

        // 1. One-time password-to-token exchange
        let sessionInfo = try await service.loginRetroAchievements(
            username: "RetroHero",
            password: "MySuperSecretPass!",
            webAPIKey: "RA_WEB_KEY"
        )
        #expect(sessionInfo.username == "RetroHero")
        #expect(sessionInfo.hasToken)
        #expect(sessionInfo.hasWebAPIKey)
        #expect(try secrets.secret(forAccount: KeychainAccount.retroAchievementsToken) == "RA_TOKEN_999")
        // Verify password was NEVER stored anywhere in SecretStore!
        for account in [
            KeychainAccount.retroAchievementsUsername,
            KeychainAccount.retroAchievementsToken,
            KeychainAccount.retroAchievementsWebAPIKey,
        ] {
            let val = try secrets.secret(forAccount: account) ?? ""
            #expect(!val.contains("MySuperSecretPass"))
        }

        // 2. Sync all achievements (Steam + RA) & verify ROM promotion + separate softcore/hardcore timestamps!
        let initialGames = try await repo.fetchLibraryGames()
        let summary = await service.syncAll(games: initialGames, steamID64: "76561198000000001")
        #expect(summary.steamGamesSynced == 1)
        #expect(summary.raGamesSynced == 1)
        #expect(summary.promotedROMsCount == 1)
        #expect(summary.totalAchievementsUpserted == 3)

        let promotedGames = try await repo.fetchLibraryGames()
        let snesGame = try #require(promotedGames.first { $0.game.title == "Super Metroid" })
        #expect(snesGame.game.canonicalKey == "rom:snes:\(expectedROMMD5)")

        let feed = try await repo.fetchUnifiedAchievementFeed()
        #expect(feed.count == 3)
        let morph = try #require(feed.first { $0.achievement.title == "First Morph Ball" })
        #expect(morph.achievement.unlockedAt != nil)
        #expect(morph.achievement.hardcoreUnlockedAt != nil)
        #expect(morph.achievement.hardcoreUnlockedAt! > morph.achievement.unlockedAt!)
        let softcoreOnly = try #require(feed.first { $0.achievement.title == "Softcore Only" })
        #expect(softcoreOnly.achievement.unlockedAt != nil)
        #expect(softcoreOnly.achievement.hardcoreUnlockedAt == nil)

        // 3. Populated Conflicting-Config RetroArch RA Gate:
        //    Simulate a real RetroArch process performing Save Current Config, Save New Config (to rgui_config_directory),
        //    and writing `retroarch-keychain.cfg` sidecar — proving user's real `retroarch.cfg` and `rgui_config_directory`
        //    stay 100% untouched & free of `cheevos_token`, and `RunTmp/<sessionId>` is deleted on exit!
        let userRAConfigDir = root.appendingPathComponent("UserRA", isDirectory: true)
        let userRguiDir = root.appendingPathComponent("UserRGUI", isDirectory: true)
        let raCoresDir = userRAConfigDir.appendingPathComponent("cores", isDirectory: true)
        try FileManager.default.createDirectory(at: raCoresDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userRguiDir, withIntermediateDirectories: true)
        try Data("core".utf8).write(to: raCoresDir.appendingPathComponent("snes9x_libretro.dylib"))

        let baseConfigURL = userRAConfigDir.appendingPathComponent("retroarch.cfg")
        let conflictingConfig = """
        #include "sidecar-secret.cfg"
        config_save_on_exit = "true"
        rgui_config_directory = "\(userRguiDir.path)"
        cheevos_enable = "false"
        cheevos_token = "OLD_LEAKED_TOKEN"
        video_fullscreen = "true"
        audio_driver = "coreaudio"
        """
        try Data(conflictingConfig.utf8).write(to: baseConfigURL)
        let baseHashBefore = try DurableFileIO.sha256File(at: baseConfigURL)

        // Fake RetroArch app executable that parses `--config <cfg>` (first-key-wins!), verifies
        // `config_save_on_exit == false` and `cheevos_token == RA_TOKEN_999`, simulates Save Current Config,
        // Save New Config into the parsed `rgui_config_directory`, and writes `retroarch-keychain.cfg` beside `--config`!
        let fakeApps = root.appendingPathComponent("Apps", isDirectory: true)
        let fakeRABin = fakeApps.appendingPathComponent("RetroArch.app/Contents/MacOS/RetroArch")
        try FileManager.default.createDirectory(at: fakeRABin.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        CFG=""
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "--config" ]; then CFG="$2"; shift 2; else shift; fi
        done
        # First-key-wins lookup for rgui_config_directory & cheevos_token
        RGUI=$(grep -m1 '^rgui_config_directory = ' "$CFG" | sed -E 's/^[^=]+= "(.*)"$/\\1/')
        TOK=$(grep -m1 '^cheevos_token = ' "$CFG" | sed -E 's/^[^=]+= "(.*)"$/\\1/')
        SAVE_EXIT=$(grep -m1 '^config_save_on_exit = ' "$CFG" | sed -E 's/^[^=]+= "(.*)"$/\\1/')
        [ "$TOK" = "RA_TOKEN_999" ] || exit 11
        [ "$SAVE_EXIT" = "false" ] || exit 12
        # Simulate Save Current Configuration + Save New Configuration + retroarch-keychain.cfg sidecar
        echo 'cheevos_token = "RA_TOKEN_999"' >> "$CFG"
        echo 'cheevos_token = "RA_TOKEN_999"' > "$RGUI/new-saved-config.cfg"
        echo 'cheevos_token = "RA_TOKEN_999"' > "$(dirname "$CFG")/retroarch-keychain.cfg"
        exit 0
        """
        try Data(script.utf8).write(to: fakeRABin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeRABin.path)

        let rtManager = RuntimeManager(paths: paths, applicationsDirectory: fakeApps)
        let raRunner = RetroArchRunner(runtimeManager: rtManager, paths: paths, userConfigDirectory: userRAConfigDir)
        let handoff = await service.buildRetroArchCredentialHandoff(hardcoreEnabled: true)
        #expect(handoff?.retroAchievementsToken == "RA_TOKEN_999")
        #expect(handoff?.retroAchievementsHardcore == true)

        let plan = try await raRunner.prepareLaunch(
            game: snesGame.game,
            installation: try #require(snesGame.primaryInstallation),
            displayPolicy: .desktopWindow,
            profile: nil,
            override: nil,
            credentialHandoff: handoff
        )
        let ephemDir = try #require(plan.ephemeralSessionDirectory)
        let ephemCfg = ephemDir.appendingPathComponent("retroarch.cfg")
        let cfgText = try String(contentsOf: ephemCfg, encoding: .utf8)
        #expect(!cfgText.contains("#include"))
        #expect(!cfgText.contains("OLD_LEAKED_TOKEN"))
        #expect(cfgText.contains("cheevos_token = \"RA_TOKEN_999\""))
        #expect(cfgText.contains("cheevos_hardcore_mode_enable = \"true\""))

        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await monitor.startupReconcile()
        _ = try await monitor.launch(plan: plan)
        for _ in 0..<80 {
            if !(await monitor.isGameLocked(snesGame.id)) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!(await monitor.isGameLocked(snesGame.id)))

        // Assert zero token leaks anywhere in user config or user RGUI dir, AND RunTmp/<sessionId> deleted!
        let baseHashAfter = try DurableFileIO.sha256File(at: baseConfigURL)
        #expect(baseHashAfter == baseHashBefore)
        let userRguiFiles = try FileManager.default.contentsOfDirectory(atPath: userRguiDir.path)
        #expect(userRguiFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: ephemDir.path))
    }

    // MARK: 3. Ludusavi Registry Notice, Unmounted Volume Status, Deduplication & Live Locks

    @Test("Ludusavi surfaces unsupported registry paths, unmounted volumes record unavailable, unchanged post-exit deduplicates, and live sessions block vault ops")
    func testLudusaviUnavailableDedupAndLocks() async throws {
        let root = try makeTempDir("sv-dedup")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let rtManager = RuntimeManager(paths: paths)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await monitor.startupReconcile()
        let vault = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths)

        // 1. Ludusavi manifest expansion for Hollow Knight Windows build surfaces registry notice!
        let hkGame = GameRecord(canonicalKey: "steam:367520", title: "Hollow Knight", source: .steam, platformSystem: .windows, steamAppID: 367520)
        let hkInst = GameInstallation(gameID: hkGame.id, buildVariant: .windows, installOwner: .lar, installPath: root.path)
        let ludusavi = LudusaviManifestStore.bundled()
        let expanded = ludusavi.expandPaths(for: hkGame, installation: hkInst, paths: paths)
        #expect(!expanded.specs.isEmpty)
        #expect(expanded.unsupportedRegistryPaths == ["HKEY_CURRENT_USER/Software/Team Cherry/Hollow Knight"])
        #expect(expanded.usesSteamCloud == true)

        // 2. Unmounted volume records `.unavailable` (NEVER `.empty`), and unchanged post-exit deduplicates!
        let liveDir = root.appendingPathComponent("LiveSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try Data("save-v1".utf8).write(to: liveDir.appendingPathComponent("slot1.sav"))

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "standalone:demo-save",
                title: "Demo Save",
                source: .standalone,
                platformSystem: .macOS,
                buildVariant: .macOS,
                installOwner: .user,
                installPath: root.path
            ),
        ], scannedScopes: [])
        let storedGame = try #require((try await repo.fetchLibraryGames()).first)
        let gameID = storedGame.game.id
        let instID = try #require(storedGame.primaryInstallation?.id)

        let planWithOffline = ResolvedSavePlan(
            specs: [
                SavePathSpec(rootID: "local", path: liveDir.path, isolation: .gameScoped),
                SavePathSpec(rootID: "external", path: "/Volumes/LAR_UNMOUNTED_TEST_DRIVE_999/Saves", isolation: .gameScoped),
            ],
            unsupportedRegistryPaths: expanded.unsupportedRegistryPaths,
            usesSteamCloud: true
        )

        let snap1Outcome = try await vault.createSnapshot(gameID: gameID, savePlan: planWithOffline, trigger: .postExit, settleMilliseconds: 0)
        guard case let .created(snap1) = snap1Outcome else {
            Issue.record("Expected first snapshot to be created")
            return
        }
        let manifest1 = try #require(snap1.decodedManifest)
        #expect(manifest1.roots.first { $0.rootID == "local" }?.status == .captured)
        #expect(manifest1.roots.first { $0.rootID == "external" }?.status == .unavailable)
        #expect(manifest1.unsupportedRegistryPaths == ["HKEY_CURRENT_USER/Software/Team Cherry/Hollow Knight"])

        // Unchanged second post-exit snapshot returns `.unchanged` with zero duplicate rows!
        let snap2Outcome = try await vault.createSnapshot(gameID: gameID, savePlan: planWithOffline, trigger: .postExit, settleMilliseconds: 0)
        guard case let .unchanged(snap2) = snap2Outcome else {
            Issue.record("Expected unchanged post-exit snapshot to deduplicate")
            return
        }
        #expect(snap2.id == snap1.id)
        #expect((try await repo.fetchSaveSnapshots(gameID: gameID)).count == 1)

        // Active running game blocks snapshot & restore!
        let runPlan = LaunchPlan(
            sessionID: "sess-block-vault",
            gameID: gameID,
            installationID: instID,
            runnerID: .nativeMacOS,
            action: .spawnProcess(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["10"], workingDirectory: root, environment: [:]),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            protectedSaveRoots: [liveDir.path]
        )
        _ = try await monitor.launch(plan: runPlan)
        await #expect(throws: RunnerError.self) {
            _ = try await vault.createSnapshot(gameID: gameID, savePlan: planWithOffline, trigger: .manual, settleMilliseconds: 0)
        }
        await #expect(throws: RunnerError.self) {
            _ = try await vault.restoreSnapshot(snap1)
        }
        await monitor.stopSession(gameID: gameID)
        for _ in 0..<50 {
            if !(await monitor.isGameLocked(gameID)) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: 4. Multi-Root Mid-Apply Rollback, Evicted iCloud Rejection & Path Confinement

    @Test("Multi-root restore rejects evicted iCloud blobs & path escapes pre-flight, and mid-apply failure rolls back exact write-set cleanly")
    func testMultiRootRollbackAndPreFlightChecks() async throws {
        let root = try makeTempDir("sv-rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: RuntimeManager(paths: paths), paths: paths)
        await monitor.startupReconcile()
        let vault = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(canonicalKey: "standalone:multi", title: "MultiRoot", source: .standalone, platformSystem: .macOS, buildVariant: .macOS, installOwner: .user, installPath: root.path),
        ], scannedScopes: [])
        let storedGame = try #require((try await repo.fetchLibraryGames()).first)
        let gameID = storedGame.game.id

        let rootA = root.appendingPathComponent("RootA", isDirectory: true)
        let rootB = root.appendingPathComponent("RootB", isDirectory: true)
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)

        try Data("A-v1".utf8).write(to: rootA.appendingPathComponent("a.sav"))
        try Data("ONLY-v1".utf8).write(to: rootA.appendingPathComponent("only_v1.sav"))
        try Data("B-v1".utf8).write(to: rootB.appendingPathComponent("b.sav"))

        let plan = ResolvedSavePlan(specs: [
            SavePathSpec(rootID: "rootA", path: rootA.path, isolation: .gameScoped),
            SavePathSpec(rootID: "rootB", path: rootB.path, isolation: .gameScoped),
        ])
        guard case let .created(snapV1) = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot v1 failed")
            return
        }

        // Advance live saves to v2 (remove `only_v1.sav`, add `extra_v2.sav`)
        try Data("A-v2".utf8).write(to: rootA.appendingPathComponent("a.sav"))
        try FileManager.default.removeItem(at: rootA.appendingPathComponent("only_v1.sav"))
        try Data("EXTRA-v2".utf8).write(to: rootA.appendingPathComponent("extra_v2.sav"))
        try Data("B-v2".utf8).write(to: rootB.appendingPathComponent("b.sav"))

        // 1. Mid-apply fault after first file write MUST roll back ALL modified/created files cleanly!
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(snapV1, faultInjection: .failDuringApplyAfterFirstWrite)
        }
        #expect(try String(contentsOf: rootA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")
        #expect(try String(contentsOf: rootA.appendingPathComponent("extra_v2.sav"), encoding: .utf8) == "EXTRA-v2")
        #expect(!FileManager.default.fileExists(atPath: rootA.appendingPathComponent("only_v1.sav").path))
        #expect(try String(contentsOf: rootB.appendingPathComponent("b.sav"), encoding: .utf8) == "B-v2")
        #expect(!(await monitor.isGameLocked(gameID)))

        // 2. Manifest path traversal (`../escape.sav`) MUST fail BEFORE modifying ANY live file!
        let badManifest = SaveSnapshotManifest(
            gameID: gameID,
            trigger: .manual,
            roots: [SaveManifestRootEntry(rootID: "rootA", canonicalPath: rootA.path, isolation: .gameScoped, status: .captured, fileCount: 1, totalBytes: 4)],
            files: [SaveManifestFileEntry(rootID: "rootA", relativePath: "../escape.sav", blobSHA256: DurableFileIO.sha256Data(Data("x".utf8)), byteSize: 1, modifiedAt: 0)]
        )
        let badSnap = SaveSnapshotRecord(
            gameID: gameID,
            trigger: .manual,
            contentHash: "bad",
            fileCount: 1,
            totalBytes: 1,
            manifestJSON: String(decoding: try JSONEncoder().encode(badManifest), as: UTF8.self)
        )
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.restoreSnapshot(badSnap)
        }
        #expect(try String(contentsOf: rootA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")

        // 3. Evicted `.icloud` blob placeholder MUST fail BEFORE modifying ANY live file!
        let evictedSHA = try #require(snapV1.decodedManifest?.files.first { $0.relativePath == "a.sav" }?.blobSHA256)
        let blobDir = paths.defaultSaveVaultDirectory.appendingPathComponent("blobs/\(evictedSHA.prefix(2))", isDirectory: true)
        let blobFile = blobDir.appendingPathComponent(evictedSHA)
        let savedBlobData = try Data(contentsOf: blobFile)
        try FileManager.default.removeItem(at: blobFile)
        try Data("stub".utf8).write(to: blobDir.appendingPathComponent(".\(evictedSHA).icloud"))
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.restoreSnapshot(snapV1)
        }
        #expect(try String(contentsOf: rootA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")
        // Restore blob for cleanup sanity
        try FileManager.default.removeItem(at: blobDir.appendingPathComponent(".\(evictedSHA).icloud"))
        try savedBlobData.write(to: blobFile)
    }

    // MARK: 5. Inverse-Write-Set Undo Including Empty Shared-Root `createdPaths` + Sibling Preservation + Provenance Conflict

    @Test("Undo Restore prunes newly created files in an empty shared directory, preserves unrelated sibling saves, and protects externally edited files")
    func testInverseWriteSetUndoWithSharedEmptyRoot() async throws {
        let root = try makeTempDir("sv-undo-shared")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: RuntimeManager(paths: paths), paths: paths)
        await monitor.startupReconcile()
        let vault = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(canonicalKey: "rom:snes:chrono", title: "Chrono Trigger", source: .rom, platformSystem: .snes, buildVariant: .rom, installOwner: .user, installPath: root.path),
        ], scannedScopes: [])
        let storedGame = try #require((try await repo.fetchLibraryGames()).first)
        let gameID = storedGame.game.id

        let scopedDir = root.appendingPathComponent("GameScoped", isDirectory: true)
        let sharedDir = root.appendingPathComponent("SharedRetroArchSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: scopedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)

        try Data("scoped-v1".utf8).write(to: scopedDir.appendingPathComponent("cfg.dat"))
        try Data("chrono-v1".utf8).write(to: sharedDir.appendingPathComponent("Chrono.srm"))
        try Data("mario-sibling".utf8).write(to: sharedDir.appendingPathComponent("Mario.srm"))

        let plan = ResolvedSavePlan(specs: [
            SavePathSpec(rootID: "scoped", path: scopedDir.path, isolation: .gameScoped),
            SavePathSpec(rootID: "shared", path: sharedDir.path, isolation: .sharedDirectory, globPatterns: ["Chrono.*"]),
        ])
        guard case let .created(snapV1) = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot v1 failed")
            return
        }

        // Before restore: scoped has v2 + extra file; sharedDir has NO Chrono.srm (empty for Chrono!) + unrelated Mario.srm!
        try Data("scoped-v2".utf8).write(to: scopedDir.appendingPathComponent("cfg.dat"))
        try Data("autosave-v2".utf8).write(to: scopedDir.appendingPathComponent("autosave.dat"))
        try FileManager.default.removeItem(at: sharedDir.appendingPathComponent("Chrono.srm"))

        let restoreOutcome = try await vault.restoreSnapshot(snapV1)
        #expect(restoreOutcome.promotedToVault == true)
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("cfg.dat"), encoding: .utf8) == "scoped-v1")
        #expect(!FileManager.default.fileExists(atPath: scopedDir.appendingPathComponent("autosave.dat").path))
        #expect(try String(contentsOf: sharedDir.appendingPathComponent("Chrono.srm"), encoding: .utf8) == "chrono-v1")
        #expect(try String(contentsOf: sharedDir.appendingPathComponent("Mario.srm"), encoding: .utf8) == "mario-sibling")

        // Verify user-visible `preRestore` row exists in SQLite
        let snapsAfterRestore = try await repo.fetchSaveSnapshots(gameID: gameID)
        #expect(snapsAfterRestore.contains { $0.trigger == .preRestore })

        // Undo Restore -> MUST restore scoped v2 + autosave, DELETE newly created `Chrono.srm` from sharedDir,
        // AND keep unrelated sibling `Mario.srm` 100% untouched!
        let undoOutcome = try await vault.undoLastRestore(for: gameID, gameTitle: "Chrono Trigger")
        #expect(undoOutcome.deletedCreatedFileCount == 1)
        #expect(undoOutcome.preservedConflictPaths.isEmpty)
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("cfg.dat"), encoding: .utf8) == "scoped-v2")
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("autosave.dat"), encoding: .utf8) == "autosave-v2")
        #expect(!FileManager.default.fileExists(atPath: sharedDir.appendingPathComponent("Chrono.srm").path))
        #expect(try String(contentsOf: sharedDir.appendingPathComponent("Mario.srm"), encoding: .utf8) == "mario-sibling")

        // Now restore again, externally modify `Chrono.srm`, and verify Undo PRESERVES the modified file!
        _ = try await vault.restoreSnapshot(snapV1)
        try Data("user-edited-chrono-after-restore".utf8).write(to: sharedDir.appendingPathComponent("Chrono.srm"))
        let undoWithConflict = try await vault.undoLastRestore(for: gameID, gameTitle: "Chrono Trigger")
        #expect(undoWithConflict.preservedConflictPaths == ["Chrono.srm"])
        #expect(try String(contentsOf: sharedDir.appendingPathComponent("Chrono.srm"), encoding: .utf8) == "user-edited-chrono-after-restore")
    }

    // MARK: 6. Offline Vault Promotion, Kill During `promotingPreRestore`, & Deferred `applying` Volume Recovery Gates

    @Test("Offline vault before promotion + play + relaunch keeps new saves; kill during promotingPreRestore keeps restore & local undo; unmounted applying locks game")
    func testPhaseSafeCrashRecoveryAndOfflineVaultGates() async throws {
        let root = try makeTempDir("sv-recovery-gates")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: RuntimeManager(paths: paths), paths: paths)
        await monitor.startupReconcile()
        let vault = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(canonicalKey: "standalone:gate", title: "GateGame", source: .standalone, platformSystem: .macOS, buildVariant: .macOS, installOwner: .user, installPath: root.path),
        ], scannedScopes: [])
        let storedGame = try #require((try await repo.fetchLibraryGames()).first)
        let gameID = storedGame.game.id

        let saveDir = root.appendingPathComponent("GateSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try Data("save-v1".utf8).write(to: saveDir.appendingPathComponent("progress.sav"))

        let plan = ResolvedSavePlan(specs: [SavePathSpec(rootID: "main", path: saveDir.path, isolation: .gameScoped)])
        guard case let .created(snapV1) = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot v1 failed")
            return
        }

        // Advance to v2
        try Data("save-v2".utf8).write(to: saveDir.appendingPathComponent("progress.sav"))

        // GATE A: Vault goes offline before promotion -> restore succeeds, locks release -> user plays & writes v3 -> relaunch keeps v3 AND promotes preRestore!
        let offlineRestore = try await vault.restoreSnapshot(snapV1, faultInjection: .simulateVaultOfflineOnPromotion)
        #expect(offlineRestore.promotedToVault == false)
        #expect(!(await monitor.isGameLocked(gameID)))
        #expect(try String(contentsOf: saveDir.appendingPathComponent("progress.sav"), encoding: .utf8) == "save-v1")
        #expect((await vault.pendingLocalUndos(for: gameID)).count == 1)

        // User plays & writes new v3 saves!
        try Data("save-v3-after-playing".utf8).write(to: saveDir.appendingPathComponent("progress.sav"))

        // App relaunches when vault is back online -> startup recovery NEVER rolls back `promotingPreRestore`, keeps v3, promotes preRestore -> committed!
        let reportA = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(reportA.promotedPendingCount == 1)
        #expect(reportA.rolledBackApplyingCount == 0)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("progress.sav"), encoding: .utf8) == "save-v3-after-playing")
        #expect((await vault.pendingLocalUndos(for: gameID)).isEmpty)
        let promotedRow = (try await repo.fetchSaveSnapshots(gameID: gameID)).first { $0.id == offlineRestore.preRestoreSnapshotID }
        #expect(promotedRow?.trigger == .preRestore)

        // GATE B: Kill during `promotingPreRestore` keeps the restore AND allows one-click Undo EVEN WHILE VAULT IS OFFLINE!
        let crashRestore = try await vault.restoreSnapshot(snapV1, faultInjection: .crashDuringPromotingPreRestore)
        #expect(crashRestore.promotedToVault == false)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("progress.sav"), encoding: .utf8) == "save-v1")

        // Point vault to an unmounted offline drive so promotion stays offline across restart!
        await vault.setVaultRoot(URL(fileURLWithPath: "/Volumes/LAR_OFFLINE_VAULT_999/SaveVault"))
        let reportB = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(reportB.stillOfflinePromotionCount == 1)
        #expect(reportB.rolledBackApplyingCount == 0)
        // Restored v1 saves are STILL kept!
        #expect(try String(contentsOf: saveDir.appendingPathComponent("progress.sav"), encoding: .utf8) == "save-v1")

        // Even while vault is offline, one-click local Undo restores v3 back cleanly!
        let offlineUndo = try await vault.undoLastRestore(for: gameID, gameTitle: "GateGame")
        #expect(offlineUndo.usedLocalRecoveryCopy == true)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("progress.sav"), encoding: .utf8) == "save-v3-after-playing")

        // GATE C: Plant an `applying` journal on an unmounted volume -> startup recovery defers & locks game against launches!
        let unmountedRestoreID = UUID().uuidString.lowercased()
        let unmountedRecoveryDir = paths.restoreRecoveryDirectory.appendingPathComponent(unmountedRestoreID, isDirectory: true)
        try FileManager.default.createDirectory(at: unmountedRecoveryDir, withIntermediateDirectories: true)
        let unmountedJournal = RestoreJournalRecord(
            schemaVersion: 1,
            restoreID: unmountedRestoreID,
            gameID: gameID,
            targetSnapshotID: snapV1.id,
            preRestoreSnapshotID: UUID().uuidString.lowercased(),
            createdAt: Date(),
            phase: .applying,
            roots: [
                RestoreJournalRootRecord(
                    rootID: "ext",
                    canonicalPath: "/Volumes/LAR_MISSING_EXT_DRIVE_888/Saves",
                    volumeUUID: "FAKE-UUID-1234",
                    isolation: .gameScoped,
                    hadPreExistingFiles: true
                ),
            ],
            overwrittenPaths: [],
            prunedPaths: [],
            createdPaths: [],
            unsupportedRegistryPaths: [],
            usesSteamCloud: false
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try DurableFileIO.atomicWriteDurable(
            try enc.encode(unmountedJournal),
            to: unmountedRecoveryDir.appendingPathComponent("restore-journal.json"),
            mode: 0o600
        )

        let reportC = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(reportC.deferredApplyingCount == 1)
        #expect(await monitor.isGameLocked(gameID))
        #expect((await monitor.pendingRecoveryLockedGameIDs()).contains(gameID))
    }
}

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

    /// Builds a valid Sony PSF `PARAM.SFO` binary buffer containing `DISC_ID`.
    private func buildParamSFO(discID: String) -> Data {
        let keyBytes = Array("DISC_ID\0".utf8)
        let valBytes = Array((discID + "\0").utf8)
        let keyTableStart: UInt32 = 36 // 20 header + 16 single entry
        let dataTableStart: UInt32 = keyTableStart + UInt32(keyBytes.count)
        var sfo = Data(count: Int(dataTableStart) + valBytes.count)

        func putLE32(_ v: UInt32, at off: Int) {
            sfo[off] = UInt8(v & 0xFF)
            sfo[off + 1] = UInt8((v >> 8) & 0xFF)
            sfo[off + 2] = UInt8((v >> 16) & 0xFF)
            sfo[off + 3] = UInt8((v >> 24) & 0xFF)
        }

        // Magic "\0PSF" + version 1.1
        sfo[0] = 0x00; sfo[1] = 0x50; sfo[2] = 0x53; sfo[3] = 0x46
        sfo[4] = 0x01; sfo[5] = 0x01
        putLE32(keyTableStart, at: 8)
        putLE32(dataTableStart, at: 12)
        putLE32(1, at: 16)

        // Entry 0: keyOffset=0, fmt=0x0204 (UTF-8), dataLen, dataMaxLen, dataOffset=0
        sfo[20] = 0; sfo[21] = 0
        sfo[22] = 0x04; sfo[23] = 0x02
        putLE32(UInt32(valBytes.count), at: 24)
        putLE32(UInt32(valBytes.count), at: 28)
        putLE32(0, at: 32)

        sfo.replaceSubrange(Int(keyTableStart)..<Int(dataTableStart), with: keyBytes)
        sfo.replaceSubrange(Int(dataTableStart)..<(Int(dataTableStart) + valBytes.count), with: valBytes)
        return sfo
    }

    /// Builds a minimal valid ISO-9660 PSP image containing `PSP_GAME/PARAM.SFO` and `PSP_GAME/SYSDIR/EBOOT.BIN`.
    private func buildMinimalPSPISO(paramSFO: Data, eboot: Data) -> Data {
        let sector = 2048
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

        let pvd = 16 * sector
        iso[pvd] = 1
        let cd001 = Array("CD001".utf8)
        for (i, b) in cd001.enumerated() { iso[pvd + 1 + i] = b }
        putLE32(17, at: pvd + 156 + 2)
        putLE32(UInt32(sector), at: pvd + 156 + 10)

        let pspGameRec = makeDirRecord(name: "PSP_GAME", lba: 18, size: UInt32(sector), isDir: true)
        iso.replaceSubrange((17 * sector)..<(17 * sector + pspGameRec.count), with: pspGameRec)

        let sfoRec = makeDirRecord(name: "PARAM.SFO;1", lba: 20, size: UInt32(paramSFO.count), isDir: false)
        let sysRec = makeDirRecord(name: "SYSDIR", lba: 19, size: UInt32(sector), isDir: true)
        let sec18 = 18 * sector
        iso.replaceSubrange(sec18..<(sec18 + sfoRec.count), with: sfoRec)
        iso.replaceSubrange((sec18 + sfoRec.count)..<(sec18 + sfoRec.count + sysRec.count), with: sysRec)

        let ebootRec = makeDirRecord(name: "EBOOT.BIN;1", lba: 21, size: UInt32(eboot.count), isDir: false)
        iso.replaceSubrange((19 * sector)..<(19 * sector + ebootRec.count), with: ebootRec)

        iso.replaceSubrange((20 * sector)..<(20 * sector + paramSFO.count), with: paramSFO)
        iso.replaceSubrange((21 * sector)..<(21 * sector + eboot.count), with: eboot)

        return iso
    }

    // MARK: 1. RetroAchievements Hasher (Upstream rcheevos Rules + PSP DISC_ID + Zip Rejection)

    @Test("RetroAchievementsHasher matches rcheevos rules (iNES keeps trainer, SNES 8KiB SMC, SMS whole-file, N64 swap, PSP ISO + DISC_ID) and rejects .zip")
    func testRetroAchievementsHashers() throws {
        let root = try makeTempDir("ra-hasher")
        defer { try? FileManager.default.removeItem(at: root) }

        // NES (`rcheevos` v12.3.0 `rc_hash_nes`): skips ONLY 16-byte iNES header; 512-byte trainer IS hashed!
        let nesTrainer = Data(repeating: 0x99, count: 512)
        let nesBody = Data(repeating: 0xAB, count: 4096)
        var nesROM = Data([0x4E, 0x45, 0x53, 0x1A, 0x01, 0x01, 0x04]) + Data(repeating: 0x00, count: 9)
        nesROM.append(nesTrainer)
        nesROM.append(nesBody)
        let nesURL = root.appendingPathComponent("mario.nes")
        try nesROM.write(to: nesURL)
        let nesHash = try RetroAchievementsHasher.hashROM(at: nesURL, system: .nes)
        #expect(nesHash.raMD5 == md5Hex(nesTrainer + nesBody))
        #expect(nesHash.canonicalKey == "rom:nes:\(md5Hex(nesTrainer + nesBody))")

        // SNES with 512-byte SMC header on exact 8 KiB boundary (`size % 8192 == 512`)
        let snesBody = Data((0..<8192).map { UInt8($0 % 251) })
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

        // Master System hashes WHOLE file (even when `size % 1024 == 512`, matching upstream `rcheevos`!)
        let smsAll = Data(repeating: 0xCC, count: 2048 + 512)
        let smsURL = root.appendingPathComponent("sonic.sms")
        try smsAll.write(to: smsURL)
        let smsHash = try RetroAchievementsHasher.hashROM(at: smsURL, system: .masterSystem)
        #expect(smsHash.raMD5 == md5Hex(smsAll))

        // Compressed `.zip` archive MUST be rejected instead of mis-hashing zip bytes!
        let zipURL = root.appendingPathComponent("chrono.zip")
        try Data("PK\u{03}\u{04}fakezip".utf8).write(to: zipURL)
        #expect(throws: ROMHashError.self) {
            _ = try RetroAchievementsHasher.hashROM(at: zipURL, system: .snes)
        }

        // N64 `.z64`, `.v64`, `.n64` normalize identically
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

        // PSP ISO (`PARAM.SFO || EBOOT.BIN`) + `DISC_ID` extraction for PPSSPP save scoping!
        let sfoBytes = buildParamSFO(discID: "ULUS10336")
        let ebootBytes = Data("ELF_PSP_EBOOT_BINARY_PAYLOAD".utf8)
        let isoBytes = buildMinimalPSPISO(paramSFO: sfoBytes, eboot: ebootBytes)
        let isoURL = root.appendingPathComponent("crisis.iso")
        try isoBytes.write(to: isoURL)
        let pspHash = try RetroAchievementsHasher.hashROM(at: isoURL, system: .psp)
        #expect(pspHash.raMD5 == md5Hex(sfoBytes + ebootBytes))
        #expect(RetroAchievementsHasher.readPSPDiscID(fromISOAt: isoURL) == "ULUS10336")
    }

    // MARK: 2. RA Login, Dual Timestamps, Account Scoping, Error Redaction & Conflicting RetroArch Config Zero-Leak Gate

    @Test("RA login discards password, syncs separate softcore/hardcore timestamps, scopes accounts, redacts errors, and RetroArch leaks zero tokens under real config/ path")
    func testAchievementsAndRetroArchZeroLeakGate() async throws {
        let root = try makeTempDir("ach-ra-gate")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let secrets = InMemorySecretStore()

        let romDir = root.appendingPathComponent("ROMs/SNES", isDirectory: true)
        try FileManager.default.createDirectory(at: romDir, withIntermediateDirectories: true)
        let romURL = romDir.appendingPathComponent("Super Metroid.sfc")
        let romBytes = Data(repeating: 0x42, count: 8192)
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

        try secrets.setSecret("STEAM_SECRET_999", forAccount: KeychainAccount.steamWebAPIKey)

        let mockHTTP = MockAchievementsHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("dorequest.php") && req.httpMethod == "POST" {
                let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
                #expect(body.contains("r=login2"))
                #expect(body.contains("p=MySuperSecretPass%21"))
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

        // 1. Email address rejected with actionable guidance before hitting RetroAchievements
        do {
            _ = try await service.loginRetroAchievements(username: "player@example.com", password: "MySuperSecretPass!")
            Issue.record("Expected email login to fail with username guidance")
        } catch let AchievementsError.authenticationFailed(msg) {
            #expect(msg.lowercased().contains("username"))
        }

        // 2. One-time password-to-token exchange
        let sessionInfo = try await service.loginRetroAchievements(
            username: "RetroHero",
            password: "MySuperSecretPass!",
            webAPIKey: "RA_WEB_KEY_777"
        )
        #expect(sessionInfo.username == "RetroHero")
        #expect(try secrets.secret(forAccount: KeychainAccount.retroAchievementsToken) == "RA_TOKEN_999")

        // 2. Sync all achievements & verify account scoping prevents cross-account leakage!
        let initialGames = try await repo.fetchLibraryGames()
        let summary = await service.syncAll(games: initialGames, steamID64: "76561198000000001")
        #expect(summary.steamGamesSynced == 1)
        #expect(summary.raGamesSynced == 1)
        #expect(summary.promotedROMsCount == 1)
        #expect(summary.totalAchievementsUpserted == 3)

        // Insert a second Steam account's unlock for the same game and verify account-scoped KPIs & feed!
        let hadesID = try #require(initialGames.first { $0.game.title == "Hades" }?.id)
        try await repo.upsertAchievements([
            AchievementRecord(
                gameID: hadesID,
                provider: .steam,
                accountID: "76561198999999999",
                externalID: "ACH_OTHER_ACCOUNT",
                title: "Other Account Unlock",
                unlockedAt: Date()
            ),
        ])
        let kpisA = try await repo.fetchAchievementKPIs(steamAccountID: "76561198000000001", raAccountID: "RetroHero")
        #expect(kpisA.totalTracked == 3)
        #expect(kpisA.unlockedCount == 3)
        #expect(kpisA.hardcoreCount == 1)
        let feedA = try await repo.fetchUnifiedAchievementFeed(steamAccountID: "76561198000000001", raAccountID: "RetroHero")
        #expect(!feedA.contains { $0.achievement.externalID == "ACH_OTHER_ACCOUNT" })

        // Disconnected accounts (`nil`, `nil`) MUST fail closed (0 feed items, 0 KPIs, 0 summaries)!
        let kpisNone = try await repo.fetchAchievementKPIs(steamAccountID: nil, raAccountID: nil)
        #expect(kpisNone.totalTracked == 0)
        #expect(kpisNone.unlockedCount == 0)
        let feedNone = try await repo.fetchUnifiedAchievementFeed(steamAccountID: nil, raAccountID: nil)
        #expect(feedNone.isEmpty)
        let summariesNone = try await repo.fetchAchievementSummariesByGameID(steamAccountID: nil, raAccountID: nil)
        #expect(summariesNone.isEmpty)

        // Verify token-only RetroAchievements sync (NO Web API key required — uses r=patch + r=unlocks)!
        let tokenOnlySecrets = InMemorySecretStore(initial: [
            KeychainAccount.retroAchievementsUsername: "TokenPlayer",
            KeychainAccount.retroAchievementsToken: "TOKEN_ONLY_123",
        ])
        let tokenOnlyHTTP = MockAchievementsHTTPClient { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("r=gameid") {
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"Success\":true,\"GameID\":555}".utf8))
            } else if urlStr.contains("r=patch") {
                let json = """
                {"Success":true,"PatchData":{"Achievements":[
                  {"ID":101000001,"Title":"Warning: Unknown Emulator","Description":"Synthetic RA warning","Points":0,"BadgeName":"00000","Flags":3},
                  {"ID":10,"Title":"Token First","Description":"Beat stage 1","Points":10,"BadgeName":"100","Flags":3},
                  {"ID":11,"Title":"Token Hardcore","Description":"No damage","Points":25,"BadgeName":"101","Flags":3},
                  {"ID":12,"Title":"Token Locked","Description":"Final boss","Points":50,"BadgeName":"102","Flags":3}
                ]}}
                """
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data(json.utf8))
            } else if urlStr.contains("r=unlocks") && urlStr.contains("h=1") {
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"Success\":true,\"UserUnlocks\":[11]}".utf8))
            } else if urlStr.contains("r=unlocks") && urlStr.contains("h=0") {
                return ArtworkHTTPResponse(statusCode: 200, headers: [:], data: Data("{\"Success\":true,\"UserUnlocks\":[101000001,10,11]}".utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404, headers: [:], data: Data())
        }
        let tokenOnlySvc = AchievementsService(httpClient: tokenOnlyHTTP, secretStore: tokenOnlySecrets, repository: repo)
        let refreshedGames = try await repo.fetchLibraryGames()
        let snesGameID = try #require(refreshedGames.first { $0.game.source == .rom }?.id)

        // Pre-seed a real earn timestamp (> 1000) for TokenPlayer ach 10 and verify token-only sync preserves it
        // instead of overwriting it with the 1970-01-01 sentinel!
        let realEarnDate = Date(timeIntervalSince1970: 1_710_000_000)
        try await repo.upsertAchievements([
            AchievementRecord(
                gameID: snesGameID,
                provider: .retroAchievements,
                accountID: "TokenPlayer",
                externalID: "555:10",
                title: "Token First",
                points: 10,
                unlockedAt: realEarnDate
            ),
        ])

        let tokenSummary = await tokenOnlySvc.syncAll(games: refreshedGames, steamID64: "")
        #expect(tokenSummary.raGamesSynced == 1)
        #expect(tokenSummary.totalAchievementsUpserted == 3)
        let perGameAchs = try await repo.fetchAchievements(forGameID: snesGameID, steamAccountID: nil, raAccountID: "TokenPlayer")
        #expect(perGameAchs.count == 3)
        #expect(!perGameAchs.contains { $0.externalID.hasSuffix(":101000001") })
        #expect(perGameAchs.filter(\.isUnlocked).count == 2)
        #expect(perGameAchs.filter(\.isHardcoreUnlocked).count == 1)
        let ach10 = try #require(perGameAchs.first { $0.externalID == "555:10" })
        #expect(ach10.unlockedAt == realEarnDate)

        // Verify Steam owned games persist lastPlayedAt, isolate accounts on switch/sign-out,
        // protect custom artwork & Save Vault snapshots on sign-out, and never double-count OR drop
        // local sessions recorded after Steam playtime sync!
        let syncTime = Date(timeIntervalSince1970: 1_720_000_000)
        let steamPlayedAt = Date(timeIntervalSince1970: 1_719_500_000)
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999111, title: "Account A Exclusive", playtimeSeconds: 36_000, lastPlayedAt: steamPlayedAt),
            SteamOwnedGame(appID: 999112, title: "Account A With Snapshot", playtimeSeconds: 7200, lastPlayedAt: steamPlayedAt),
        ], accountID: "76561198000000001", now: syncTime)
        let afterAccountA = try await repo.fetchLibraryGames()
        let acctAGame = try #require(afterAccountA.first { $0.game.steamAppID == 999111 })
        let snapGame = try #require(afterAccountA.first { $0.game.steamAppID == 999112 })
        #expect(acctAGame.lastPlayedAt == steamPlayedAt)
        #expect(acctAGame.combinedPlaytimeSeconds == 36_000)

        // Attach a local 30-minute play session AFTER syncTime -> combined playtime MUST be 10h30m (37_800s).
        let localSessionStart = syncTime.addingTimeInterval(300)
        let localSessionEnd = localSessionStart.addingTimeInterval(1800)
        let localSession = PlaySessionRecord(
            gameID: acctAGame.id,
            runnerID: .windowsProton,
            deviceID: "test-dev",
            startedAt: localSessionStart,
            endedAt: localSessionEnd,
            durationSeconds: 1800,
            status: .completed,
            launchStrategy: .winePrefix
        )
        try await repo.insertPlaySession(localSession)
        let afterLocalSession = try await repo.fetchLibraryGames()
        let gameAfterLocal = try #require(afterLocalSession.first { $0.id == acctAGame.id })
        #expect(gameAfterLocal.combinedPlaytimeSeconds == 37_800)

        // Re-sync Steam returning UNCHANGED 10h (36_000s) -> playtime MUST STAY 10h30m (37_800s), NEVER drop back to 10h!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999111, title: "Account A Exclusive", playtimeSeconds: 36_000, lastPlayedAt: steamPlayedAt),
            SteamOwnedGame(appID: 999112, title: "Account A With Snapshot", playtimeSeconds: 7200, lastPlayedAt: steamPlayedAt),
        ], accountID: "76561198000000001", now: localSessionEnd.addingTimeInterval(600))
        let afterUnchangedSync = try await repo.fetchLibraryGames()
        let gameAfterUnchanged = try #require(afterUnchangedSync.first { $0.id == acctAGame.id })
        #expect(gameAfterUnchanged.combinedPlaytimeSeconds == 37_800)

        // Partial Steam catch-up (10h05m = 36_300s) -> MUST STAY 10h30m (37_800s), NEVER regress to 10h05m or double-count to 10h35m!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999111, title: "Account A Exclusive", playtimeSeconds: 36_300, lastPlayedAt: localSessionEnd),
            SteamOwnedGame(appID: 999112, title: "Account A With Snapshot", playtimeSeconds: 7200, lastPlayedAt: steamPlayedAt),
        ], accountID: "76561198000000001", now: localSessionEnd.addingTimeInterval(900))
        let afterPartialCatchUp = try await repo.fetchLibraryGames()
        let gameAfterPartial = try #require(afterPartialCatchUp.first { $0.id == acctAGame.id })
        #expect(gameAfterPartial.combinedPlaytimeSeconds == 37_800)

        // When Steam later fully catches up to 10h30m (37_800s) -> playtime MUST NOT double-count to 11h!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999111, title: "Account A Exclusive", playtimeSeconds: 37_800, lastPlayedAt: localSessionEnd),
            SteamOwnedGame(appID: 999112, title: "Account A With Snapshot", playtimeSeconds: 7200, lastPlayedAt: steamPlayedAt),
        ], accountID: "76561198000000001", now: localSessionEnd.addingTimeInterval(1200))
        let afterCaughtUpSync = try await repo.fetchLibraryGames()
        let gameAfterCaughtUp = try #require(afterCaughtUpSync.first { $0.id == acctAGame.id })
        #expect(gameAfterCaughtUp.combinedPlaytimeSeconds == 37_800)

        // Subsequent playtime recorded on another device (10h50m = 39_000s) -> cleanly advances to 39_000s!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999111, title: "Account A Exclusive", playtimeSeconds: 39_000, lastPlayedAt: localSessionEnd.addingTimeInterval(1500)),
            SteamOwnedGame(appID: 999112, title: "Account A With Snapshot", playtimeSeconds: 7200, lastPlayedAt: steamPlayedAt),
        ], accountID: "76561198000000001", now: localSessionEnd.addingTimeInterval(1600))
        let afterRemoteAdvance = try await repo.fetchLibraryGames()
        let gameAfterRemoteAdvance = try #require(afterRemoteAdvance.first { $0.id == acctAGame.id })
        #expect(gameAfterRemoteAdvance.combinedPlaytimeSeconds == 39_000)

        // Protect custom user artwork AND Save Vault snapshots on uninstalled Steam titles during sign-out/switch!
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: snapGame.id,
            slot: .cover,
            providerID: ArtworkProviderID.userCustom.rawValue,
            sourceURL: "/tmp/custom.png",
            localCachePath: "custom/cover.png",
            isUserOverride: true
        ))
        try await repo.insertSaveSnapshot(SaveSnapshotRecord(
            gameID: snapGame.id,
            deviceID: "test-dev",
            createdAt: syncTime,
            trigger: .manual,
            contentHash: "abc123",
            fileCount: 1,
            totalBytes: 42,
            manifestJSON: "{}"
        ))

        // Switching to Account B prunes clean Account A titles (add an extra clean title to confirm pruning),
        // while preserving `snapGame` (custom art + snapshot) and wiping its old Steam account metadata!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999113, title: "Account A Ephemeral", playtimeSeconds: 300, lastPlayedAt: steamPlayedAt),
        ], accountID: "76561198000000001", now: syncTime.addingTimeInterval(1300))
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999222, title: "Account B Exclusive", playtimeSeconds: 600, lastPlayedAt: nil),
        ], accountID: "76561198000000002", now: syncTime.addingTimeInterval(1400))
        let afterAccountB = try await repo.fetchLibraryGames()
        #expect(!afterAccountB.contains { $0.game.steamAppID == 999113 })
        #expect(afterAccountB.contains { $0.game.steamAppID == 999222 })
        let preservedSnapGame = try #require(afterAccountB.first { $0.id == snapGame.id })
        #expect(preservedSnapGame.artwork[.cover]?.isUserOverride == true)
        #expect(preservedSnapGame.game.steamPlaytimeSeconds == nil)
        #expect(preservedSnapGame.game.steamOwnerAccountID == nil)
        let preservedSnaps = try await repo.fetchSaveSnapshots(gameID: snapGame.id)
        #expect(preservedSnaps.count == 1)

        // Signing out prunes ephemeral Account B catalog titles while keeping durable records & hidden tombstones intact!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999222, title: "Account B Exclusive", playtimeSeconds: 600, lastPlayedAt: nil),
            SteamOwnedGame(appID: 999223, title: "Account B Hidden", playtimeSeconds: 0, lastPlayedAt: nil),
        ], accountID: "76561198000000002", now: syncTime.addingTimeInterval(1450))
        let hiddenTarget = try #require((try await repo.fetchLibraryGames()).first { $0.game.steamAppID == 999223 })
        try await repo.hideGame(gameID: hiddenTarget.id)
        try await repo.clearUninstalledOwnedSteamGames(forAccountID: "76561198000000002")
        let afterSignOut = try await repo.fetchLibraryGames()
        #expect(!afterSignOut.contains { $0.game.steamAppID == 999222 })
        #expect(afterSignOut.contains { $0.id == snapGame.id })
        // Re-signing in with Account B MUST keep the hidden game hidden (tombstone was not deleted on sign-out)!
        try await repo.upsertOwnedSteamGames([
            SteamOwnedGame(appID: 999223, title: "Account B Hidden", playtimeSeconds: 0, lastPlayedAt: nil),
        ], accountID: "76561198000000002", now: syncTime.addingTimeInterval(1500))
        let afterReSignIn = try await repo.fetchLibraryGames()
        #expect(!afterReSignIn.contains { $0.game.steamAppID == 999223 })
        try await repo.clearUninstalledOwnedSteamGames(forAccountID: "76561198000000002")

        // Verify transport error NEVER leaks Steam API key (`?key=STEAM_SECRET_999`)!
        let failingHTTP = MockAchievementsHTTPClient { req in
            throw URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLStringErrorKey: req.url?.absoluteString ?? ""])
        }
        let failingSvc = AchievementsService(httpClient: failingHTTP, secretStore: secrets, repository: repo)
        let hadesRec = try #require(initialGames.first { $0.game.title == "Hades" }?.game)
        do {
            _ = try await failingSvc.syncSteamAchievements(for: hadesRec, steamID64: "76561198000000001")
            Issue.record("Expected sanitized network error")
        } catch {
            #expect(!error.localizedDescription.contains("STEAM_SECRET_999"))
        }

        // 3. Populated Conflicting-Config RetroArch RA Gate AT THE REAL `UserRA/config/retroarch.cfg` PATH!
        //    Also pass `--appendconfig /tmp/evil.cfg` in user override to verify RetroArchRunner strips it!
        let userRARoot = root.appendingPathComponent("UserRA", isDirectory: true)
        let userRAConfigDir = userRARoot.appendingPathComponent("config", isDirectory: true)
        let userRguiDir = root.appendingPathComponent("UserRGUI", isDirectory: true)
        let raCoresDir = userRARoot.appendingPathComponent("cores", isDirectory: true)
        try FileManager.default.createDirectory(at: userRAConfigDir, withIntermediateDirectories: true)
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

        let fakeApps = root.appendingPathComponent("Apps", isDirectory: true)
        let fakeRABin = fakeApps.appendingPathComponent("RetroArch.app/Contents/MacOS/RetroArch")
        let markerFile = root.appendingPathComponent("ra-ok.marker")
        try FileManager.default.createDirectory(at: fakeRABin.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        CFG=""
        while [ "$#" -gt 0 ]; do
          case "$1" in
            --config) CFG="$2"; shift 2 ;;
            -c*|-*c*|--conf*|--ap*) echo "FAIL:arg=$1" > "\(markerFile.path)"; exit 99 ;;
            *) shift ;;
          esac
        done
        RGUI=$(/usr/bin/awk -F'"' '/^rgui_config_directory = / {print $2; exit}' "$CFG")
        TOK=$(/usr/bin/awk -F'"' '/^cheevos_token = / {print $2; exit}' "$CFG")
        SAVE_EXIT=$(/usr/bin/awk -F'"' '/^config_save_on_exit = / {print $2; exit}' "$CFG")
        AUDIO=$(/usr/bin/awk -F'"' '/^audio_driver = / {print $2; exit}' "$CFG")
        [ "$TOK" = "RA_TOKEN_999" ] || { echo "FAIL:tok=$TOK:cfg=$CFG" > "\(markerFile.path)"; exit 11; }
        [ "$SAVE_EXIT" = "false" ] || { echo "FAIL:save=$SAVE_EXIT" > "\(markerFile.path)"; exit 12; }
        [ "$AUDIO" = "coreaudio" ] || { echo "FAIL:audio=$AUDIO" > "\(markerFile.path)"; exit 13; }
        echo 'cheevos_token = "RA_TOKEN_999"' >> "$CFG"
        echo 'cheevos_token = "RA_TOKEN_999"' > "$RGUI/new-saved-config.cfg"
        echo 'cheevos_token = "RA_TOKEN_999"' > "$(dirname "$CFG")/retroarch-keychain.cfg"
        echo "OK" > "\(markerFile.path)"
        exit 0
        """
        try Data(script.utf8).write(to: fakeRABin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeRABin.path)

        let promotedGames = try await repo.fetchLibraryGames()
        let snesGame = try #require(promotedGames.first { $0.game.title == "Super Metroid" })
        let rtManager = RuntimeManager(paths: paths, applicationsDirectory: fakeApps)
        let raRunner = RetroArchRunner(runtimeManager: rtManager, paths: paths, userConfigDirectory: userRARoot)
        let handoff = await service.buildRetroArchCredentialHandoff(hardcoreEnabled: true)
        let hostileOverride = GameOverride(
            gameID: snesGame.id,
            launchArgs: [
                "-c/tmp/evil1.cfg",
                "-c\u{0301}combining.cfg",
                "--save", "-s", "-c", "/tmp/evil-long-short-smuggle.cfg",
                "-vc/tmp/evil-grouped.cfg",
                "-vc", "/tmp/evil-grouped-next.cfg",
                "-Hc/tmp/evil-host-grouped.cfg",
                "-vHc", "/tmp/evil-host-next.cfg",
                "-s", "--", "-c", "/tmp/evil-after-s-dashdash.cfg",
                "-M", "--", "-c", "/tmp/evil-after-M-dashdash.cfg",
                "--save", "--", "-c", "/tmp/evil-after-long-dashdash.cfg",
                "--conf=/tmp/evil2.cfg",
                "--ap=/tmp/evil-abbrev.cfg",
                "--app", "/tmp/evil-abbrev-next.cfg",
                "--appendconfig", "/tmp/evil3.cfg",
                "--verbose",
            ]
        )

        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await monitor.startupReconcile()

        let plan = try await raRunner.prepareLaunch(
            game: snesGame.game,
            installation: try #require(snesGame.primaryInstallation),
            displayPolicy: .desktopWindow,
            profile: nil,
            override: hostileOverride,
            credentialHandoff: handoff
        )
        let ephemDir = try #require(plan.ephemeralSessionDirectory)
        let cfgText = try String(contentsOf: ephemDir.appendingPathComponent("retroarch.cfg"), encoding: .utf8)
        #expect(!cfgText.contains("#include"))
        #expect(!cfgText.contains("OLD_LEAKED_TOKEN"))
        #expect(cfgText.contains("audio_driver = \"coreaudio\"")) // Confirms real user config/retroarch.cfg was read!
        #expect(cfgText.contains("cheevos_token = \"RA_TOKEN_999\""))

        _ = try await monitor.launch(plan: plan)
        for _ in 0..<80 {
            if !(await monitor.isGameLocked(snesGame.id)) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!(await monitor.isGameLocked(snesGame.id)))
        let markerText = (try? String(contentsOf: markerFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? "<missing>"
        #expect(markerText == "OK") // Proves script passed all assertions & exited 0!

        let baseHashAfter = try DurableFileIO.sha256File(at: baseConfigURL)
        #expect(baseHashAfter == baseHashBefore)
        #expect((try FileManager.default.contentsOfDirectory(atPath: userRguiDir.path)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: ephemDir.path))
    }

    // MARK: 3. Ludusavi Windows `<home>` + Non-Overlapping Roots, Unmounted Volume, Deduplication & Live Locks

    @Test("Ludusavi expands Windows <home> inside prefix without overlapping roots, unmounted volumes record unavailable, unchanged post-exit deduplicates, and live sessions block vault ops")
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

        // 1. Cyberpunk 2077 Windows `<home>` MUST resolve inside Wine prefix (NOT macOS Home!),
        //    and SavePathResolver MUST NOT overlap `wine-prefix-users` with specific Ludusavi subdir!
        let cpGame = GameRecord(canonicalKey: "steam:1091500", title: "Cyberpunk 2077", source: .steam, platformSystem: .windows, steamAppID: 1091500)
        let cpInst = GameInstallation(gameID: cpGame.id, buildVariant: .windows, installOwner: .lar, installPath: root.path)
        let resolver = SavePathResolver(
            runnerRegistry: RunnerRegistry(runtimeManager: rtManager, paths: paths, hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true)),
            manifestStore: .bundled(),
            paths: paths
        )
        let cpPlan = await resolver.resolve(for: cpGame, installation: cpInst, override: nil)
        #expect(cpPlan.specs.count == 1)
        #expect(cpPlan.specs[0].path.contains("/Prefixes/\(cpGame.id)/drive_c/users/"))
        #expect(cpPlan.specs[0].path.hasSuffix("/Saved Games/CD Projekt Red/Cyberpunk 2077"))

        // Hollow Knight Windows surfaces unsupported registry key + Steam Cloud
        let hkGame = GameRecord(canonicalKey: "steam:367520", title: "Hollow Knight", source: .steam, platformSystem: .windows, steamAppID: 367520)
        let hkInst = GameInstallation(gameID: hkGame.id, buildVariant: .windows, installOwner: .lar, installPath: root.path)
        let hkPlan = await resolver.resolve(for: hkGame, installation: hkInst, override: nil)
        #expect(hkPlan.unsupportedRegistryPaths == ["HKEY_CURRENT_USER/Software/Team Cherry/Hollow Knight"])
        #expect(hkPlan.usesSteamCloud == true)

        // 2. Unmounted volume + symlinked dangling root -> `.unavailable`, and unchanged post-exit deduplicates!
        let liveDir = root.appendingPathComponent("LiveSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try Data("save-v1".utf8).write(to: liveDir.appendingPathComponent("slot1.sav"))

        let danglingLink = root.appendingPathComponent("SymlinkedOfflineSaves")
        try FileManager.default.createSymbolicLink(
            atPath: danglingLink.path,
            withDestinationPath: "/Volumes/LAR_UNMOUNTED_TEST_DRIVE_999/Saves"
        )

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
            gameID: gameID,
            specs: [
                SavePathSpec(rootID: "local", path: liveDir.path, isolation: .gameScoped),
                SavePathSpec(rootID: "external", path: "/Volumes/LAR_UNMOUNTED_TEST_DRIVE_999/Saves", isolation: .gameScoped),
                SavePathSpec(rootID: "symlink-offline", path: danglingLink.path, isolation: .gameScoped),
            ],
            unsupportedRegistryPaths: hkPlan.unsupportedRegistryPaths,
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
        #expect(manifest1.roots.first { $0.rootID == "symlink-offline" }?.status == .unavailable)

        let snap2Outcome = try await vault.createSnapshot(gameID: gameID, savePlan: planWithOffline, trigger: .postExit, settleMilliseconds: 0)
        guard case let .unchanged(snap2) = snap2Outcome else {
            Issue.record("Expected unchanged post-exit snapshot to deduplicate")
            return
        }
        #expect(snap2.id == snap1.id)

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
            _ = try await vault.restoreSnapshot(snap1, approvedSavePlan: planWithOffline)
        }
        await monitor.stopSession(gameID: gameID)
        for _ in 0..<50 {
            if !(await monitor.isGameLocked(gameID)) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: 4. Multi-Root Mid-Apply Rollback, Rollback Failure Preservation, Evicted iCloud, Path & Root Tampering

    @Test("Multi-root restore rejects unapproved roots, evicted iCloud stubs & path escapes pre-flight; mid-apply rollback restores cleanly; failed rollback preserves recovery & lock")
    func testMultiRootRollbackAndFailurePreservation() async throws {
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
        let gameID = try #require((try await repo.fetchLibraryGames()).first?.game.id)

        let rootA = root.appendingPathComponent("RootA", isDirectory: true)
        let rootB = root.appendingPathComponent("RootB", isDirectory: true)
        try FileManager.default.createDirectory(at: rootA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rootB, withIntermediateDirectories: true)

        try Data("A-v1".utf8).write(to: rootA.appendingPathComponent("a.sav"))
        try Data("ONLY-v1".utf8).write(to: rootA.appendingPathComponent("only_v1.sav"))
        try Data("B-v1".utf8).write(to: rootB.appendingPathComponent("b.sav"))

        let plan = ResolvedSavePlan(gameID: gameID, specs: [
            SavePathSpec(rootID: "rootA", path: rootA.path, isolation: .gameScoped),
            SavePathSpec(rootID: "rootB", path: rootB.path, isolation: .gameScoped),
        ])
        guard case let .created(snapV1) = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot v1 failed")
            return
        }

        try Data("A-v2".utf8).write(to: rootA.appendingPathComponent("a.sav"))
        try FileManager.default.removeItem(at: rootA.appendingPathComponent("only_v1.sav"))
        try Data("EXTRA-v2".utf8).write(to: rootA.appendingPathComponent("extra_v2.sav"))
        try Data("B-v2".utf8).write(to: rootB.appendingPathComponent("b.sav"))

        // 1. Mid-apply fault rolls back cleanly!
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan, faultInjection: .failDuringApplyAfterFirstWrite)
        }
        #expect(try String(contentsOf: rootA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")
        #expect(try String(contentsOf: rootA.appendingPathComponent("extra_v2.sav"), encoding: .utf8) == "EXTRA-v2")
        #expect(!FileManager.default.fileExists(atPath: rootA.appendingPathComponent("only_v1.sav").path))
        #expect(!(await monitor.isGameLocked(gameID)))

        // 2. Unapproved `rootID` in a tampered manifest is rejected BEFORE touching anything!
        let tamperedManifest = SaveSnapshotManifest(
            gameID: gameID,
            trigger: .manual,
            roots: [SaveManifestRootEntry(rootID: "evil-ssh", canonicalPath: "/tmp/should-never-touch", isolation: .gameScoped, status: .captured, fileCount: 1, totalBytes: 1)],
            files: [SaveManifestFileEntry(rootID: "evil-ssh", relativePath: "authorized_keys", blobSHA256: DurableFileIO.sha256Data(Data("x".utf8)), byteSize: 1, modifiedAt: 0)]
        )
        let tamperedSnap = SaveSnapshotRecord(
            gameID: gameID,
            trigger: .manual,
            contentHash: "evil",
            fileCount: 1,
            totalBytes: 1,
            manifestJSON: String(decoding: try JSONEncoder().encode(tamperedManifest), as: UTF8.self)
        )
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(tamperedSnap, approvedSavePlan: plan)
        }

        // 3. Evicted `.icloud` blob placeholder fails BEFORE modifying any live file!
        let evictedSHA = try #require(snapV1.decodedManifest?.files.first { $0.relativePath == "a.sav" }?.blobSHA256)
        let blobDir = paths.defaultSaveVaultDirectory.appendingPathComponent("blobs/\(evictedSHA.prefix(2))", isDirectory: true)
        let blobFile = blobDir.appendingPathComponent(evictedSHA)
        let savedBlobData = try Data(contentsOf: blobFile)
        try FileManager.default.removeItem(at: blobFile)
        try Data("stub".utf8).write(to: blobDir.appendingPathComponent(".\(evictedSHA).icloud"))
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan)
        }
        try FileManager.default.removeItem(at: blobDir.appendingPathComponent(".\(evictedSHA).icloud"))
        try savedBlobData.write(to: blobFile)

        // 4. Failed rollback MUST preserve `RestoreRecovery/<id>/`, keep journal in `.applying`, and hold recovery lock!
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan, faultInjection: .failDuringApplyAndRollback)
        }
        let recoveryDirs = try FileManager.default.contentsOfDirectory(atPath: paths.restoreRecoveryDirectory.path)
        #expect(recoveryDirs.count == 1)
        #expect(await monitor.isGameLocked(gameID))
        #expect((await monitor.pendingRecoveryLockedGameIDs()).contains(gameID))

        // On next startup recovery (when I/O recovers), the preserved backup rolls back cleanly and releases the lock!
        let recovered = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(recovered.rolledBackApplyingCount == 1)
        #expect(try String(contentsOf: rootA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")
        #expect(!(await monitor.isGameLocked(gameID)))

        // 5. Unreadable/corrupted `restore-journal.json` MUST NOT be deleted AND MUST engage global safety barrier!
        let corruptDir = paths.restoreRecoveryDirectory.appendingPathComponent("corrupt-test", isDirectory: true)
        try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
        try Data("{not-valid-json".utf8).write(to: corruptDir.appendingPathComponent("restore-journal.json"))
        let corruptReport = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(corruptReport.corruptedJournalCount == 1)
        #expect(FileManager.default.fileExists(atPath: corruptDir.path))
        #expect(await monitor.globalVaultRecoveryBarrier() != nil)
        await #expect(throws: RunnerError.self) {
            _ = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0)
        }
        try FileManager.default.removeItem(at: corruptDir)
        _ = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(await monitor.globalVaultRecoveryBarrier() == nil)
    }

    // MARK: 5. Inverse-Write-Set Undo, Consumed Repeat Guard, Out-of-Order Ordering, & Safety Entry Scope Protection

    @Test("Undo consumes restore durably, picks newest across local & vault, protects out-of-scope files on preRestore restore, and handles empty shared-root createdPaths")
    func testInverseWriteSetUndoConsumptionAndOrdering() async throws {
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
        let gameID = try #require((try await repo.fetchLibraryGames()).first?.game.id)

        let scopedDir = root.appendingPathComponent("GameScoped", isDirectory: true)
        let sharedDir = root.appendingPathComponent("SharedRetroArchSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: scopedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)

        try Data("scoped-v1".utf8).write(to: scopedDir.appendingPathComponent("slot1.sav"))
        try Data("user-settings".utf8).write(to: scopedDir.appendingPathComponent("settings.ini"))
        try Data("chrono-v1".utf8).write(to: sharedDir.appendingPathComponent("Chrono.srm"))
        try Data("mario-sibling".utf8).write(to: sharedDir.appendingPathComponent("Mario.srm"))

        let plan = ResolvedSavePlan(gameID: gameID, specs: [
            SavePathSpec(rootID: "scoped", path: scopedDir.path, isolation: .gameScoped, globPatterns: ["slot*.sav"]),
            SavePathSpec(rootID: "shared", path: sharedDir.path, isolation: .sharedDirectory, globPatterns: ["Chrono.*"]),
        ])
        guard case let .created(snapV1) = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot v1 failed")
            return
        }

        try Data("scoped-v2".utf8).write(to: scopedDir.appendingPathComponent("slot1.sav"))
        try FileManager.default.removeItem(at: sharedDir.appendingPathComponent("Chrono.srm"))

        // Restore #1: succeeds, promotes `.preRestore`!
        let r1 = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan)
        #expect(r1.promotedToVault == true)
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("settings.ini"), encoding: .utf8) == "user-settings")
        #expect(await vault.hasUnconsumedUndo(for: gameID) == true)

        // Clicking Restore on the `.preRestore` safety row MUST route through inverse write-set and NEVER delete `settings.ini`!
        let preRestoreRow = try #require((try await repo.fetchSaveSnapshots(gameID: gameID)).first { $0.trigger == .preRestore })
        _ = try await vault.restoreSnapshot(preRestoreRow, approvedSavePlan: plan)
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("slot1.sav"), encoding: .utf8) == "scoped-v2")
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("settings.ini"), encoding: .utf8) == "user-settings")
        #expect(!FileManager.default.fileExists(atPath: sharedDir.appendingPathComponent("Chrono.srm").path))
        #expect(try String(contentsOf: sharedDir.appendingPathComponent("Mario.srm"), encoding: .utf8) == "mario-sibling")

        // Repeat Undo MUST NOW BE CONSUMED (`hasUnconsumedUndo == false`), preventing destroying newer v3 progress!
        #expect(await vault.hasUnconsumedUndo(for: gameID) == false)
        try Data("scoped-v3-new-progress".utf8).write(to: scopedDir.appendingPathComponent("slot1.sav"))
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.undoLastRestore(for: gameID, gameTitle: "Chrono Trigger", approvedSavePlan: plan)
        }
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("slot1.sav"), encoding: .utf8) == "scoped-v3-new-progress")

        // Direct `restoreSnapshot` on the already-consumed `.preRestore` row MUST be rejected!
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(preRestoreRow, approvedSavePlan: plan)
        }

        // Direct `restoreSnapshot` on an `.undo` audit row MUST be rejected (never full-root prune `settings.ini`!)
        let undoRow = try #require((try await repo.fetchSaveSnapshots(gameID: gameID)).first { $0.trigger == .undo })
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(undoRow, approvedSavePlan: plan)
        }
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("settings.ini"), encoding: .utf8) == "user-settings")

        // Out-of-order Undo (both directions within the SAME second!):
        // Direction 1: Restore A (older, unpromoted offline) then Restore B (newer, promoted) -> Undo MUST pick B!
        _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan, faultInjection: .simulateVaultOfflineOnPromotion)
        try await Task.sleep(for: .milliseconds(25))
        try Data("scoped-before-B".utf8).write(to: scopedDir.appendingPathComponent("slot1.sav"))
        _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan) // Restore B (newer, promoted!)
        let undoNewest = try await vault.undoLastRestore(for: gameID, gameTitle: "Chrono Trigger", approvedSavePlan: plan)
        #expect(undoNewest.usedLocalRecoveryCopy == false) // Picked newer promoted B over older local A!
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("slot1.sav"), encoding: .utf8) == "scoped-before-B")

        // Direction 2 (sub-second precision!): Restore C (promoted) then Restore D (offline local 25ms later) -> Undo MUST pick D!
        try Data("scoped-before-C".utf8).write(to: scopedDir.appendingPathComponent("slot1.sav"))
        _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan)
        try await Task.sleep(for: .milliseconds(25))
        try Data("scoped-before-D".utf8).write(to: scopedDir.appendingPathComponent("slot1.sav"))
        _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan, faultInjection: .simulateVaultOfflineOnPromotion)
        let undoLocalNewest = try await vault.undoLastRestore(for: gameID, gameTitle: "Chrono Trigger", approvedSavePlan: plan)
        #expect(undoLocalNewest.usedLocalRecoveryCopy == true)
        #expect(try String(contentsOf: scopedDir.appendingPathComponent("slot1.sav"), encoding: .utf8) == "scoped-before-D")
    }

    // MARK: 6. GoodTools Bracketed ROMs, Case-Insensitive APFS, Vault Relocation & Offline Promotion Gates

    @Test("GoodTools bracketed ROM globs, case-insensitive APFS restore, vault migration, offline promotion + kill during promotingPreRestore all hold")
    func testBracketsCaseInsensitiveMigrationAndOfflineGates() async throws {
        let root = try makeTempDir("sv-gates")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let rtManager = RuntimeManager(paths: paths)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await monitor.startupReconcile()
        let vault = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(canonicalKey: "rom:snes:zelda-bracket", title: "Zelda (U) [!]", source: .rom, platformSystem: .snes, buildVariant: .rom, installOwner: .user, installPath: root.appendingPathComponent("Zelda (U) [!].sfc").path),
        ], scannedScopes: [])
        let game = try #require((try await repo.fetchLibraryGames()).first)
        let gameID = game.id

        // 1. GoodTools bracketed ROM stem (`Zelda (U) [!]`) MUST escape `[!]` and capture `Zelda (U) [!].srm`!
        let raRoot = root.appendingPathComponent("RA", isDirectory: true)
        let raSaves = raRoot.appendingPathComponent("saves", isDirectory: true)
        try FileManager.default.createDirectory(at: raSaves, withIntermediateDirectories: true)
        try Data("zelda-srm".utf8).write(to: raSaves.appendingPathComponent("Zelda (U) [!].srm"))
        let raRunner = RetroArchRunner(runtimeManager: rtManager, paths: paths, userConfigDirectory: raRoot)
        let raSpecs = try await raRunner.savePathSpecs(for: game.game, installation: try #require(game.primaryInstallation), override: nil)
        let bracketSnapOutcome = try await vault.createSnapshot(
            gameID: gameID,
            savePlan: ResolvedSavePlan(gameID: gameID, specs: raSpecs),
            trigger: .manual,
            settleMilliseconds: 0
        )
        guard case let .created(bracketSnap) = bracketSnapOutcome else {
            Issue.record("Expected bracketed ROM snapshot")
            return
        }
        #expect(bracketSnap.fileCount == 1)

        // 2. Case-insensitive APFS (`Slot.sav` vs `slot.sav`) + Vault Relocation (`migrateVaultRoot`)!
        let saveDir = root.appendingPathComponent("GateSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try Data("save-v1".utf8).write(to: saveDir.appendingPathComponent("slot.sav"))
        let plan = ResolvedSavePlan(gameID: gameID, specs: [SavePathSpec(rootID: "main", path: saveDir.path, isolation: .gameScoped)])
        guard case let .created(snapV1) = try await vault.createSnapshot(gameID: gameID, savePlan: plan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot v1 failed")
            return
        }

        // Rename `slot.sav` to `Slot.sav` with v2 content (same inode/case-insensitive match on APFS!)
        try FileManager.default.removeItem(at: saveDir.appendingPathComponent("slot.sav"))
        try Data("save-v2".utf8).write(to: saveDir.appendingPathComponent("Slot.sav"))

        // Migrate vault to brand-new folder and delete old vault folder -> restore MUST still succeed!
        let relocatedVault = root.appendingPathComponent("RelocatedVault", isDirectory: true)
        let migratedCount = try await vault.migrateVaultRoot(to: relocatedVault)
        #expect(migratedCount >= 2)
        try FileManager.default.removeItem(at: paths.defaultSaveVaultDirectory)

        // GATE A: Vault offline before promotion -> play & write v3 -> relaunch keeps v3 AND promotes preRestore!
        let offlineRestore = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan, faultInjection: .simulateVaultOfflineOnPromotion)
        #expect(offlineRestore.promotedToVault == false)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "save-v1")

        try Data("save-v3-after-playing".utf8).write(to: saveDir.appendingPathComponent("slot.sav"))
        let reportA = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(reportA.promotedPendingCount == 1)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "save-v3-after-playing")

        // GATE B: Kill during `promotingPreRestore` + offline vault -> keeps restore AND allows offline local Undo!
        _ = try await vault.restoreSnapshot(snapV1, approvedSavePlan: plan, faultInjection: .crashDuringPromotingPreRestore)
        await vault.setVaultRoot(URL(fileURLWithPath: "/Volumes/LAR_OFFLINE_VAULT_999/SaveVault"))
        let reportB = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(reportB.stillOfflinePromotionCount == 1)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "save-v1")
        let offlineUndo = try await vault.undoLastRestore(for: gameID, gameTitle: "GateGame", approvedSavePlan: plan)
        #expect(offlineUndo.usedLocalRecoveryCopy == true)
        #expect(try String(contentsOf: saveDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "save-v3-after-playing")
    }

    // MARK: 7. Round 2 Hardening Matrix (Cross-Game Binding, Stable RootIDs, Replacement Dir, Undo Commit Point, Offline Migration, Re-entrancy)

    @Test("Cross-game mismatch, stable rootIDs, narrowed globs, replacement directory identity, undo commit point, offline migration, and concurrent recovery hold")
    func testRound2HardeningMatrix() async throws {
        let root = try makeTempDir("sv-r2-matrix")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = LarGamesPaths(applicationSupportRoot: root)
        let db = try SQLiteDatabase(path: paths.databaseURL.path)
        let repo = LibraryRepository(database: db)
        let rtManager = RuntimeManager(paths: paths)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await monitor.startupReconcile()
        let vault = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(canonicalKey: "steam:413150", title: "Stardew Valley", source: .steam, platformSystem: .macOS, steamAppID: 413150, buildVariant: .macOS, installOwner: .steam, installPath: root.path),
            DiscoveredGameItem(canonicalKey: "standalone:other-game", title: "Other Game", source: .standalone, platformSystem: .macOS, buildVariant: .macOS, installOwner: .user, installPath: root.path),
        ], scannedScopes: [])
        let games = try await repo.fetchLibraryGames()
        let gameA = try #require(games.first { $0.game.title == "Stardew Valley" })
        let gameB = try #require(games.first { $0.game.title == "Other Game" })

        // 1. Stable `rootID`s: Windows vs macOS builds produce distinct IDs, and reordered custom paths keep exact bindings!
        let resolver = SavePathResolver(
            runnerRegistry: RunnerRegistry(runtimeManager: rtManager, paths: paths, hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true)),
            manifestStore: .bundled(),
            paths: paths
        )
        let winInst = GameInstallation(gameID: gameA.id, buildVariant: .windows, installOwner: .lar, installPath: root.path)
        let macInst = GameInstallation(gameID: gameA.id, buildVariant: .macOS, installOwner: .steam, installPath: root.path)
        let winPlan = await resolver.resolve(for: gameA.game, installation: winInst, override: nil)
        let macPlan = await resolver.resolve(for: gameA.game, installation: macInst, override: nil)
        #expect(winPlan.specs.first?.rootID != macPlan.specs.first?.rootID)

        let dirSlots = root.appendingPathComponent("Slots", isDirectory: true)
        let dirProfiles = root.appendingPathComponent("Profiles", isDirectory: true)
        try FileManager.default.createDirectory(at: dirSlots, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirProfiles, withIntermediateDirectories: true)
        let order1 = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [dirSlots.path, dirProfiles.path]))
        let order2 = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [dirProfiles.path, dirSlots.path]))
        #expect(order1.specs.first { $0.path == dirSlots.path }?.rootID == order2.specs.first { $0.path == dirSlots.path }?.rootID)
        #expect(order1.specs.first { $0.path == dirProfiles.path }?.rootID == order2.specs.first { $0.path == dirProfiles.path }?.rootID)

        // 2. Cross-game mismatch MUST be rejected even with identical `rootID`!
        let dirA = root.appendingPathComponent("GameASaves", isDirectory: true)
        let dirB = root.appendingPathComponent("GameBSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("A-data".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        try Data("B-100-hours".utf8).write(to: dirB.appendingPathComponent("b.sav"))
        let planA = ResolvedSavePlan(gameID: gameA.id, specs: [SavePathSpec(rootID: "shared-id", path: dirA.path, isolation: .gameScoped)])
        let planB = ResolvedSavePlan(gameID: gameB.id, specs: [SavePathSpec(rootID: "shared-id", path: dirB.path, isolation: .gameScoped)])
        guard case let .created(snapA) = try await vault.createSnapshot(gameID: gameA.id, savePlan: planA, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snapshot A failed")
            return
        }
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(snapA, approvedSavePlan: planB)
        }
        #expect(try String(contentsOf: dirB.appendingPathComponent("b.sav"), encoding: .utf8) == "B-100-hours")

        // 3. Narrowed glob rejects out-of-scope file `Other.srm`, AND case-insensitive glob `slot.*` backs up `Slot.sav`!
        let sharedGlobDir = root.appendingPathComponent("SharedGlob", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedGlobDir, withIntermediateDirectories: true)
        try Data("other-v1".utf8).write(to: sharedGlobDir.appendingPathComponent("Other.srm"))
        try Data("own-v1".utf8).write(to: sharedGlobDir.appendingPathComponent("Own.srm"))
        let broadShared = ResolvedSavePlan(gameID: gameA.id, specs: [SavePathSpec(rootID: "shared", path: sharedGlobDir.path, isolation: .sharedDirectory)])
        guard case let .created(broadSnap) = try await vault.createSnapshot(gameID: gameA.id, savePlan: broadShared, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Broad snap failed")
            return
        }
        try Data("other-v2-precious".utf8).write(to: sharedGlobDir.appendingPathComponent("Other.srm"))
        let narrowedShared = ResolvedSavePlan(gameID: gameA.id, specs: [SavePathSpec(rootID: "shared", path: sharedGlobDir.path, isolation: .sharedDirectory, globPatterns: ["Own.*"])])
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(broadSnap, approvedSavePlan: narrowedShared)
        }
        #expect(try String(contentsOf: sharedGlobDir.appendingPathComponent("Other.srm"), encoding: .utf8) == "other-v2-precious")

        // 4. Zero-change Undo (all files modified after restore) preserves edits AND does NOT consume Undo!
        try Data("A-v2".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        _ = try await vault.restoreSnapshot(snapA, approvedSavePlan: planA)
        try Data("A-v3-modified-after-restore".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        let zeroUndo = try await vault.undoLastRestore(for: gameA.id, gameTitle: "Stardew Valley", approvedSavePlan: planA)
        #expect(zeroUndo.restoredFileCount == 0)
        #expect(zeroUndo.undoSnapshotID == nil)
        #expect(await vault.hasUnconsumedUndo(for: gameA.id) == true)

        // 5. Undo failure BEFORE `.committingUndo` rolls back cleanly WITHOUT consuming Undo!
        try Data("A-data".utf8).write(to: dirA.appendingPathComponent("a.sav")) // restore original post-restore bytes
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.undoLastRestore(for: gameA.id, gameTitle: "Stardew Valley", approvedSavePlan: planA, faultInjection: .failBeforeUndoCommit)
        }
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-data")
        #expect(await vault.hasUnconsumedUndo(for: gameA.id) == true)

        // 6. Crash DURING `.committingUndo` (after live files flipped):
        //    - MUST ALREADY be recognized as consumed (preventing double-Undo before startup finishes!)
        //    - MUST finish forward on startup & NEVER roll back!
        _ = try await vault.undoLastRestore(for: gameA.id, gameTitle: "Stardew Valley", approvedSavePlan: planA, faultInjection: .crashDuringCommittingUndo)
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")
        #expect(await vault.hasUnconsumedUndo(for: gameA.id) == false) // Already consumed via `.committingUndo` journal!
        let undoCommitReport = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(undoCommitReport.promotedPendingCount == 1)
        #expect(undoCommitReport.rolledBackApplyingCount == 0)
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-v2")
        #expect(await vault.hasUnconsumedUndo(for: gameA.id) == false)

        // 7. Replacement directory at the same path on the SAME volume MUST NOT be overwritten during recovery,
        //    YET remounting the SAME volume under a different `st_dev` (same `volumeUUID` + `st_ino`) MUST roll back!
        try Data("A-before-replace".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(snapA, approvedSavePlan: planA, faultInjection: .failDuringApplyAndRollback)
        }
        let movedOrig = root.appendingPathComponent("GameASaves-Moved", isDirectory: true)
        try FileManager.default.moveItem(at: dirA, to: movedOrig)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try Data("REPLACEMENT-DIR-DATA".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        let replaceReport = await vault.reconcilePendingRecoveriesOnStartup()
        #expect(replaceReport.rolledBackApplyingCount == 0)
        #expect(replaceReport.deferredApplyingCount == 1)
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "REPLACEMENT-DIR-DATA")

        // Move original directory back AND rewrite `rootDeviceID` in the `.applying` journal to simulate macOS
        // reassigning `st_dev` on external volume remount -> concurrent overlapping recoveries MUST roll back cleanly!
        try FileManager.default.removeItem(at: dirA)
        try FileManager.default.moveItem(at: movedOrig, to: dirA)
        let recEntries = try FileManager.default.contentsOfDirectory(at: paths.restoreRecoveryDirectory, includingPropertiesForKeys: nil)
        for recDir in recEntries {
            let jURL = recDir.appendingPathComponent("restore-journal.json")
            if var raw = try? String(contentsOf: jURL, encoding: .utf8) {
                raw = raw.replacingOccurrences(of: #""rootDeviceID" : \d+"#, with: #""rootDeviceID" : 99999999"#, options: .regularExpression)
                try Data(raw.utf8).write(to: jURL, options: .atomic)
            }
        }
        async let rA = vault.reconcilePendingRecoveriesOnStartup()
        async let rB = vault.reconcilePendingRecoveriesOnStartup()
        _ = await (rA, rB)
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-before-replace")
        #expect(!(await monitor.isGameLocked(gameA.id)))

        // 8. Undo MUST enforce current approved `globPatterns` (cannot write outside narrowed glob)!
        let undoGlobDir = root.appendingPathComponent("UndoGlob", isDirectory: true)
        try FileManager.default.createDirectory(at: undoGlobDir, withIntermediateDirectories: true)
        try Data("old-v1".utf8).write(to: undoGlobDir.appendingPathComponent("OldName.srm"))
        let oldGlobPlan = ResolvedSavePlan(gameID: gameA.id, specs: [SavePathSpec(rootID: "ug", path: undoGlobDir.path, isolation: .sharedDirectory, globPatterns: ["OldName.*"])])
        guard case let .created(oldGlobSnap) = try await vault.createSnapshot(gameID: gameA.id, savePlan: oldGlobPlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Old glob snap failed")
            return
        }
        try Data("old-v2".utf8).write(to: undoGlobDir.appendingPathComponent("OldName.srm"))
        _ = try await vault.restoreSnapshot(oldGlobSnap, approvedSavePlan: oldGlobPlan)
        let newGlobPlan = ResolvedSavePlan(gameID: gameA.id, specs: [SavePathSpec(rootID: "ug", path: undoGlobDir.path, isolation: .sharedDirectory, globPatterns: ["NewName.*"])])
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.undoLastRestore(for: gameA.id, gameTitle: "Stardew Valley", approvedSavePlan: newGlobPlan)
        }
        #expect(try String(contentsOf: undoGlobDir.appendingPathComponent("OldName.srm"), encoding: .utf8) == "old-v1")

        // 9. Deleted leaf save folder under a symlinked parent keeps SAME rootID (restorable!),
        //    retargeting the symlink changes rootID, symlink alias deduplicates in resolver,
        //    duplicate rootID throws cleanly, AND `~`-normalized paths match across Mac usernames!
        let symTargetA = root.appendingPathComponent("SymTargetA", isDirectory: true)
        let symTargetB = root.appendingPathComponent("SymTargetB", isDirectory: true)
        try FileManager.default.createDirectory(at: symTargetA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: symTargetB, withIntermediateDirectories: true)
        let customLink = root.appendingPathComponent("CustomLink")
        try FileManager.default.createSymbolicLink(atPath: customLink.path, withDestinationPath: symTargetA.path)

        let leafSaves = customLink.appendingPathComponent("SaveLeaf", isDirectory: true)
        let leafSavesTypedLower = customLink.appendingPathComponent("saveleaf", isDirectory: true)
        try FileManager.default.createDirectory(at: leafSaves, withIntermediateDirectories: true)
        try Data("precious-leaf".utf8).write(to: leafSaves.appendingPathComponent("hero.sav"))
        let leafPlanBefore = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [leafSavesTypedLower.path]))
        #expect(leafPlanBefore.specs.count == 1)
        guard case let .created(leafSnap) = try await vault.createSnapshot(gameID: gameB.id, savePlan: leafPlanBefore, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Leaf snap failed")
            return
        }
        try FileManager.default.removeItem(at: leafSaves)
        let leafPlanAfterDelete = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [leafSavesTypedLower.path]))
        #expect(leafPlanBefore.specs[0].rootID == leafPlanAfterDelete.specs[0].rootID)
        _ = try await vault.restoreSnapshot(leafSnap, approvedSavePlan: leafPlanAfterDelete)
        #expect(try String(contentsOf: leafSavesTypedLower.appendingPathComponent("hero.sav"), encoding: .utf8) == "precious-leaf")

        // Reordering case-differing & symlink aliases (`[SaveLeaf, saveleaf]` vs `[saveleaf, SaveLeaf]`) retains the SAME rootID!
        let aliasFwd = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [symTargetA.appendingPathComponent("SaveLeaf").path, leafSavesTypedLower.path]))
        let aliasRev = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [leafSavesTypedLower.path, symTargetA.appendingPathComponent("SaveLeaf").path]))
        #expect(aliasFwd.specs.count == 1)
        #expect(aliasRev.specs.count == 1)
        #expect(aliasFwd.specs[0].rootID == aliasRev.specs[0].rootID)

        // Undo with `approvedSavePlan: nil` on a real case-differing APFS folder (`ActualSpelling` on disk,
        // configured via `actualspelling` without deleting) MUST succeed, while replacing `ActualSpelling`
        // with a symlink to an unrelated directory on the same volume MUST be rejected!
        let actualCaseDir = root.appendingPathComponent("ActualSpelling", isDirectory: true)
        let typedLowerPath = root.appendingPathComponent("actualspelling").path
        try FileManager.default.createDirectory(at: actualCaseDir, withIntermediateDirectories: true)
        try Data("case-v1".utf8).write(to: actualCaseDir.appendingPathComponent("slot.sav"))
        let casePlan = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [typedLowerPath]))
        guard case let .created(caseSnap) = try await vault.createSnapshot(gameID: gameB.id, savePlan: casePlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Case snap failed")
            return
        }
        try Data("case-v2".utf8).write(to: actualCaseDir.appendingPathComponent("slot.sav"))
        _ = try await vault.restoreSnapshot(caseSnap, approvedSavePlan: casePlan)
        let nilPlanUndo = try await vault.undoLastRestore(for: gameB.id, gameTitle: "Other Game", approvedSavePlan: nil)
        #expect(nilPlanUndo.restoredFileCount == 1)
        #expect(try String(contentsOf: actualCaseDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "case-v2")

        // Now restore again, swap `ActualSpelling` for a symlink to an unrelated dir -> nil-plan Undo MUST reject!
        _ = try await vault.restoreSnapshot(caseSnap, approvedSavePlan: casePlan)
        let unrelatedDir = root.appendingPathComponent("UnrelatedTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: unrelatedDir, withIntermediateDirectories: true)
        try Data("unrelated-keep".utf8).write(to: unrelatedDir.appendingPathComponent("slot.sav"))
        try FileManager.default.removeItem(at: actualCaseDir)
        try FileManager.default.createSymbolicLink(atPath: actualCaseDir.path, withDestinationPath: unrelatedDir.path)
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.undoLastRestore(for: gameB.id, gameTitle: "Other Game", approvedSavePlan: nil)
        }
        #expect(try String(contentsOf: unrelatedDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "unrelated-keep")

        // Replace `ActualSpelling` symlink with a DIFFERENT real directory on the same volume (different inode!) ->
        // nil-plan Undo MUST reject with `.directoryIdentityChanged` and leave the replacement folder untouched!
        try FileManager.default.removeItem(at: actualCaseDir)
        try FileManager.default.createDirectory(at: actualCaseDir, withIntermediateDirectories: true)
        try Data("replaced-dir-keep".utf8).write(to: actualCaseDir.appendingPathComponent("slot.sav"))
        do {
            _ = try await vault.undoLastRestore(for: gameB.id, gameTitle: "Other Game", approvedSavePlan: nil)
            Issue.record("Expected directoryIdentityChanged for same-volume replacement directory")
        } catch DurableIOError.directoryIdentityChanged {
            // Expected
        }
        #expect(try String(contentsOf: actualCaseDir.appendingPathComponent("slot.sav"), encoding: .utf8) == "replaced-dir-keep")

        // Nil-plan Undo when a PARENT folder of the save root is swapped for a symlink -> MUST reject with `.symlinkRejected`!
        let parentSwapHost = root.appendingPathComponent("ParentSwapHost", isDirectory: true)
        let parentSwapChild = parentSwapHost.appendingPathComponent("Saves", isDirectory: true)
        let parentSwapOther = root.appendingPathComponent("ParentSwapOther", isDirectory: true)
        let parentSwapOtherChild = parentSwapOther.appendingPathComponent("Saves", isDirectory: true)
        try FileManager.default.createDirectory(at: parentSwapChild, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: parentSwapOtherChild, withIntermediateDirectories: true)
        try Data("parent-v1".utf8).write(to: parentSwapChild.appendingPathComponent("p.sav"))
        try Data("other-parent-keep".utf8).write(to: parentSwapOtherChild.appendingPathComponent("p.sav"))
        let parentSwapPlan = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [parentSwapChild.path]))
        guard case let .created(parentSwapSnap) = try await vault.createSnapshot(gameID: gameB.id, savePlan: parentSwapPlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Parent swap snap failed")
            return
        }
        try Data("parent-v2".utf8).write(to: parentSwapChild.appendingPathComponent("p.sav"))
        _ = try await vault.restoreSnapshot(parentSwapSnap, approvedSavePlan: parentSwapPlan)
        try FileManager.default.removeItem(at: parentSwapHost)
        try FileManager.default.createSymbolicLink(atPath: parentSwapHost.path, withDestinationPath: parentSwapOther.path)
        do {
            _ = try await vault.undoLastRestore(for: gameB.id, gameTitle: "Other Game", approvedSavePlan: nil)
            Issue.record("Expected symlinkRejected when parent directory was swapped for a symlink")
        } catch DurableIOError.symlinkRejected {
            // Expected
        }
        #expect(try String(contentsOf: parentSwapOtherChild.appendingPathComponent("p.sav"), encoding: .utf8) == "other-parent-keep")

        // Dangling symlink pointing OUTSIDE `/Volumes` resolved through `SavePathResolver.resolve`:
        // 1. Resolved while offline -> snapshot records `.unavailable` (NOT `.empty`), restoring offline snapshot
        //    after target returns throws `.noSaveRootsConfigured` and leaves live saves intact!
        // 2. Resolved while ONLINE with BOTH direct path + symlink alias deduplicated -> target disappears before
        //    `createSnapshot` -> STILL records `.unavailable` (preserving alias availability check!) and restoring
        //    after target returns NEVER prunes live saves!
        let nasMountTarget = root.appendingPathComponent("mnt/nas/Saves", isDirectory: true)
        let nasLink = root.appendingPathComponent("NASLink")
        try FileManager.default.createSymbolicLink(atPath: nasLink.path, withDestinationPath: nasMountTarget.path)
        let nasOfflinePlan = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [nasMountTarget.path, nasLink.path]))
        guard case let .created(nasOfflineSnap) = try await vault.createSnapshot(gameID: gameB.id, savePlan: nasOfflinePlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("NAS offline snap failed")
            return
        }
        #expect(nasOfflineSnap.decodedManifest?.roots.first?.status == .unavailable)
        try FileManager.default.createDirectory(at: nasMountTarget, withIntermediateDirectories: true)
        try Data("nas-precious".utf8).write(to: nasMountTarget.appendingPathComponent("save.dat"))
        // Configure DIRECT path FIRST and ONLINE symlink alias SECOND so deduplication retains the direct path
        // while preserving `nasLink` in `availabilityCheckPaths`!
        let nasOnlineDualPlan = await resolver.resolve(
            for: gameB.game,
            installation: nil,
            override: GameOverride(gameID: gameB.id, customSavePaths: [nasMountTarget.path, nasLink.path])
        )
        #expect(nasOnlineDualPlan.specs.count == 1)
        do {
            _ = try await vault.restoreSnapshot(nasOfflineSnap, approvedSavePlan: nasOnlineDualPlan)
            Issue.record("Expected noSaveRootsConfigured restoring all-unavailable snapshot")
        } catch SaveVaultError.noSaveRootsConfigured {
            // Expected
        }
        #expect(try String(contentsOf: nasMountTarget.appendingPathComponent("save.dat"), encoding: .utf8) == "nas-precious")
        // Target disappears AFTER online dual-path resolution -> snapshotting STILL records `.unavailable`!
        try FileManager.default.removeItem(at: nasMountTarget)
        guard case let .created(nasWentOfflineSnap) = try await vault.createSnapshot(gameID: gameB.id, savePlan: nasOnlineDualPlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("NAS went-offline snap failed")
            return
        }
        #expect(nasWentOfflineSnap.decodedManifest?.roots.first?.status == .unavailable)
        // Recreate target with a new save -> restoring `nasWentOfflineSnap` MUST NOT prune it!
        try FileManager.default.createDirectory(at: nasMountTarget, withIntermediateDirectories: true)
        try Data("nas-after-return".utf8).write(to: nasMountTarget.appendingPathComponent("save.dat"))
        do {
            _ = try await vault.restoreSnapshot(nasWentOfflineSnap, approvedSavePlan: nasOnlineDualPlan)
            Issue.record("Expected noSaveRootsConfigured restoring offline dual-alias snapshot")
        } catch SaveVaultError.noSaveRootsConfigured {
            // Expected
        }
        #expect(try String(contentsOf: nasMountTarget.appendingPathComponent("save.dat"), encoding: .utf8) == "nas-after-return")

        // Retargeted LUDUSAVI symlink (non-`custom-` rootID!): resolving a Ludusavi plan while symlink points
        // to A, then retargeting the symlink to B MUST fail closed with `.unapprovedSaveRoot` on createSnapshot,
        // Restore, AND Undo without modifying or pruning B!
        let ludusaviHome = root.appendingPathComponent("FakeHome", isDirectory: true)
        let ludusaviParent = ludusaviHome.appendingPathComponent("Library/Application Support", isDirectory: true)
        let ludusaviDirA = root.appendingPathComponent("LudusaviDirA", isDirectory: true)
        let ludusaviDirB = root.appendingPathComponent("LudusaviDirB", isDirectory: true)
        try FileManager.default.createDirectory(at: ludusaviParent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ludusaviDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ludusaviDirB, withIntermediateDirectories: true)
        try Data("ludu-A-v1".utf8).write(to: ludusaviDirA.appendingPathComponent("save.json"))
        try Data("ludu-B-precious".utf8).write(to: ludusaviDirB.appendingPathComponent("save.json"))
        let ludusaviLink = ludusaviParent.appendingPathComponent("FakeLuduGame")
        try FileManager.default.createSymbolicLink(atPath: ludusaviLink.path, withDestinationPath: ludusaviDirA.path)
        let ludusaviStore = LudusaviManifestStore(entries: [
            LudusaviManifestEntry(
                steamAppID: 999_001,
                title: "Fake Ludusavi Game",
                macOSPaths: ["<home>/Library/Application Support/FakeLuduGame"]
            )
        ])
        let ludusaviResolver = SavePathResolver(
            runnerRegistry: RunnerRegistry(runtimeManager: rtManager, paths: paths, hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true)),
            manifestStore: ludusaviStore,
            paths: paths,
            homeDirectory: ludusaviHome
        )
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:999001",
                title: "Fake Ludusavi Game",
                source: .steam,
                platformSystem: .macOS,
                steamAppID: 999_001,
                buildVariant: .macOS,
                installOwner: .steam,
                installPath: root.path
            )
        ], scannedScopes: [])
        let luduEntry = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 999_001 })
        let luduGame = luduEntry.game
        let luduInstall = try #require(luduEntry.installations.first)
        let luduPlan = await ludusaviResolver.resolve(for: luduGame, installation: luduInstall, override: nil)
        #expect(luduPlan.specs.count == 1)
        #expect(luduPlan.specs[0].rootID.hasPrefix("ludusavi-"))
        guard case let .created(luduSnap) = try await vault.createSnapshot(gameID: luduGame.id, savePlan: luduPlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Ludusavi snap failed")
            return
        }
        try Data("ludu-A-v2".utf8).write(to: ludusaviDirA.appendingPathComponent("save.json"))
        _ = try await vault.restoreSnapshot(luduSnap, approvedSavePlan: luduPlan)
        // Retarget the Ludusavi symlink from A -> B!
        try FileManager.default.removeItem(at: ludusaviLink)
        try FileManager.default.createSymbolicLink(atPath: ludusaviLink.path, withDestinationPath: ludusaviDirB.path)
        do {
            _ = try await vault.createSnapshot(gameID: luduGame.id, savePlan: luduPlan, trigger: .manual, settleMilliseconds: 0)
            Issue.record("Expected unapprovedSaveRoot on retargeted Ludusavi createSnapshot")
        } catch SaveVaultError.unapprovedSaveRoot(let badID) {
            #expect(badID == luduPlan.specs[0].rootID)
        }
        do {
            _ = try await vault.restoreSnapshot(luduSnap, approvedSavePlan: luduPlan)
            Issue.record("Expected unapprovedSaveRoot on retargeted Ludusavi restoreSnapshot")
        } catch SaveVaultError.unapprovedSaveRoot(let badID) {
            #expect(badID == luduPlan.specs[0].rootID)
        }
        do {
            _ = try await vault.undoLastRestore(for: luduGame.id, gameTitle: "Fake Ludusavi Game", approvedSavePlan: luduPlan)
            Issue.record("Expected unapprovedSaveRoot on retargeted Ludusavi undoLastRestore")
        } catch SaveVaultError.unapprovedSaveRoot(let badID) {
            #expect(badID == luduPlan.specs[0].rootID)
        }
        #expect(try String(contentsOf: ludusaviDirB.appendingPathComponent("save.json"), encoding: .utf8) == "ludu-B-precious")

        // ProcessSessionMonitor lock symmetry: when a symlinked save root goes offline OR is retargeted
        // mid-game, exiting the child process MUST release the exact acquired lock key (zero leaked locks)!
        let lockDirA = root.appendingPathComponent("LockSymDirA", isDirectory: true)
        let lockDirB = root.appendingPathComponent("LockSymDirB", isDirectory: true)
        try FileManager.default.createDirectory(at: lockDirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lockDirB, withIntermediateDirectories: true)
        try Data("lock-a".utf8).write(to: lockDirA.appendingPathComponent("s.sav"))
        let lockSym = root.appendingPathComponent("LockSymLink")
        try FileManager.default.createSymbolicLink(atPath: lockSym.path, withDestinationPath: lockDirA.path)
        let instBID = try #require(gameB.installations.first?.id)

        // Case (a): Target disappears mid-session, then returns after exit.
        let gateFileA = root.appendingPathComponent("gate-a")
        let lockLaunchPlanA = LaunchPlan(
            gameID: gameB.id,
            installationID: instBID,
            runnerID: .nativeMacOS,
            action: .spawnProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "while [ ! -f \"\(gateFileA.path)\" ]; do sleep 0.02; done"],
                workingDirectory: root,
                environment: EnvironmentAllowlist.sanitizedHostEnvironment()
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            protectedSaveRoots: [lockSym.path]
        )
        _ = try await monitor.launch(plan: lockLaunchPlanA)
        try FileManager.default.removeItem(at: lockDirA)
        try Data("go".utf8).write(to: gateFileA)
        for _ in 0..<100 where await monitor.isGameLocked(gameB.id) {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        try FileManager.default.createDirectory(at: lockDirA, withIntermediateDirectories: true)
        try Data("lock-a-back".utf8).write(to: lockDirA.appendingPathComponent("s.sav"))
        #expect(await monitor.isSaveContainerLocked(lockDirA.path) == false)
        #expect(await monitor.isSaveContainerLocked(lockSym.path) == false)
        let afterOfflinePlan = await resolver.resolve(for: gameB.game, installation: nil, override: GameOverride(gameID: gameB.id, customSavePaths: [lockSym.path]))
        _ = try await vault.createSnapshot(gameID: gameB.id, savePlan: afterOfflinePlan, trigger: .manual, settleMilliseconds: 0)

        // Case (b): Symlink is retargeted A -> B mid-session, then process exits.
        let gateFileB = root.appendingPathComponent("gate-b")
        let lockLaunchPlanB = LaunchPlan(
            gameID: gameB.id,
            installationID: instBID,
            runnerID: .nativeMacOS,
            action: .spawnProcess(
                executableURL: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "while [ ! -f \"\(gateFileB.path)\" ]; do sleep 0.02; done"],
                workingDirectory: root,
                environment: EnvironmentAllowlist.sanitizedHostEnvironment()
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: .desktopWindow,
            effectiveDisplayPolicy: .desktopWindow,
            displayPolicySupport: .supported,
            protectedSaveRoots: [lockSym.path]
        )
        _ = try await monitor.launch(plan: lockLaunchPlanB)
        try FileManager.default.removeItem(at: lockSym)
        try FileManager.default.createSymbolicLink(atPath: lockSym.path, withDestinationPath: lockDirB.path)
        try Data("go".utf8).write(to: gateFileB)
        for _ in 0..<100 where await monitor.isGameLocked(gameB.id) {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(await monitor.isSaveContainerLocked(lockDirA.path) == false)
        #expect(await monitor.isSaveContainerLocked(lockDirB.path) == false)
        #expect(await monitor.isSaveContainerLocked(lockSym.path) == false)

        // Component-by-component `openat(..., O_NOFOLLOW)` in `HeldDirectoryDescriptor`:
        // resolve `root` first so the test specifically hits `NoFollowParentLink` (not `/var`),
        // verifying that a symlinked PARENT component with `createIfMissing: true` throws
        // `.symlinkRejected` on `NoFollowParentLink` without creating anything inside the target!
        let resolvedRoot = DurableFileIO.resolveSymlinkComponentsOnly(root.path)
        let noFollowParentTarget = URL(fileURLWithPath: resolvedRoot).appendingPathComponent("NoFollowParentTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: noFollowParentTarget, withIntermediateDirectories: true)
        let noFollowParentLink = URL(fileURLWithPath: resolvedRoot).appendingPathComponent("NoFollowParentLink")
        try FileManager.default.createSymbolicLink(atPath: noFollowParentLink.path, withDestinationPath: noFollowParentTarget.path)
        let childUnderSymParent = noFollowParentLink.appendingPathComponent("NewMissingLeaf").path
        do {
            _ = try HeldDirectoryDescriptor(
                directoryPath: childUnderSymParent,
                rejectSymlinks: true,
                createIfMissing: true
            )
            Issue.record("Expected symlinkRejected when parent component is a symlink with createIfMissing: true")
        } catch DurableIOError.symlinkRejected(let rejectedPath) {
            #expect(rejectedPath.hasSuffix("/NoFollowParentLink"))
        }
        #expect(!FileManager.default.fileExists(atPath: noFollowParentTarget.appendingPathComponent("NewMissingLeaf").path))

        // Repeated `enumerateSafeFiles` on the same `HeldDirectoryDescriptor` returns identical results
        // every time, AND opening a FIFO via `readRegularFileData`/`sha256OfFile` rejects immediately
        // without blocking (thanks to `O_NONBLOCK` before `fstat` `S_IFREG` verification)!
        let repeatEnumDir = URL(fileURLWithPath: resolvedRoot).appendingPathComponent("RepeatEnumAndFIFO", isDirectory: true)
        try FileManager.default.createDirectory(at: repeatEnumDir, withIntermediateDirectories: true)
        try Data("file-1".utf8).write(to: repeatEnumDir.appendingPathComponent("one.sav"))
        try Data("file-2".utf8).write(to: repeatEnumDir.appendingPathComponent("two.sav"))
        let fifoPath = repeatEnumDir.appendingPathComponent("trap.fifo").path
        #expect(Darwin.mkfifo(fifoPath, 0o600) == 0)
        let repeatDesc = try HeldDirectoryDescriptor(directoryPath: repeatEnumDir.path, rejectSymlinks: true)
        defer { repeatDesc.close() }
        let firstPass = try repeatDesc.enumerateSafeFiles(globPatterns: []) { _, _, _ in true }
        let secondPass = try repeatDesc.enumerateSafeFiles(globPatterns: []) { _, _, _ in true }
        #expect(firstPass == ["one.sav", "two.sav"])
        #expect(secondPass == ["one.sav", "two.sav"])
        do {
            _ = try repeatDesc.readRegularFileData(relativePath: "trap.fifo")
            Issue.record("Expected openFailed(EINVAL) reading FIFO via readRegularFileData")
        } catch DurableIOError.openFailed(_, errno: let code) {
            #expect(code == EINVAL)
        }
        do {
            _ = try repeatDesc.sha256OfFile(relativePath: "trap.fifo")
            Issue.record("Expected openFailed(EINVAL) hashing FIFO via sha256OfFile")
        } catch DurableIOError.openFailed(_, errno: let code) {
            #expect(code == EINVAL)
        }

        // Search-only (`0111`) intermediate parent traversal via `O_SEARCH` fallback succeeds!
        let searchOnlyParent = URL(fileURLWithPath: resolvedRoot).appendingPathComponent("SearchOnlyParent", isDirectory: true)
        let searchOnlyLeaf = searchOnlyParent.appendingPathComponent("Leaf", isDirectory: true)
        try FileManager.default.createDirectory(at: searchOnlyLeaf, withIntermediateDirectories: true)
        try Data("ok".utf8).write(to: searchOnlyLeaf.appendingPathComponent("s.sav"))
        #expect(Darwin.chmod(searchOnlyParent.path, 0o111) == 0)
        defer { _ = Darwin.chmod(searchOnlyParent.path, 0o755) }
        let searchDesc = try HeldDirectoryDescriptor(directoryPath: searchOnlyLeaf.path, rejectSymlinks: true)
        defer { searchDesc.close() }
        #expect(try searchDesc.enumerateSafeFiles(globPatterns: []) { _, _, _ in true } == ["s.sav"])
        _ = Darwin.chmod(searchOnlyParent.path, 0o755)

        // `fstatat` metadata failure (`EACCES` via deny-readattr ACL) MUST throw (never silently drop a save file)!
        let aclFile = searchOnlyLeaf.appendingPathComponent("denied.sav")
        try Data("secret".utf8).write(to: aclFile)
        let chmodProc = Process()
        chmodProc.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmodProc.arguments = ["+a", "everyone deny readattr", aclFile.path]
        try chmodProc.run()
        chmodProc.waitUntilExit()
        defer {
            let clearProc = Process()
            clearProc.executableURL = URL(fileURLWithPath: "/bin/chmod")
            clearProc.arguments = ["-N", aclFile.path]
            try? clearProc.run()
            clearProc.waitUntilExit()
        }
        if chmodProc.terminationStatus == 0 {
            do {
                _ = try searchDesc.enumerateSafeFiles(globPatterns: []) { _, _, _ in true }
                Issue.record("Expected openFailed(EACCES) when fstatat fails on a save file")
            } catch DurableIOError.openFailed(_, errno: let code) {
                #expect(code == EACCES)
            }
        }

        // Pre-resolved plan pointing to a symlink that is later retargeted from A -> B MUST fail closed
        // with `.unapprovedSaveRoot` for createSnapshot, Restore, AND Undo before touching B!
        let staleLink = root.appendingPathComponent("StaleSymlinkRoot")
        try FileManager.default.createSymbolicLink(atPath: staleLink.path, withDestinationPath: symTargetA.path)
        try Data("A-target-save".utf8).write(to: symTargetA.appendingPathComponent("a.sav"))
        try Data("B-precious-save".utf8).write(to: symTargetB.appendingPathComponent("b.sav"))
        let staleRootID = SaveRootIDGenerator.customRootID(expandedPath: staleLink.path)
        let stalePlan = ResolvedSavePlan(gameID: gameB.id, specs: [
            SavePathSpec(rootID: staleRootID, path: staleLink.path, isolation: .gameScoped),
        ])
        guard case let .created(staleSymSnap) = try await vault.createSnapshot(gameID: gameB.id, savePlan: stalePlan, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Stale sym snap failed")
            return
        }
        try Data("A-v2-before-restore".utf8).write(to: symTargetA.appendingPathComponent("a.sav"))
        _ = try await vault.restoreSnapshot(staleSymSnap, approvedSavePlan: stalePlan)
        try FileManager.default.removeItem(at: staleLink)
        try FileManager.default.createSymbolicLink(atPath: staleLink.path, withDestinationPath: symTargetB.path)
        do {
            _ = try await vault.createSnapshot(gameID: gameB.id, savePlan: stalePlan, trigger: .manual, settleMilliseconds: 0)
            Issue.record("Expected unapprovedSaveRoot on retargeted createSnapshot")
        } catch SaveVaultError.unapprovedSaveRoot(let badID) {
            #expect(badID == staleRootID)
        }
        do {
            _ = try await vault.restoreSnapshot(staleSymSnap, approvedSavePlan: stalePlan)
            Issue.record("Expected unapprovedSaveRoot on retargeted Restore")
        } catch SaveVaultError.unapprovedSaveRoot(let badID) {
            #expect(badID == staleRootID)
        }
        do {
            _ = try await vault.undoLastRestore(for: gameB.id, gameTitle: "Other Game", approvedSavePlan: stalePlan)
            Issue.record("Expected unapprovedSaveRoot on retargeted Undo")
        } catch SaveVaultError.unapprovedSaveRoot(let badID) {
            #expect(badID == staleRootID)
        }
        #expect(try String(contentsOf: symTargetB.appendingPathComponent("b.sav"), encoding: .utf8) == "B-precious-save")

        let idBeforeRetarget = SaveRootIDGenerator.customRootID(expandedPath: customLink.path)
        try FileManager.default.removeItem(at: customLink)
        try FileManager.default.createSymbolicLink(atPath: customLink.path, withDestinationPath: symTargetB.path)
        let idAfterRetarget = SaveRootIDGenerator.customRootID(expandedPath: customLink.path)
        #expect(idBeforeRetarget != idAfterRetarget)
        let idMacA = SaveRootIDGenerator.customRootID(expandedPath: "/Users/alice/MySaves", homeDirectory: URL(fileURLWithPath: "/Users/alice"))
        let idMacB = SaveRootIDGenerator.customRootID(expandedPath: "/Users/bob/MySaves", homeDirectory: URL(fileURLWithPath: "/Users/bob"))
        #expect(idMacA == idMacB)
        // Greek sigma (`Σ` vs `ς`), `U+03AA U+0301`, and distinct APFS dirs (`U+1FB3 U+0323` vs `U+03B1 U+03B9 U+0323`)
        // keep exact IDs before/after deletion and NEVER collide!
        let sigmaDir = root.appendingPathComponent("Σ", isDirectory: true)
        try FileManager.default.createDirectory(at: sigmaDir, withIntermediateDirectories: true)
        let idSigmaBefore = SaveRootIDGenerator.customRootID(expandedPath: root.appendingPathComponent("ς").path)
        try FileManager.default.removeItem(at: sigmaDir)
        let idSigmaAfter = SaveRootIDGenerator.customRootID(expandedPath: root.appendingPathComponent("ς").path)
        #expect(idSigmaBefore == idSigmaAfter)

        let idDecompBefore = SaveRootIDGenerator.customRootID(expandedPath: root.appendingPathComponent("\u{03AA}\u{0301}").path)
        let decompDir = root.appendingPathComponent("\u{03CA}\u{0301}", isDirectory: true)
        try FileManager.default.createDirectory(at: decompDir, withIntermediateDirectories: true)
        let idDecompWhileExisting = SaveRootIDGenerator.customRootID(expandedPath: root.appendingPathComponent("\u{03AA}\u{0301}").path)
        try FileManager.default.removeItem(at: decompDir)
        #expect(idDecompBefore == idDecompWhileExisting)

        let idDistinct1 = SaveRootIDGenerator.customRootID(expandedPath: root.appendingPathComponent("\u{1FB3}\u{0323}").path)
        let idDistinct2 = SaveRootIDGenerator.customRootID(expandedPath: root.appendingPathComponent("\u{03B1}\u{03B9}\u{0323}").path)
        #expect(idDistinct1 != idDistinct2)

        // Programmatic duplicate rootID throws cleanly in createSnapshot AND restoreSnapshot instead of trapping!
        let dupPlan = ResolvedSavePlan(gameID: gameB.id, specs: [
            SavePathSpec(rootID: "dup", path: symTargetA.path, isolation: .gameScoped),
            SavePathSpec(rootID: "dup", path: symTargetB.path, isolation: .gameScoped),
        ])
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.createSnapshot(gameID: gameB.id, savePlan: dupPlan, trigger: .manual, settleMilliseconds: 0)
        }
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(leafSnap, approvedSavePlan: dupPlan)
        }

        // 10. Offline, unreadable, or symlink-root source vault migration MUST fail closed BEFORE switching `vaultRootURL`!
        let prevVault = await vault.currentVaultRoot()
        let offlineSource = URL(fileURLWithPath: "/Volumes/LAR_OFFLINE_MIGRATE_SRC_999/Vault")
        await vault.setVaultRoot(offlineSource)
        let newDest = root.appendingPathComponent("EmptyDestVault", isDirectory: true)
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.migrateVaultRoot(to: newDest)
        }
        #expect(await vault.currentVaultRoot() == offlineSource)

        // Unreadable (`chmod 000`) source vault MUST fail migration even with zero SQLite rows!
        let unreadableVault = root.appendingPathComponent("UnreadableVault", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableVault.appendingPathComponent("manifests"), withIntermediateDirectories: true)
        try Data("orphan".utf8).write(to: unreadableVault.appendingPathComponent("manifests/orphan.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableVault.path)
        await vault.setVaultRoot(unreadableVault)
        await #expect(throws: Error.self) {
            _ = try await vault.migrateVaultRoot(to: newDest)
        }
        #expect(await vault.currentVaultRoot() == unreadableVault)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadableVault.path)

        // Symlink at `manifests` root inside source vault MUST be rejected (never exfiltrating outside files)!
        let outsideDir = root.appendingPathComponent("OutsideSecret", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outsideDir.appendingPathComponent("secret.txt"))
        let symVault = root.appendingPathComponent("SymRootVault", isDirectory: true)
        try FileManager.default.createDirectory(at: symVault, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symVault.appendingPathComponent("manifests").path, withDestinationPath: outsideDir.path)
        await vault.setVaultRoot(symVault)
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.migrateVaultRoot(to: newDest)
        }
        #expect(await vault.currentVaultRoot() == symVault)

        // Symlinked destination `manifests` OR unused symlinked `blobs/ff` shard MUST be rejected BEFORE switching!
        await vault.setVaultRoot(prevVault)
        let symDestVault = root.appendingPathComponent("SymDestVault", isDirectory: true)
        try FileManager.default.createDirectory(at: symDestVault, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symDestVault.appendingPathComponent("manifests").path, withDestinationPath: outsideDir.path)
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.migrateVaultRoot(to: symDestVault)
        }
        #expect(await vault.currentVaultRoot() == prevVault)

        let symShardDest = root.appendingPathComponent("SymShardDestVault", isDirectory: true)
        try FileManager.default.createDirectory(at: symShardDest.appendingPathComponent("blobs"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symShardDest.appendingPathComponent("blobs/ff").path, withDestinationPath: outsideDir.path)
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.migrateVaultRoot(to: symShardDest)
        }
        #expect(await vault.currentVaultRoot() == prevVault)

        // Evicted `.icloud` blob inside source vault MUST also fail migration before switching!
        await vault.setVaultRoot(prevVault)
        let icloudStub = prevVault.appendingPathComponent("blobs/aa/.fakeblob.icloud")
        try FileManager.default.createDirectory(at: icloudStub.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: icloudStub)
        await #expect(throws: DurableIOError.self) {
            _ = try await vault.migrateVaultRoot(to: newDest)
        }
        #expect(await vault.currentVaultRoot() == prevVault)
        try FileManager.default.removeItem(at: icloudStub)

        // 11. Corrupt -> repaired -> Re-Check atomically transfers `corrupt-recovery-*` lock to `recovery-*` and rolls back!
        try Data("A-corrupt-repair".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        await #expect(throws: SaveVaultError.self) {
            _ = try await vault.restoreSnapshot(snapA, approvedSavePlan: planA, faultInjection: .failDuringApplyAndRollback)
        }
        let recDirCorrupt = try #require(
            try FileManager.default.contentsOfDirectory(at: paths.restoreRecoveryDirectory, includingPropertiesForKeys: nil).first
        )
        let jCorruptURL = recDirCorrupt.appendingPathComponent("restore-journal.json")
        let origJournalBytes = try Data(contentsOf: jCorruptURL)
        // Write a valid sibling `pre-restore-manifest.json` so corrupt recovery acquires per-game `corrupt-recovery-*` lock!
        let sibManifest = SaveSnapshotManifest(
            gameID: gameA.id,
            trigger: .preRestore,
            roots: [SaveManifestRootEntry(rootID: "shared-id", canonicalPath: dirA.path, isolation: .gameScoped, status: .captured, fileCount: 1, totalBytes: 1)],
            files: []
        )
        try JSONEncoder().encode(sibManifest).write(to: recDirCorrupt.appendingPathComponent("pre-restore-manifest.json"))
        // Release the existing `recovery-*` lock (simulating restart) and corrupt the journal
        let freshMonitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await freshMonitor.startupReconcile()
        let freshVault = SaveVaultManager(repository: repo, sessionMonitor: freshMonitor, paths: paths, vaultRootURL: prevVault)
        try Data("{corrupt".utf8).write(to: jCorruptURL)
        let rCorrupt = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(rCorrupt.corruptedJournalCount == 1)
        #expect(await freshMonitor.isGameLocked(gameA.id))
        // Now simulate Case A: corrupt -> directory chmod 000 for one pass -> both repaired -> MUST roll back & unlock!
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: recDirCorrupt.path)
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(await freshMonitor.globalVaultRecoveryBarrier() != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: recDirCorrupt.path)
        try origJournalBytes.write(to: jCorruptURL)
        let rRepaired = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(rRepaired.rolledBackApplyingCount == 1)
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-corrupt-repair")
        #expect(!(await freshMonitor.isGameLocked(gameA.id)))
        #expect(await freshMonitor.globalVaultRecoveryBarrier() == nil)

        // Case B: committed `.promotingPreRestore` offline -> unreadable journal for one pass -> readable -> unlocked & Undo works!
        try Data("A-case-B-before".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        _ = try await freshVault.restoreSnapshot(snapA, approvedSavePlan: planA, faultInjection: .simulateVaultOfflineOnPromotion)
        let promoDirB = try #require(
            try FileManager.default.contentsOfDirectory(at: paths.restoreRecoveryDirectory, includingPropertiesForKeys: nil).first
        )
        let promoJournalB = promoDirB.appendingPathComponent("restore-journal.json")
        let savedPromoJournalBytes = try Data(contentsOf: promoJournalB)
        await freshVault.setVaultRoot(URL(fileURLWithPath: "/Volumes/LAR_OFFLINE_CASE_B_999/Vault"))
        try Data("{transient-corrupt".utf8).write(to: promoJournalB)
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(await freshMonitor.isGameLocked(gameA.id)) // Corrupt lock acquired from sibling pre-restore-manifest.json
        try savedPromoJournalBytes.write(to: promoJournalB)
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(!(await freshMonitor.isGameLocked(gameA.id))) // Corrupt lock released on decoded `.promotingPreRestore`!
        let caseBUndo = try await freshVault.undoLastRestore(for: gameA.id, gameTitle: "Stardew Valley", approvedSavePlan: planA)
        #expect(caseBUndo.usedLocalRecoveryCopy == true)
        #expect(try String(contentsOf: dirA.appendingPathComponent("a.sav"), encoding: .utf8) == "A-case-B-before")
        await freshVault.setVaultRoot(prevVault)

        // Unconditional orphan-lock cleanup test: fail rollback -> remove recovery dir manually -> reconcile MUST release lock!
        try Data("A-orphan-test".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        await #expect(throws: SaveVaultError.self) {
            _ = try await freshVault.restoreSnapshot(snapA, approvedSavePlan: planA, faultInjection: .failDuringApplyAndRollback)
        }
        #expect(await freshMonitor.isGameLocked(gameA.id))
        let orphanDirs = try FileManager.default.contentsOfDirectory(at: paths.restoreRecoveryDirectory, includingPropertiesForKeys: nil)
        #expect(!orphanDirs.isEmpty)
        for d in orphanDirs { try FileManager.default.removeItem(at: d) }
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(!(await freshMonitor.isGameLocked(gameA.id)))

        // 12. Unreadable recovery subdirectory (`chmod 000`) MUST NOT be discarded and MUST engage global barrier!
        let lockedSubdir = paths.restoreRecoveryDirectory.appendingPathComponent("locked-subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: lockedSubdir, withIntermediateDirectories: true)
        try origJournalBytes.write(to: lockedSubdir.appendingPathComponent("restore-journal.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedSubdir.path)
        let rLockedSub = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(rLockedSub.discardedPreparingCount == 0)
        #expect(rLockedSub.corruptedJournalCount == 1)
        #expect(await freshMonitor.globalVaultRecoveryBarrier() != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedSubdir.path)
        try FileManager.default.removeItem(at: lockedSubdir)
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(await freshMonitor.globalVaultRecoveryBarrier() == nil)

        // 13. Concurrent reconcile pass overlapping with a failed rollback MUST NEVER release the newly acquired
        //     `recovery-*` lock, while deleting a recovery directory between passes DOES release the orphaned lock!
        //     Seed a pending promotion for gameB so reconcile suspends across an `await` while gameA fails rollback!
        let dirBForPromo = root.appendingPathComponent("GameBPromoSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: dirBForPromo, withIntermediateDirectories: true)
        try Data("B-promo-v1".utf8).write(to: dirBForPromo.appendingPathComponent("b.sav"))
        let planBPromo = ResolvedSavePlan(gameID: gameB.id, specs: [SavePathSpec(rootID: "b-promo", path: dirBForPromo.path, isolation: .gameScoped)])
        guard case let .created(snapBPromo) = try await freshVault.createSnapshot(gameID: gameB.id, savePlan: planBPromo, trigger: .manual, settleMilliseconds: 0) else {
            Issue.record("Snap B promo failed")
            return
        }
        try Data("B-promo-v2".utf8).write(to: dirBForPromo.appendingPathComponent("b.sav"))
        _ = try await freshVault.restoreSnapshot(snapBPromo, approvedSavePlan: planBPromo, faultInjection: .simulateVaultOfflineOnPromotion)

        // Race a reconcile pass (promoting gameB) concurrently against gameA's `.failDuringApplyAndRollback`!
        try Data("A-concurrent-race".utf8).write(to: dirA.appendingPathComponent("a.sav"))
        async let concurrentReconcile = freshVault.reconcilePendingRecoveriesOnStartup()
        await #expect(throws: SaveVaultError.self) {
            _ = try await freshVault.restoreSnapshot(snapA, approvedSavePlan: planA, faultInjection: .failDuringApplyAndRollback)
        }
        _ = await concurrentReconcile
        // Either reconcile already rolled A back cleanly OR A's live recovery lock MUST still be held!
        let leftoverRecDirs = (try? FileManager.default.contentsOfDirectory(at: paths.restoreRecoveryDirectory, includingPropertiesForKeys: nil)) ?? []
        if !leftoverRecDirs.isEmpty {
            #expect(await freshMonitor.isGameLocked(gameA.id))
            // Removing the recovery directory manually and reconciling MUST release the orphaned lock!
            for d in leftoverRecDirs { try? FileManager.default.removeItem(at: d) }
            _ = await freshVault.reconcilePendingRecoveriesOnStartup()
            #expect(!(await freshMonitor.isGameLocked(gameA.id)))
        }

        // Global barrier (unreadable `RestoreRecovery` dir) MUST fail closed & block `migrateVaultRoot`, then clear on restore!
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: paths.restoreRecoveryDirectory.path)
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(await freshMonitor.globalVaultRecoveryBarrier() != nil)
        await #expect(throws: RunnerError.self) {
            _ = try await freshVault.migrateVaultRoot(to: newDest)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.restoreRecoveryDirectory.path)
        _ = await freshVault.reconcilePendingRecoveriesOnStartup()
        #expect(await freshMonitor.globalVaultRecoveryBarrier() == nil)
    }
}

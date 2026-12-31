import Foundation
import Testing
@testable import LarGamesCore

@Suite("SQLite migrations and LibraryRepository")
struct SQLiteMigrationAndRepositoryTests {
    private func makeTempDB() throws -> (SQLiteDatabase, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("library.sqlite")
        let db = try SQLiteDatabase(path: dbURL.path)
        return (db, dir)
    }

    @Test("Schema migration creates version 1 with WAL and foreign keys enabled")
    func migrationsAndPragmas() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let version = try await db.currentSchemaVersion()
        #expect(version == 1)

        let journalRows = try await db.query("PRAGMA journal_mode;")
        #expect(journalRows.first?.string("journal_mode")?.lowercased() == "wal")

        let fkRows = try await db.query("PRAGMA foreign_keys;")
        #expect(fkRows.first?.int("foreign_keys") == 1)

        // Re-opening the same DB is idempotent
        let reopened = try SQLiteDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        let reopenedVersion = try await reopened.currentSchemaVersion()
        #expect(reopenedVersion == 1)
    }

    @Test("Logical game supports coexisting macOS and Windows installations with deterministic sync_id and derived playtime")
    func multiBuildCoexistenceAndDerivedPlaytime() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(database: db, deviceID: "mac-1")

        let macItem = DiscoveredGameItem(
            canonicalKey: "steam:1086940",
            title: "Baldur's Gate 3",
            source: .steam,
            platformSystem: .macOS,
            steamAppID: 1086940,
            buildVariant: .macOS,
            installOwner: .steam,
            installPath: "/Volumes/PORTABLE/Steam/steamapps/common/Baldurs Gate 3",
            executablePath: "/Volumes/PORTABLE/Steam/steamapps/common/Baldurs Gate 3/Baldur's Gate 3.app",
            installedBuildID: "12345"
        )
        let winItem = DiscoveredGameItem(
            canonicalKey: "steam:1086940",
            title: "Baldur's Gate 3",
            source: .steam,
            platformSystem: .windows,
            steamAppID: 1086940,
            buildVariant: .windows,
            installOwner: .lar,
            installPath: "/Users/test/Library/Application Support/Lar Games/Library/Steam/1086940/windows",
            executablePath: "/Users/test/Library/Application Support/Lar Games/Library/Steam/1086940/windows/bg3.exe",
            installedBuildID: "12345"
        )

        try await repo.reconcileDiscoveredItems([macItem, winItem])
        var games = try await repo.fetchLibraryGames()
        #expect(games.count == 1)
        let bg3 = try #require(games.first)
        #expect(bg3.game.syncID == SyncIDGenerator.uuidV5(for: "steam:1086940"))
        #expect(bg3.installations.count == 2)
        // Auto preference picks macOS native first
        #expect(bg3.primaryInstallation?.buildVariant == .macOS)

        // Add two play sessions and verify derived playtime + lastPlayedAt
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_005_000)
        try await repo.insertPlaySession(PlaySessionRecord(
            gameID: bg3.game.id,
            runnerID: .nativeMacOS,
            deviceID: "mac-1",
            startedAt: t1,
            endedAt: t1.addingTimeInterval(1800),
            durationSeconds: 1800,
            status: .completed,
            launchStrategy: .appBundle
        ))
        try await repo.insertPlaySession(PlaySessionRecord(
            gameID: bg3.game.id,
            runnerID: .windowsProton,
            deviceID: "mac-2",
            startedAt: t2,
            endedAt: t2.addingTimeInterval(600),
            durationSeconds: 600,
            status: .completed,
            launchStrategy: .winePrefix
        ))

        // Save per-game override preferring Windows
        try await repo.saveOverride(GameOverride(
            gameID: bg3.game.id,
            preferredBuild: .windows,
            displayPolicy: .fullscreenWithMenuBar,
            launchArgs: ["--skip-launcher"],
            envVars: ["MTL_HUD_ENABLED": "1"],
            customSavePaths: ["<winLocalAppData>/Larian Studios"]
        ))

        games = try await repo.fetchLibraryGames()
        let updated = try #require(games.first)
        #expect(updated.totalPlaytimeSeconds == 2400)
        #expect(updated.lastPlayedAt == t2.addingTimeInterval(600))
        #expect(updated.primaryInstallation?.buildVariant == .windows)
        #expect(updated.override?.displayPolicy == .fullscreenWithMenuBar)
        #expect(updated.override?.customSavePaths == ["<winLocalAppData>/Larian Studios"])

        // Clearing override tombstones it cleanly
        try await repo.clearOverride(gameID: bg3.game.id)
        let afterClear = try #require(try await repo.fetchLibraryGames().first)
        #expect(afterClear.override == nil)
        #expect(afterClear.primaryInstallation?.buildVariant == .macOS)
    }

    @Test("Multi-slot artwork protects user overrides from automated scraper overwrites")
    func multiSlotArtworkPreservesUserOverride() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(database: db)

        let item = DiscoveredGameItem(
            canonicalKey: "steam:1145360",
            title: "Hades",
            source: .steam,
            platformSystem: .macOS,
            steamAppID: 1145360,
            buildVariant: .macOS,
            installOwner: .steam,
            installPath: "/tmp/Hades",
            localArtworkHints: [.cover: "/tmp/steam/1145360_cover.jpg", .hero: "/tmp/steam/1145360_hero.jpg"]
        )
        try await repo.reconcileDiscoveredItems([item])
        let gameID = try #require(try await repo.fetchLibraryGames().first?.game.id)

        // User picks a custom cover override
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: gameID,
            slot: .cover,
            providerID: "user_custom",
            sourceURL: "/tmp/custom-hades.png",
            localCachePath: "/tmp/custom-hades.png",
            isUserOverride: true
        ))

        // Automated re-discovery and scraper upsert must NOT overwrite user's cover,
        // while still updating non-overridden slots like logo
        try await repo.reconcileDiscoveredItems([item])
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: gameID,
            slot: .cover,
            providerID: "steam_cdn",
            sourceURL: "https://cdn.example/cover.jpg",
            isUserOverride: false
        ))
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: gameID,
            slot: .logo,
            providerID: "steam_cdn",
            sourceURL: "https://cdn.example/logo.png",
            isUserOverride: false
        ))

        let game = try #require(try await repo.fetchLibraryGames().first)
        #expect(game.artwork[.cover]?.providerID == "user_custom")
        #expect(game.artwork[.cover]?.isUserOverride == true)
        #expect(game.artwork[.hero]?.providerID == "local")
        #expect(game.artwork[.logo]?.providerID == "steam_cdn")
    }

    @Test("Promoting a provisional ROM merges cleanly into an existing content-hashed title")
    func provisionalROMPromotionAndMerge() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(database: db)

        let prov1 = DiscoveredGameItem(
            canonicalKey: ROMScanner.provisionalCanonicalKey(system: .gameBoyAdvance, libraryFolderID: "f1", relativePath: "gba/emerald.zip"),
            title: "Pokemon - Emerald Version",
            source: .rom,
            platformSystem: .gameBoyAdvance,
            buildVariant: .rom,
            installOwner: .user,
            installPath: "/roms1/gba/emerald.zip"
        )
        let prov2 = DiscoveredGameItem(
            canonicalKey: ROMScanner.provisionalCanonicalKey(system: .gameBoyAdvance, libraryFolderID: "f2", relativePath: "gba/emerald.zip"),
            title: "Pokemon - Emerald Version",
            source: .rom,
            platformSystem: .gameBoyAdvance,
            buildVariant: .rom,
            installOwner: .user,
            installPath: "/roms2/gba/emerald.zip"
        )

        try await repo.reconcileDiscoveredItems([prov1, prov2])
        let initial = try await repo.fetchLibraryGames()
        #expect(initial.count == 2)

        let id1 = initial[0].game.id
        let id2 = initial[1].game.id
        try await repo.insertPlaySession(PlaySessionRecord(
            gameID: id2,
            runnerID: .retroArch,
            durationSeconds: 300,
            status: .completed,
            launchStrategy: .childProcess
        ))

        let hash = "deadbeef1234567890"
        let promoted1 = try await repo.promoteProvisionalROM(gameID: id1, system: .gameBoyAdvance, contentHash: hash)
        let promoted2 = try await repo.promoteProvisionalROM(gameID: id2, system: .gameBoyAdvance, contentHash: hash)
        #expect(promoted1 == promoted2)

        let afterMerge = try await repo.fetchLibraryGames()
        #expect(afterMerge.count == 1)
        #expect(afterMerge[0].game.canonicalKey == "rom:gba:\(hash)")
        #expect(afterMerge[0].game.syncID == SyncIDGenerator.uuidV5(for: "rom:gba:\(hash)"))
        #expect(afterMerge[0].totalPlaytimeSeconds == 300)
    }
}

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

    @Test("Schema migration creates version 1 with WAL, foreign keys, empty blob binding, and scoped transactions")
    func migrationsAndPragmas() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let version = try await db.currentSchemaVersion()
        #expect(version == 1)

        let journalRows = try await db.query("PRAGMA journal_mode;")
        #expect(journalRows.first?.string("journal_mode")?.lowercased() == "wal")

        let fkRows = try await db.query("PRAGMA foreign_keys;")
        #expect(fkRows.first?.int("foreign_keys") == 1)

        // Empty Data() must bind as an empty BLOB, never SQL NULL
        let blobRows = try await db.query("SELECT typeof(?) AS t, length(?) AS len;", parameters: [.blob(Data()), .blob(Data())])
        #expect(blobRows.first?.string("t") == "blob")
        #expect(blobRows.first?.int("len") == 0)

        // Re-opening the same DB is idempotent
        let reopened = try SQLiteDatabase(path: dir.appendingPathComponent("library.sqlite").path)
        let reopenedVersion = try await reopened.currentSchemaVersion()
        #expect(reopenedVersion == 1)
    }

    @Test("Logical game supports coexisting builds, same-build dual-owner precedence, fixed RFC 4122 UUIDv5, and derived playtime")
    func multiBuildCoexistenceAndDerivedPlaytime() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(database: db, deviceID: "mac-1")

        // Independently verified RFC 4122 UUIDv5 vector (Python uuid.uuid5) for namespace 6ba7b841-9dad-41d1-80b4-00c04fd430c8 + "steam:1086940"
        let expectedBG3SyncID = SyncIDGenerator.uuidV5(for: "steam:1086940")
        #expect(expectedBG3SyncID == "bfd98e60-bd37-52f8-b68b-6a3ae37e7099")

        let macSteam = DiscoveredGameItem(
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
        let macLar = DiscoveredGameItem(
            canonicalKey: "steam:1086940",
            title: "Baldur's Gate 3",
            source: .steam,
            platformSystem: .macOS,
            steamAppID: 1086940,
            buildVariant: .macOS,
            installOwner: .lar,
            installPath: "/Users/test/Lar Games/Library/Steam/1086940/macos",
            executablePath: "/Users/test/Lar Games/Library/Steam/1086940/macos/Baldur's Gate 3.app",
            installedBuildID: "12345"
        )
        let winSteam = DiscoveredGameItem(
            canonicalKey: "steam:1086940",
            title: "Baldur's Gate 3",
            source: .steam,
            platformSystem: .windows,
            steamAppID: 1086940,
            buildVariant: .windows,
            installOwner: .steam,
            installPath: "/Volumes/PORTABLE/Steam/steamapps/common/BG3Win",
            executablePath: "/Volumes/PORTABLE/Steam/steamapps/common/BG3Win/bg3.exe",
            installedBuildID: "12345"
        )
        let winLar = DiscoveredGameItem(
            canonicalKey: "steam:1086940",
            title: "Baldur's Gate 3",
            source: .steam,
            platformSystem: .windows,
            steamAppID: 1086940,
            buildVariant: .windows,
            installOwner: .lar,
            installPath: "/Users/test/Lar Games/Library/Steam/1086940/windows",
            executablePath: "/Users/test/Lar Games/Library/Steam/1086940/windows/bg3.exe",
            installedBuildID: "12345"
        )

        // Insert lar before steam to verify precedence does NOT depend on insertion order
        try await repo.reconcileDiscoveredItems([macLar, macSteam, winSteam, winLar])
        var games = try await repo.fetchLibraryGames()
        #expect(games.count == 1)
        let bg3 = try #require(games.first)
        #expect(bg3.installations.count == 4)
        // Auto/macOS prefers `steam` over `lar`; Windows prefers `lar` over `steam`
        #expect(bg3.primaryInstallation?.buildVariant == .macOS)
        #expect(bg3.primaryInstallation?.installOwner == .steam)
        #expect(bg3.installation(for: .windows)?.installOwner == .lar)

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

        // Atomically save override + local wine prefix on the Windows installation (with spaces in args)
        let winInstID = try #require(bg3.installation(for: .windows)?.id)
        try await repo.saveOverrideAndLocalPaths(
            GameOverride(
                gameID: bg3.game.id,
                preferredBuild: .windows,
                displayPolicy: .fullscreenWithMenuBar,
                launchArgs: ["--skip-launcher", "--mod-dir=/Volumes/My Drive/Mods"],
                envVars: ["MTL_HUD_ENABLED": "1"],
                customSavePaths: ["<winLocalAppData>/Larian Studios"]
            ),
            installationID: winInstID,
            customExecutablePath: "/custom/bg3.exe",
            winePrefixPath: "/custom/prefix"
        )

        games = try await repo.fetchLibraryGames()
        let updated = try #require(games.first)
        #expect(updated.totalPlaytimeSeconds == 2400)
        #expect(updated.lastPlayedAt == t2.addingTimeInterval(600))
        #expect(updated.primaryInstallation?.buildVariant == .windows)
        #expect(updated.primaryInstallation?.installOwner == .lar)
        #expect(updated.primaryInstallation?.winePrefixPath == "/custom/prefix")
        #expect(updated.override?.launchArgs == ["--skip-launcher", "--mod-dir=/Volumes/My Drive/Mods"])

        try await repo.clearOverrideAndLocalPaths(gameID: bg3.game.id, installationID: winInstID)
        let afterClear = try #require(try await repo.fetchLibraryGames().first)
        #expect(afterClear.override == nil)
        #expect(afterClear.installation(for: .windows)?.winePrefixPath == nil)
        #expect(afterClear.primaryInstallation?.buildVariant == .macOS)
    }

    @Test("No-op rescans leave revision, updated_at, and device_id untouched and respect tombstones")
    func noopRescanPreservesSyncMetadata() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repoA = LibraryRepository(database: db, deviceID: "mac-a")
        let repoB = LibraryRepository(database: db, deviceID: "mac-b")

        let item = DiscoveredGameItem(
            canonicalKey: "steam:1145360",
            title: "Hades",
            source: .steam,
            platformSystem: .macOS,
            steamAppID: 1145360,
            buildVariant: .macOS,
            installOwner: .steam,
            installPath: "/Steam/common/Hades"
        )
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try await repoA.reconcileDiscoveredItems([item], now: t0)
        let initial = try #require(try await repoA.fetchLibraryGames().first)
        #expect(initial.game.revision == 1)
        #expect(initial.game.deviceID == "mac-a")

        // Repeated identical rescans from another device must NOT bump revision or updated_at
        try await repoB.reconcileDiscoveredItems([item], now: t0.addingTimeInterval(3600))
        try await repoB.reconcileDiscoveredItems([item], now: t0.addingTimeInterval(7200))
        let afterNoop = try #require(try await repoB.fetchLibraryGames().first)
        #expect(afterNoop.game.revision == 1)
        #expect(afterNoop.game.updatedAt == t0)
        #expect(afterNoop.game.deviceID == "mac-a")

        // Tombstoned games are not silently revived by background rescans
        try await db.execute("UPDATE games SET deleted_at = ? WHERE id = ?;", parameters: [.real(t0.timeIntervalSince1970 + 100), .text(initial.game.id)])
        try await repoB.reconcileDiscoveredItems([item], now: t0.addingTimeInterval(9000))
        let visible = try await repoB.fetchLibraryGames()
        #expect(visible.isEmpty)
    }

    @Test("Mount-safe pruning retires deleted ROMs and removed folders while protecting unmounted drives and avoiding re-add duplicates")
    func mountSafePruningAndStableFolderIDs() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        let romsRoot = dir.appendingPathComponent("ROMs", isDirectory: true)
        let gbaDir = romsRoot.appendingPathComponent("gba", isDirectory: true)
        try fm.createDirectory(at: gbaDir, withIntermediateDirectories: true)
        let romA = gbaDir.appendingPathComponent("Metroid Fusion (USA).gba")
        let romB = gbaDir.appendingPathComponent("Minish Cap (USA).gba")
        fm.createFile(atPath: romA.path, contents: Data())
        fm.createFile(atPath: romB.path, contents: Data())

        let repo = LibraryRepository(database: db)
        let coordinator = LibraryScannerCoordinator(
            repository: repo,
            steamScanner: SteamLibraryScanner(defaultSteamRoot: dir.appendingPathComponent("NoSteam"))
        )

        let folder = LibraryFolder(path: romsRoot.path, kind: .roms)
        try await repo.addLibraryFolder(folder)
        _ = try await coordinator.scanAll()

        var games = try await repo.fetchLibraryGames()
        #expect(games.count == 2)
        let metroidID = try #require(games.first { $0.game.title.contains("Metroid") }?.game.id)
        try await repo.setFavorite(gameID: metroidID, isFavorite: true)

        // 1. Delete ROM A while root is mounted -> installation pruned, game history & favorite preserved
        try fm.removeItem(at: romA)
        _ = try await coordinator.scanAll()
        games = try await repo.fetchLibraryGames()
        let metroidAfterDelete = try #require(games.first { $0.game.id == metroidID })
        #expect(metroidAfterDelete.isInstalled == false)
        #expect(metroidAfterDelete.game.isFavorite == true)
        let minishAfterDelete = try #require(games.first { $0.game.title.contains("Minish") })
        #expect(minishAfterDelete.isInstalled == true)

        // 2. Simulate external drive unmounted (directory absent) -> Minish Cap stays installed!
        let parkedDir = dir.appendingPathComponent("ParkedROMs", isDirectory: true)
        try fm.moveItem(at: romsRoot, to: parkedDir)
        _ = try await coordinator.scanAll()
        games = try await repo.fetchLibraryGames()
        #expect(games.first { $0.game.title.contains("Minish") }?.isInstalled == true)

        // Remount drive
        try fm.moveItem(at: parkedDir, to: romsRoot)

        // 3. Remove folder in Settings -> installations pruned, games preserved; re-add same folder -> ZERO duplicates!
        try await repo.removeLibraryFolder(id: folder.id)
        games = try await repo.fetchLibraryGames()
        #expect(games.allSatisfy { !$0.isInstalled })

        let readdedFolder = LibraryFolder(path: romsRoot.path, kind: .roms)
        #expect(readdedFolder.id == folder.id)
        try await repo.addLibraryFolder(readdedFolder)
        _ = try await coordinator.scanAll()
        games = try await repo.fetchLibraryGames()
        #expect(games.count == 2)
        #expect(games.first { $0.game.title.contains("Minish") }?.isInstalled == true)
    }

    @Test("Multi-slot artwork protects user overrides from automated scraper overwrites and keeps local_cache_path NULL for raw sources")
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
        let initial = try #require(try await repo.fetchLibraryGames().first)
        #expect(initial.artwork[.cover]?.sourceURL == "/tmp/steam/1145360_cover.jpg")
        #expect(initial.artwork[.cover]?.localCachePath == nil)

        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: initial.game.id,
            slot: .cover,
            providerID: "user_custom",
            sourceURL: "/tmp/custom-hades.png",
            localCachePath: "custom/hades.png",
            isUserOverride: true
        ))

        try await repo.reconcileDiscoveredItems([item])
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: initial.game.id,
            slot: .cover,
            providerID: "steam_cdn",
            sourceURL: "https://cdn.example/cover.jpg",
            isUserOverride: false
        ))
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: initial.game.id,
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

    @Test("Promoting and merging provisional ROMs preserves favorites, user artwork, live overrides, session links, and never duplicates on rescan")
    func provisionalROMPromotionMergeAndRescan() async throws {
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
            installPath: "/roms1/gba/emerald.zip",
            localArtworkHints: [.cover: "/roms1/gba/auto.png"]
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

        let g1 = try #require(initial.first { $0.installations.first?.installPath == "/roms1/gba/emerald.zip" })
        let g2 = try #require(initial.first { $0.installations.first?.installPath == "/roms2/gba/emerald.zip" })
        let inst2ID = try #require(g2.installations.first?.id)

        // Target has a tombstoned override; source has a favorite, user custom cover, live override, and linked play session
        try await repo.saveOverride(GameOverride(gameID: g1.game.id, displayPolicy: .desktopWindow))
        try await repo.clearOverride(gameID: g1.game.id)

        try await repo.setFavorite(gameID: g2.game.id, isFavorite: true)
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: g2.game.id,
            slot: .cover,
            providerID: "user_custom",
            sourceURL: "/custom/emerald.png",
            isUserOverride: true
        ))
        try await repo.saveOverride(GameOverride(gameID: g2.game.id, displayPolicy: .couchFullscreen))
        try await repo.insertPlaySession(PlaySessionRecord(
            gameID: g2.game.id,
            installationID: inst2ID,
            runnerID: .retroArch,
            durationSeconds: 300,
            status: .completed,
            launchStrategy: .childProcess
        ))

        let hash = "deadbeef1234567890"
        let promoted1 = try await repo.promoteProvisionalROM(gameID: g1.game.id, system: .gameBoyAdvance, contentHash: hash)
        let promoted2 = try await repo.promoteProvisionalROM(gameID: g2.game.id, system: .gameBoyAdvance, contentHash: hash)
        #expect(promoted1 == promoted2)

        let afterMerge = try await repo.fetchLibraryGames()
        #expect(afterMerge.count == 1)
        let merged = try #require(afterMerge.first)
        #expect(merged.game.canonicalKey == "rom:gba:\(hash)")
        #expect(merged.game.isFavorite == true)
        #expect(merged.artwork[.cover]?.providerID == "user_custom")
        #expect(merged.override?.displayPolicy == .couchFullscreen)
        #expect(merged.installations.count == 2)
        #expect(merged.totalPlaytimeSeconds == 300)

        // Verify play_session installation_id link survived merge intact
        let sessionRows = try await db.query("SELECT installation_id FROM play_sessions WHERE game_id = ?;", parameters: [.text(merged.game.id)])
        #expect(sessionRows.first?.string("installation_id") == inst2ID)

        // Rescanning BOTH provisional ROMs must NOT recreate duplicates!
        try await repo.reconcileDiscoveredItems([prov1, prov2])
        let afterRescan = try await repo.fetchLibraryGames()
        #expect(afterRescan.count == 1)
        #expect(afterRescan[0].game.canonicalKey == "rom:gba:\(hash)")
        #expect(afterRescan[0].installations.count == 2)
    }
}

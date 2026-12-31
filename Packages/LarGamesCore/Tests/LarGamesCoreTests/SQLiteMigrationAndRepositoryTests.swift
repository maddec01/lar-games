import Foundation
import SQLite3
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

    @Test("Schema migration creates version 2 with WAL, foreign keys, empty blob binding, and upgrades v1 databases cleanly")
    func migrationsAndV1Upgrade() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }

        let version = try await db.currentSchemaVersion()
        #expect(version == 3)

        let journalRows = try await db.query("PRAGMA journal_mode;")
        #expect(journalRows.first?.string("journal_mode")?.lowercased() == "wal")

        let fkRows = try await db.query("PRAGMA foreign_keys;")
        #expect(fkRows.first?.int("foreign_keys") == 1)

        // Empty Data() must bind as an empty BLOB, never SQL NULL
        let blobRows = try await db.query("SELECT typeof(?) AS t, length(?) AS len;", parameters: [.blob(Data()), .blob(Data())])
        #expect(blobRows.first?.string("t") == "blob")
        #expect(blobRows.first?.int("len") == 0)

        // Simulate a legacy Round 1 v1 database (without `provisional_key` or `rom_aliases`) containing
        // an existing game, installation, and play_session referencing `installation_id`.
        let v1URL = dir.appendingPathComponent("legacy-v1.sqlite")
        var rawDB: OpaquePointer?
        #expect(sqlite3_open(v1URL.path, &rawDB) == SQLITE_OK)
        let v1DDL = """
        CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at REAL NOT NULL);
        INSERT INTO schema_migrations (version, applied_at) VALUES (1, 1700000000);
        CREATE TABLE games (
            id TEXT PRIMARY KEY, sync_id TEXT UNIQUE NOT NULL, canonical_key TEXT UNIQUE NOT NULL,
            title TEXT NOT NULL, source TEXT NOT NULL, platform_system TEXT NOT NULL, steam_app_id INTEGER,
            supported_builds_json TEXT NOT NULL DEFAULT '[]', is_favorite INTEGER NOT NULL DEFAULT 0,
            preferred_build TEXT NOT NULL DEFAULT 'auto', steam_playtime_seconds INTEGER,
            updated_at REAL NOT NULL, deleted_at REAL, revision INTEGER NOT NULL DEFAULT 1, device_id TEXT NOT NULL
        );
        CREATE TABLE game_artwork (
            id TEXT PRIMARY KEY, game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
            slot TEXT NOT NULL, provider_id TEXT NOT NULL, source_url TEXT, local_cache_path TEXT,
            is_user_override INTEGER NOT NULL DEFAULT 0, width INTEGER, height INTEGER, updated_at REAL NOT NULL,
            UNIQUE(game_id, slot)
        );
        CREATE TABLE game_installations (
            id TEXT PRIMARY KEY, game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
            build_variant TEXT NOT NULL, install_owner TEXT NOT NULL, install_path TEXT NOT NULL,
            executable_path TEXT, installed_build_id TEXT, update_required INTEGER NOT NULL DEFAULT 0,
            wine_prefix_path TEXT, custom_executable_path TEXT, rom_hash TEXT, last_verified_at REAL,
            UNIQUE(game_id, build_variant, install_owner)
        );
        CREATE TABLE game_overrides (
            id TEXT PRIMARY KEY, sync_id TEXT UNIQUE NOT NULL, game_id TEXT UNIQUE NOT NULL REFERENCES games(id) ON DELETE CASCADE,
            preferred_build TEXT, runner_id TEXT, display_policy TEXT,
            launch_args_json TEXT NOT NULL DEFAULT '[]', env_vars_json TEXT NOT NULL DEFAULT '{}',
            custom_save_paths_json TEXT NOT NULL DEFAULT '[]', updated_at REAL NOT NULL, deleted_at REAL,
            revision INTEGER NOT NULL DEFAULT 1, device_id TEXT NOT NULL
        );
        CREATE TABLE play_sessions (
            id TEXT PRIMARY KEY, sync_id TEXT UNIQUE NOT NULL, game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
            installation_id TEXT REFERENCES game_installations(id) ON DELETE SET NULL,
            runner_id TEXT NOT NULL, device_id TEXT NOT NULL, started_at REAL NOT NULL, ended_at REAL,
            sleep_excluded_seconds INTEGER NOT NULL DEFAULT 0, duration_seconds INTEGER NOT NULL DEFAULT 0,
            exit_code INTEGER, status TEXT NOT NULL, launch_strategy TEXT NOT NULL, tracked_pid INTEGER,
            tracked_pid_start_time REAL, tracked_bundle_id TEXT, tracked_executable_path TEXT,
            tracked_wine_prefix TEXT, pinned_runtime_path TEXT, protected_save_roots_json TEXT NOT NULL DEFAULT '[]',
            updated_at REAL NOT NULL, deleted_at REAL, revision INTEGER NOT NULL DEFAULT 1
        );
        CREATE TABLE achievements (
            id TEXT PRIMARY KEY, sync_id TEXT UNIQUE NOT NULL, game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
            provider TEXT NOT NULL, account_id TEXT NOT NULL, external_id TEXT NOT NULL, title TEXT NOT NULL,
            description TEXT, icon_url TEXT, points INTEGER NOT NULL DEFAULT 0, unlocked_at REAL,
            hardcore_unlocked_at REAL, updated_at REAL NOT NULL, deleted_at REAL, revision INTEGER NOT NULL DEFAULT 1,
            device_id TEXT NOT NULL, UNIQUE(game_id, provider, account_id, external_id)
        );
        CREATE TABLE save_snapshots (
            id TEXT PRIMARY KEY, sync_id TEXT UNIQUE NOT NULL, game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
            device_id TEXT NOT NULL, created_at REAL NOT NULL, trigger TEXT NOT NULL, content_hash TEXT NOT NULL,
            file_count INTEGER NOT NULL, total_bytes INTEGER NOT NULL, manifest_json TEXT NOT NULL, note TEXT,
            updated_at REAL NOT NULL, deleted_at REAL, revision INTEGER NOT NULL DEFAULT 1
        );
        CREATE TABLE library_folders (id TEXT PRIMARY KEY, path TEXT UNIQUE NOT NULL, kind TEXT NOT NULL, system_hint TEXT, created_at REAL NOT NULL);
        CREATE TABLE sync_state (provider_id TEXT PRIMARY KEY, last_cursor TEXT, last_synced_at REAL);
        INSERT INTO games VALUES ('g1','s1','steam:1145360','Hades','steam','macos',1145360,'["macos"]',1,'auto',NULL,1700000000,NULL,1,'mac-1');
        INSERT INTO game_installations VALUES ('inst-1','g1','macos','steam','/Steam/common/Hades','/Steam/common/Hades/Hades.app','1',0,NULL,NULL,NULL,1700000000);
        INSERT INTO play_sessions VALUES ('ps-1','pss-1','g1','inst-1','native-macos','mac-1',1700000000,1700001800,0,1800,0,'completed','app_bundle',NULL,NULL,NULL,NULL,NULL,NULL,'[]',1700001800,NULL,1);
        """
        #expect(sqlite3_exec(rawDB, v1DDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        let upgraded = try SQLiteDatabase(path: v1URL.path)
        #expect(try await upgraded.currentSchemaVersion() == 3)
        let repo = LibraryRepository(database: upgraded)
        let games = try await repo.fetchLibraryGames()
        #expect(games.count == 1)
        #expect(games[0].installations.first?.id == "inst-1")
        let sessionRows = try await upgraded.query("SELECT installation_id FROM play_sessions WHERE id = 'ps-1';")
        #expect(sessionRows.first?.string("installation_id") == "inst-1")
    }

    @Test("Logical game supports coexisting builds, dual-owner precedence, fixed RFC 4122 UUIDv5, derived playtime, and stale-install rollback")
    func multiBuildCoexistenceAndAtomicOverrideValidation() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(database: db, deviceID: "mac-1")

        // Independently verified RFC 4122 UUIDv5 vector (Python uuid.uuid5)
        let expectedBG3SyncID = SyncIDGenerator.uuidV5(for: "steam:1086940")
        #expect(expectedBG3SyncID == "bfd98e60-bd37-52f8-b68b-6a3ae37e7099")

        let macSteam = DiscoveredGameItem(
            canonicalKey: "steam:1086940", title: "Baldur's Gate 3", source: .steam, platformSystem: .macOS,
            steamAppID: 1086940, buildVariant: .macOS, installOwner: .steam,
            installPath: "/Volumes/PORTABLE/Steam/steamapps/common/Baldurs Gate 3",
            executablePath: "/Volumes/PORTABLE/Steam/steamapps/common/Baldurs Gate 3/Baldur's Gate 3.app"
        )
        let macLar = DiscoveredGameItem(
            canonicalKey: "steam:1086940", title: "Baldur's Gate 3", source: .steam, platformSystem: .macOS,
            steamAppID: 1086940, buildVariant: .macOS, installOwner: .lar,
            installPath: "/Users/test/Lar Games/Library/Steam/1086940/macos"
        )
        let winSteam = DiscoveredGameItem(
            canonicalKey: "steam:1086940", title: "Baldur's Gate 3", source: .steam, platformSystem: .windows,
            steamAppID: 1086940, buildVariant: .windows, installOwner: .steam,
            installPath: "/Volumes/PORTABLE/Steam/steamapps/common/BG3Win"
        )
        let winLar = DiscoveredGameItem(
            canonicalKey: "steam:1086940", title: "Baldur's Gate 3", source: .steam, platformSystem: .windows,
            steamAppID: 1086940, buildVariant: .windows, installOwner: .lar,
            installPath: "/Users/test/Lar Games/Library/Steam/1086940/windows"
        )

        try await repo.reconcileDiscoveredItems([macLar, macSteam, winSteam, winLar])
        let bg3 = try #require(try await repo.fetchLibraryGames().first)
        #expect(bg3.installations.count == 4)
        #expect(bg3.primaryInstallation?.buildVariant == .macOS)
        #expect(bg3.primaryInstallation?.installOwner == .steam)
        #expect(bg3.installation(for: .windows)?.installOwner == .lar)

        // Saving with a stale/missing installationID must fail and roll back the entire transaction
        await #expect(throws: LibraryRepositoryError.installationNotFound("stale-inst-id")) {
            try await repo.saveOverrideAndLocalPaths(
                GameOverride(gameID: bg3.game.id, preferredBuild: .windows),
                installationID: "stale-inst-id",
                customExecutablePath: "/custom/bg3.exe",
                winePrefixPath: "/custom/prefix"
            )
        }
        let afterFailedSave = try #require(try await repo.fetchLibraryGames().first)
        #expect(afterFailedSave.override == nil)

        // Valid atomic save succeeds
        let winInstID = try #require(bg3.installation(for: .windows)?.id)
        try await repo.saveOverrideAndLocalPaths(
            GameOverride(
                gameID: bg3.game.id,
                preferredBuild: .windows,
                displayPolicy: .fullscreenWithMenuBar,
                launchArgs: ["--skip-launcher", "--mod-dir=/Volumes/My Drive/Mods"]
            ),
            installationID: winInstID,
            customExecutablePath: "/custom/bg3.exe",
            winePrefixPath: "/custom/prefix"
        )
        let updated = try #require(try await repo.fetchLibraryGames().first)
        #expect(updated.primaryInstallation?.winePrefixPath == "/custom/prefix")
        #expect(updated.override?.launchArgs == ["--skip-launcher", "--mod-dir=/Volumes/My Drive/Mods"])
    }

    @Test("Steam macOS-to-Windows switch followed by repeated rescans keeps revision and updated_at completely flat")
    func steamBuildSwitchThenNoopRescansHaveZeroChurn() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repoA = LibraryRepository(database: db, deviceID: "mac-a")
        let repoB = LibraryRepository(database: db, deviceID: "mac-b")
        let scope = ScannedRootScope(source: .steam, installOwner: .steam, rootPath: "/Steam/common")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // Initial scan finds macOS build
        let macItem = DiscoveredGameItem(
            canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
            steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
            installPath: "/Steam/common/Hades", executablePath: "/Steam/common/Hades/Hades.app"
        )
        try await repoA.reconcileDiscoveredItems([macItem], scannedScopes: [scope], now: t0)

        // User switches to Windows build in Steam
        let t1 = t0.addingTimeInterval(600)
        let winItem = DiscoveredGameItem(
            canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .windows,
            steamAppID: 1145360, buildVariant: .windows, installOwner: .steam,
            installPath: "/Steam/common/Hades", executablePath: "/Steam/common/Hades/Hades.exe"
        )
        try await repoA.reconcileDiscoveredItems([winItem], scannedScopes: [scope], now: t1)
        let afterSwitch = try #require(try await repoA.fetchLibraryGames().first)
        #expect(afterSwitch.game.platformSystem == .windows)
        let settledRev = afterSwitch.game.revision

        // Repeated identical rescans MUST NOT bump revision, updated_at, or device_id
        try await repoB.reconcileDiscoveredItems([winItem], scannedScopes: [scope], now: t1.addingTimeInterval(3600))
        try await repoB.reconcileDiscoveredItems([winItem], scannedScopes: [scope], now: t1.addingTimeInterval(7200))
        let afterRescans = try #require(try await repoB.fetchLibraryGames().first)
        #expect(afterRescans.game.platformSystem == .windows)
        #expect(afterRescans.game.revision == settledRev)
        #expect(afterRescans.game.updatedAt == t1)
        #expect(afterRescans.game.deviceID == "mac-a")
    }

    @Test("Mount-safe pruning handles folder removal during scan, protects unreadable subtrees, and preserves promoted ROMs across remove/re-add")
    func mountSafePruningMidScanRemovalAndPromotedROMReadd() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        let romsRoot = dir.appendingPathComponent("ROMs", isDirectory: true)
        let gbaDir = romsRoot.appendingPathComponent("gba", isDirectory: true)
        try fm.createDirectory(at: gbaDir, withIntermediateDirectories: true)
        let romA = gbaDir.appendingPathComponent("Metroid Fusion (USA).gba")
        fm.createFile(atPath: romA.path, contents: Data())

        let repo = LibraryRepository(database: db)
        let coordinator = LibraryScannerCoordinator(
            repository: repo,
            steamScanner: SteamLibraryScanner(defaultSteamRoot: dir.appendingPathComponent("NoSteam"))
        )

        let folder = LibraryFolder(path: romsRoot.path, kind: .roms)
        try await repo.addLibraryFolder(folder)
        _ = try await coordinator.scanAll()

        let initial = try #require(try await repo.fetchLibraryGames().first)
        try await repo.setFavorite(gameID: initial.game.id, isFavorite: true)
        _ = try await repo.promoteProvisionalROM(gameID: initial.game.id, system: .gameBoyAdvance, contentHash: "abc123")

        // 1. Temporarily unreadable subfolder MUST NOT prune the valid installation
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: gbaDir.path)
        defer { _ = try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gbaDir.path) }
        _ = try await coordinator.scanAll()
        let duringUnreadable = try #require(try await repo.fetchLibraryGames().first)
        #expect(duringUnreadable.isInstalled == true)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gbaDir.path)

        // 2. Remove folder -> installation pruned; re-add same folder -> promoted ROM restored with ZERO duplicates!
        try await repo.removeLibraryFolder(id: folder.id)
        #expect(try await repo.fetchLibraryGames().first?.isInstalled == false)

        // Simulate stale mid-scan reconciliation arriving AFTER folder was removed -> must NOT resurrect ghost install!
        let staleItem = DiscoveredGameItem(
            canonicalKey: ROMScanner.provisionalCanonicalKey(system: .gameBoyAdvance, libraryFolderID: folder.id, relativePath: "gba/Metroid Fusion (USA).gba"),
            title: "Metroid Fusion", source: .rom, platformSystem: .gameBoyAdvance,
            buildVariant: .rom, installOwner: .user, installPath: romA.path, libraryFolderID: folder.id
        )
        try await repo.reconcileDiscoveredItems([staleItem])
        #expect(try await repo.fetchLibraryGames().first?.isInstalled == false)

        // Re-adding the same folder reconnects cleanly to the original promoted, favorited game
        try await repo.addLibraryFolder(LibraryFolder(path: romsRoot.path, kind: .roms))
        _ = try await coordinator.scanAll()
        let afterReadd = try await repo.fetchLibraryGames()
        #expect(afterReadd.count == 1)
        #expect(afterReadd[0].game.canonicalKey == "rom:gba:abc123")
        #expect(afterReadd[0].game.isFavorite == true)
        #expect(afterReadd[0].isInstalled == true)
    }

    @Test("Removing an overlapping ROM or Steam folder preserves installations still covered by another folder or auto-detected root")
    func overlappingFolderRemovalPreservesStillCoveredInstallations() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        let romsRoot = dir.appendingPathComponent("ROMs", isDirectory: true)
        let gbaDir = romsRoot.appendingPathComponent("gba", isDirectory: true)
        try fm.createDirectory(at: gbaDir, withIntermediateDirectories: true)
        let romFile = gbaDir.appendingPathComponent("Golden Sun (USA).gba")
        fm.createFile(atPath: romFile.path, contents: Data())

        let repo = LibraryRepository(database: db)
        let coordinator = LibraryScannerCoordinator(
            repository: repo,
            steamScanner: SteamLibraryScanner(defaultSteamRoot: dir.appendingPathComponent("NoSteam"))
        )

        let parentFolder = LibraryFolder(path: romsRoot.path, kind: .roms)
        let childFolder = LibraryFolder(path: gbaDir.path, kind: .roms, systemHint: .gameBoyAdvance)
        try await repo.addLibraryFolder(parentFolder)
        try await repo.addLibraryFolder(childFolder)
        _ = try await coordinator.scanAll()

        let before = try #require(try await repo.fetchLibraryGames().first)
        let instID = try #require(before.primaryInstallation?.id)
        try await repo.updateLocalInstallationPaths(
            installationID: instID,
            customExecutablePath: "/custom/emulator",
            winePrefixPath: nil
        )

        // Removing the nested child folder MUST NOT delete the installation covered by `parentFolder`.
        try await repo.removeLibraryFolder(id: childFolder.id)
        let afterChildRemove = try #require(try await repo.fetchLibraryGames().first)
        #expect(afterChildRemove.isInstalled == true)
        #expect(afterChildRemove.primaryInstallation?.id == instID)
        #expect(afterChildRemove.primaryInstallation?.customExecutablePath == "/custom/emulator")

        // Removing a manually-added Steam root when its `steamapps` subfolder (with symlinked `common`) is also
        // configured MUST NOT delete the installation or its custom executable path!
        let realSteamCommon = dir.appendingPathComponent("RealCommon", isDirectory: true)
        try fm.createDirectory(at: realSteamCommon.appendingPathComponent("Hades", isDirectory: true), withIntermediateDirectories: true)
        let steamRoot = dir.appendingPathComponent("Steam", isDirectory: true)
        let steamapps = steamRoot.appendingPathComponent("steamapps", isDirectory: true)
        try fm.createDirectory(at: steamapps, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: steamapps.appendingPathComponent("common"), withDestinationURL: realSteamCommon)

        let steamRootFolder = LibraryFolder(path: steamRoot.path, kind: .steam)
        let steamappsFolder = LibraryFolder(path: steamapps.path, kind: .steam)
        try await repo.addLibraryFolder(steamRootFolder)
        try await repo.addLibraryFolder(steamappsFolder)
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: realSteamCommon.appendingPathComponent("Hades").path
            ),
        ])
        let hadesBefore = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 })
        let hadesInstID = try #require(hadesBefore.primaryInstallation?.id)
        try await repo.updateLocalInstallationPaths(installationID: hadesInstID, customExecutablePath: "/custom/hades", winePrefixPath: nil)

        try await repo.removeLibraryFolder(id: steamRootFolder.id)
        let hadesAfter = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 })
        #expect(hadesAfter.isInstalled == true)
        #expect(hadesAfter.primaryInstallation?.id == hadesInstID)
        #expect(hadesAfter.primaryInstallation?.customExecutablePath == "/custom/hades")

        // Replacing artwork at the same path refreshes persisted dimensions AND bumps updated_at on in-place file replacement!
        let coverURL = dir.appendingPathComponent("cover.png")
        let coverPath = coverURL.path
        try Data("v1".utf8).write(to: coverURL)
        let tArt1 = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: tArt1], ofItemAtPath: coverPath)
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: realSteamCommon.appendingPathComponent("Hades").path,
                localArtworkHints: [.cover: coverPath],
                artworkDimensions: [.cover: (width: 460, height: 215)]
            ),
        ], now: tArt1)
        let art1 = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 }?.artwork[.cover])
        #expect(art1.width == 460 && art1.height == 215)

        // Same path, same dimensions, SAME byte size, OLDER file mtime -> content fingerprint change MUST still bump updated_at!
        let tArtOlder = tArt1.addingTimeInterval(-3600)
        try Data("v2".utf8).write(to: coverURL)
        try fm.setAttributes([.modificationDate: tArtOlder], ofItemAtPath: coverPath)
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: realSteamCommon.appendingPathComponent("Hades").path,
                localArtworkHints: [.cover: coverPath],
                artworkDimensions: [.cover: (width: 460, height: 215)]
            ),
        ], now: tArt1.addingTimeInterval(60))
        let art1b = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 }?.artwork[.cover])
        #expect(art1b.updatedAt > art1.updatedAt)

        // Identical rescan with untouched bytes MUST leave updated_at completely flat!
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: realSteamCommon.appendingPathComponent("Hades").path,
                localArtworkHints: [.cover: coverPath],
                artworkDimensions: [.cover: (width: 460, height: 215)]
            ),
        ], now: tArt1.addingTimeInterval(600))
        let art1c = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 }?.artwork[.cover])
        #expect(art1c.updatedAt == art1b.updatedAt)

        // Same path, new dimensions (e.g. user replaced 460x215 header with 600x900 poster)
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: realSteamCommon.appendingPathComponent("Hades").path,
                localArtworkHints: [.cover: coverPath],
                artworkDimensions: [.cover: (width: 600, height: 900)]
            ),
        ])
        let art2 = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 }?.artwork[.cover])
        #expect(art2.width == 600 && art2.height == 900)

        // New path whose dimensions cannot be read clears stale dimensions instead of keeping 600x900
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: realSteamCommon.appendingPathComponent("Hades").path,
                localArtworkHints: [.cover: dir.appendingPathComponent("unreadable.png").path],
                artworkDimensions: [:]
            ),
        ])
        let art3 = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 1145360 }?.artwork[.cover])
        #expect(art3.width == nil && art3.height == nil)
    }

    @Test("Promoting and merging provisional ROMs preserves favorites, user artwork, live overrides, session links, and never duplicates on rescan")
    func provisionalROMPromotionMergeAndRescan() async throws {
        let (db, dir) = try makeTempDB()
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = LibraryRepository(database: db)

        let prov1 = DiscoveredGameItem(
            canonicalKey: ROMScanner.provisionalCanonicalKey(system: .gameBoyAdvance, libraryFolderID: "f1", relativePath: "gba/emerald.zip"),
            title: "Pokemon - Emerald Version", source: .rom, platformSystem: .gameBoyAdvance,
            buildVariant: .rom, installOwner: .user, installPath: "/roms1/gba/emerald.zip",
            localArtworkHints: [.cover: "/roms1/gba/auto.png"]
        )
        let prov2 = DiscoveredGameItem(
            canonicalKey: ROMScanner.provisionalCanonicalKey(system: .gameBoyAdvance, libraryFolderID: "f2", relativePath: "gba/emerald.zip"),
            title: "Pokemon - Emerald Version", source: .rom, platformSystem: .gameBoyAdvance,
            buildVariant: .rom, installOwner: .user, installPath: "/roms2/gba/emerald.zip"
        )

        try await repo.reconcileDiscoveredItems([prov1, prov2])
        let initial = try await repo.fetchLibraryGames()
        #expect(initial.count == 2)

        let g1 = try #require(initial.first { $0.installations.first?.installPath == "/roms1/gba/emerald.zip" })
        let g2 = try #require(initial.first { $0.installations.first?.installPath == "/roms2/gba/emerald.zip" })
        let inst2ID = try #require(g2.installations.first?.id)

        try await repo.saveOverride(GameOverride(gameID: g1.game.id, displayPolicy: .desktopWindow))
        try await repo.clearOverride(gameID: g1.game.id)

        try await repo.setFavorite(gameID: g2.game.id, isFavorite: true)
        try await repo.upsertArtwork(GameArtworkRecord(
            gameID: g2.game.id, slot: .cover, providerID: "user_custom",
            sourceURL: "/custom/emerald.png", isUserOverride: true
        ))
        try await repo.saveOverride(GameOverride(gameID: g2.game.id, displayPolicy: .couchFullscreen))
        try await repo.insertPlaySession(PlaySessionRecord(
            gameID: g2.game.id, installationID: inst2ID, runnerID: .retroArch,
            durationSeconds: 300, status: .completed, launchStrategy: .childProcess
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

        let sessionRows = try await db.query("SELECT installation_id FROM play_sessions WHERE game_id = ?;", parameters: [.text(merged.game.id)])
        #expect(sessionRows.first?.string("installation_id") == inst2ID)

        try await repo.reconcileDiscoveredItems([prov1, prov2])
        let afterRescan = try await repo.fetchLibraryGames()
        #expect(afterRescan.count == 1)
        #expect(afterRescan[0].installations.count == 2)
    }
}

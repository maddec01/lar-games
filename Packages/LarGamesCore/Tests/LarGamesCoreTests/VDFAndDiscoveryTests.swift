import Foundation
import Testing
@testable import LarGamesCore

@Suite("VDF parsing and read-only library discovery")
struct VDFAndDiscoveryTests {
    @Test("VDFParser parses nested KeyValues, comments, escaped quotes, and rejects malformed input")
    func vdfParsing() throws {
        let sample = """
        // Valve library folders
        "libraryfolders"
        {
            "0"
            {
                "path"      "/Volumes/PORTABLE/Steam"
                "label"     "My \\"Main\\" Drive"
            }
        }
        """
        let parsed = try VDFParser.parse(sample)
        let folders = try #require(parsed["libraryfolders"])
        #expect(folders["0"]?["path"]?.stringValue == "/Volumes/PORTABLE/Steam")
        #expect(folders["0"]?["label"]?.stringValue == #"My "Main" Drive"#)

        #expect(throws: VDFParserError.unterminatedString) {
            _ = try VDFParser.parse(#""key" "unterminated"#)
        }
        #expect(throws: VDFParserError.unexpectedEndOfInput) {
            _ = try VDFParser.parse(#""root" { "a" "b""#)
        }
    }

    @Test("SteamLibraryScanner reaches depth-3 Unreal exes, handles dotted macOS subdirs, skips Proton, and protects truncated manifests from pruning")
    func steamScannerClassificationAndTruncatedManifestProtection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-steam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
        let common = steamapps.appendingPathComponent("common", isDirectory: true)
        try fm.createDirectory(at: common, withIntermediateDirectories: true)

        // 1. Native macOS title nested inside a dotted directory ("Game 1.2/")
        let hadesDir = common.appendingPathComponent("Hades", isDirectory: true)
        try fm.createDirectory(at: hadesDir.appendingPathComponent("Game 1.2/Hades.app", isDirectory: true), withIntermediateDirectories: true)
        try """
        "AppState"
        {
            "appid" "1145360"
            "name" "Hades"
            "StateFlags" "4"
            "installdir" "Hades"
            "buildid" "10929685"
            "TargetBuildID" "10929685"
        }
        """.write(to: steamapps.appendingPathComponent("appmanifest_1145360.acf"), atomically: true, encoding: .utf8)

        // 2. Windows Unreal Engine title with depth-3 *-Win64-Shipping.exe + pending update
        let unrealDir = common.appendingPathComponent("StarGame", isDirectory: true)
        let win64Dir = unrealDir.appendingPathComponent("StarGame/Binaries/Win64", isDirectory: true)
        try fm.createDirectory(at: win64Dir, withIntermediateDirectories: true)
        fm.createFile(atPath: win64Dir.appendingPathComponent("StarGame-Win64-Shipping.exe").path, contents: Data())
        let unrealManifest = steamapps.appendingPathComponent("appmanifest_22380.acf")
        try """
        "AppState"
        {
            "appid" "22380"
            "name" "Star Game"
            "StateFlags" "6"
            "installdir" "StarGame"
            "buildid" "1510068"
        }
        """.write(to: unrealManifest, atomically: true, encoding: .utf8)

        // 3. Proton tool skipped by name prefix
        try fm.createDirectory(at: common.appendingPathComponent("Proton 9.0", isDirectory: true), withIntermediateDirectories: true)
        try """
        "AppState"
        {
            "appid" "2805730"
            "name" "Proton 9.0 (Beta)"
            "StateFlags" "4"
            "installdir" "Proton 9.0"
        }
        """.write(to: steamapps.appendingPathComponent("appmanifest_2805730.acf"), atomically: true, encoding: .utf8)

        let scanner = SteamLibraryScanner(defaultSteamRoot: root)
        let batch = scanner.scanWithRoots()
        #expect(batch.items.count == 2)
        #expect(batch.items.first { $0.steamAppID == 1145360 }?.executablePath?.hasSuffix("Hades.app") == true)
        #expect(batch.items.first { $0.steamAppID == 22380 }?.executablePath?.hasSuffix("StarGame-Win64-Shipping.exe") == true)

        // Save a custom Wine prefix on 22380, then simulate a transiently truncated manifest during Steam write.
        // Pruning MUST NOT delete 22380's installation or lose its custom Wine prefix!
        let db = try SQLiteDatabase(path: root.appendingPathComponent("lib.sqlite").path)
        let repo = LibraryRepository(database: db)
        try await repo.reconcileDiscoveredItems(batch.items, scannedScopes: batch.scannedScopes)
        let starGame = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 22380 })
        let starInstID = try #require(starGame.primaryInstallation?.id)
        try await repo.updateLocalInstallationPaths(installationID: starInstID, customExecutablePath: nil, winePrefixPath: "/custom/star-prefix")

        try #""AppState" { "appid" "22380""#.write(to: unrealManifest, atomically: true, encoding: .utf8)
        let truncatedBatch = scanner.scanWithRoots()
        #expect(truncatedBatch.scannedScopes.first?.excludedSteamAppIDs.contains(22380) == true)
        try await repo.reconcileDiscoveredItems(truncatedBatch.items, scannedScopes: truncatedBatch.scannedScopes)

        let survived = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 22380 })
        #expect(survived.primaryInstallation?.winePrefixPath == "/custom/star-prefix")

        // Restore manifest, then temporarily remove the Windows .exe (simulating mid-update / unresolved build).
        // Reconciliation MUST preserve the Windows installation, its custom Wine prefix, platformSystem, and revision!
        try """
        "AppState"
        {
            "appid" "22380"
            "name" "Star Game"
            "StateFlags" "6"
            "installdir" "StarGame"
            "buildid" "1510068"
        }
        """.write(to: unrealManifest, atomically: true, encoding: .utf8)
        let revBeforeUnresolved = survived.game.revision
        let exeURL = win64Dir.appendingPathComponent("StarGame-Win64-Shipping.exe")
        try fm.removeItem(at: exeURL)

        let unresolvedBatch = scanner.scanWithRoots()
        #expect(unresolvedBatch.items.first { $0.steamAppID == 22380 }?.isBuildResolved == false)
        try await repo.reconcileDiscoveredItems(unresolvedBatch.items, scannedScopes: unresolvedBatch.scannedScopes)

        let afterUnresolved = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 22380 })
        #expect(afterUnresolved.game.platformSystem == .windows)
        #expect(afterUnresolved.game.revision == revBeforeUnresolved)
        #expect(afterUnresolved.installations.count == 1)
        #expect(afterUnresolved.primaryInstallation?.buildVariant == .windows)
        #expect(afterUnresolved.primaryInstallation?.winePrefixPath == "/custom/star-prefix")

        // When Library A has an unresolved manifest and Library B has a resolved Windows copy for the same AppID:
        // 1. If Library B is removed mid-scan before reconciliation, Library A's existing Windows install & prefix MUST survive!
        // 2. When Library B stays active, Library B's resolved copy wins deduplication cleanly.
        // 3. An unresolved duplicate at a different path NEVER overwrites Library A's build_id or update_required!
        // 4. A symlink alias named `Library Alias -> libB/steamapps` discovers games identically to removal normalization.
        let libB = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-steam-b-\(UUID().uuidString)", isDirectory: true)
        let libBAlias = FileManager.default.temporaryDirectory
            .appendingPathComponent("Library Alias-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fm.removeItem(at: libB)
            try? fm.removeItem(at: libBAlias)
        }
        let libBSteamapps = libB.appendingPathComponent("steamapps", isDirectory: true)
        let libBExeDir = libBSteamapps.appendingPathComponent("common/StarGame/StarGame/Binaries/Win64", isDirectory: true)
        try fm.createDirectory(at: libBExeDir, withIntermediateDirectories: true)
        fm.createFile(atPath: libBExeDir.appendingPathComponent("StarGame-Win64-Shipping.exe").path, contents: Data())
        try """
        "AppState"
        {
            "appid" "22380"
            "name" "Star Game"
            "StateFlags" "4"
            "installdir" "StarGame"
            "buildid" "1510068"
        }
        """.write(to: libBSteamapps.appendingPathComponent("appmanifest_22380.acf"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: libBAlias, withDestinationURL: libBSteamapps)

        // Verify symlink alias pointing directly to `steamapps` discovers StarGame identically
        let aliasScanner = SteamLibraryScanner(defaultSteamRoot: root.appendingPathComponent("NoSteam"))
        let aliasItems = aliasScanner.scan(extraRoots: [libBAlias])
        #expect(aliasItems.contains { $0.steamAppID == 22380 && $0.isBuildResolved })

        // Mid-scan removal race: Library B was configured during scan, then removed BEFORE reconcile
        let libBFolder = LibraryFolder(path: libB.path, kind: .steam)
        try await repo.addLibraryFolder(libBFolder)
        let raceBatch = scanner.scanWithRoots(extraFolders: [(url: libB, folderID: libBFolder.id)])
        try await repo.removeLibraryFolder(id: libBFolder.id)
        try await repo.reconcileDiscoveredItems(raceBatch.items, scannedScopes: raceBatch.scannedScopes)
        let afterMidScanRemove = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 22380 })
        #expect(afterMidScanRemove.primaryInstallation?.winePrefixPath == "/custom/star-prefix")
        #expect(afterMidScanRemove.primaryInstallation?.installPath.contains(root.lastPathComponent) == true)

        // Unresolved duplicate at a different path must NOT overwrite Library A's build_id or update_required
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:22380", title: "Star Game", source: .steam, platformSystem: .macOS,
                steamAppID: 22380, buildVariant: .macOS, installOwner: .steam,
                installPath: "/OtherLib/StarGame", installedBuildID: "999999", updateRequired: false, isBuildResolved: false
            ),
        ])
        let afterOtherUnresolved = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 22380 })
        #expect(afterOtherUnresolved.primaryInstallation?.installedBuildID == "1510068")
        #expect(afterOtherUnresolved.primaryInstallation?.updateRequired == true)

        // Normal multi-library scan: resolved Library B wins over unresolved Library A
        let resolvedItems = scanner.scan(extraRoots: [libB])
        let winningStar = try #require(resolvedItems.first { $0.steamAppID == 22380 })
        #expect(winningStar.isBuildResolved == true)
        #expect(winningStar.executablePath?.hasSuffix("StarGame-Win64-Shipping.exe") == true)
        #expect(winningStar.installPath.contains(libB.lastPathComponent))

        // Coexisting macOS + Windows builds in separate libraries: if the Windows manifest is truncated
        // while the macOS library is resolved, the Windows installation & custom Wine prefix MUST survive!
        let macLibC = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-steam-c-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: macLibC) }
        let macCSteamapps = macLibC.appendingPathComponent("steamapps", isDirectory: true)
        try fm.createDirectory(at: macCSteamapps.appendingPathComponent("common/StarGame/StarGame.app", isDirectory: true), withIntermediateDirectories: true)
        try """
        "AppState"
        {
            "appid" "22380"
            "name" "Star Game"
            "StateFlags" "4"
            "installdir" "StarGame"
            "buildid" "1510068"
        }
        """.write(to: macCSteamapps.appendingPathComponent("appmanifest_22380.acf"), atomically: true, encoding: .utf8)
        try #""AppState" { "appid" "22380""#.write(to: unrealManifest, atomically: true, encoding: .utf8)
        let coexistBatch = scanner.scanWithRoots(extraRoots: [macLibC])
        try await repo.reconcileDiscoveredItems(coexistBatch.items, scannedScopes: coexistBatch.scannedScopes)
        let coexistGame = try #require(try await repo.fetchLibraryGames().first { $0.game.steamAppID == 22380 })
        let survivingWin = try #require(coexistGame.installations.first { $0.buildVariant == .windows })
        #expect(survivingWin.winePrefixPath == "/custom/star-prefix")
        #expect(coexistGame.installations.contains { $0.buildVariant == .macOS })
    }

    @Test("ROMScanner ignores README.md, suppresses cue/m3u/gdi tracks (including sibling dirs), resolves symlinked roots, and scopes provisional keys")
    func romScannerDescriptorsGdiSiblingDirsAndSymlinks() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-roms-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let fm = FileManager.default

        let realRoot1 = base.appendingPathComponent("real-roms-1", isDirectory: true)
        let symlinkRoot1 = base.appendingPathComponent("symlink-roms-1", isDirectory: true)
        let root2 = base.appendingPathComponent("roms-2", isDirectory: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("gc", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("psx/descriptors", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("psx/tracks", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("dreamcast", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("genesis", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("snes", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: root2.appendingPathComponent("gc", isDirectory: true), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkRoot1, withDestinationURL: realRoot1)

        // README.md ignored everywhere; real .md ROM in genesis/ imported
        try "# Docs".write(to: realRoot1.appendingPathComponent("snes/README.md"), atomically: true, encoding: .utf8)
        try "# Docs".write(to: realRoot1.appendingPathComponent("genesis/README.md"), atomically: true, encoding: .utf8)
        fm.createFile(atPath: realRoot1.appendingPathComponent("genesis/Sonic The Hedgehog (USA).md").path, contents: Data())
        fm.createFile(atPath: realRoot1.appendingPathComponent("genesis/Streets of Rage 2 (USA).bin").path, contents: Data())

        // Sibling-directory CUE reference (`../tracks/Disc Track.bin`) suppressed cleanly!
        try #"FILE "../tracks/Metal Gear Solid (USA) (Track 1).bin" BINARY"#.write(
            to: realRoot1.appendingPathComponent("psx/descriptors/Metal Gear Solid (USA).cue"),
            atomically: true,
            encoding: .utf8
        )
        fm.createFile(atPath: realRoot1.appendingPathComponent("psx/tracks/Metal Gear Solid (USA) (Track 1).bin").path, contents: Data())

        // Windows-1252 CUE referencing byte 0x80 (`€`) MUST decode as CP1252 (not Latin-1 control char) and suppress the track!
        let cp1252Cue = #"FILE "Track € (Disc 1).bin" BINARY"#
        try cp1252Cue.data(using: .windowsCP1252)!.write(
            to: realRoot1.appendingPathComponent("psx/descriptors/Euro Racer.cue")
        )
        fm.createFile(atPath: realRoot1.appendingPathComponent("psx/descriptors/Track € (Disc 1).bin").path, contents: Data())

        // Dreamcast .gdi suppresses referenced track01.bin / track03.bin
        try """
        3
        1 0 4 2352 track01.bin 0
        2 450 0 2352 track02.raw 0
        3 45000 4 2352 "track03.bin" 0
        """.write(to: realRoot1.appendingPathComponent("dreamcast/Sonic Adventure (USA).gdi"), atomically: true, encoding: .utf8)
        fm.createFile(atPath: realRoot1.appendingPathComponent("dreamcast/track01.bin").path, contents: Data())
        fm.createFile(atPath: realRoot1.appendingPathComponent("dreamcast/track03.bin").path, contents: Data())

        // Same GameCube ROM across two folders produces distinct provisional keys
        fm.createFile(atPath: realRoot1.appendingPathComponent("gc/Legend of Zelda, The - The Wind Waker (USA).rvz").path, contents: Data())
        fm.createFile(atPath: root2.appendingPathComponent("gc/Legend of Zelda, The - The Wind Waker (USA).rvz").path, contents: Data())

        let items = ROMScanner().scan(folders: [
            LibraryFolder(path: symlinkRoot1.path, kind: .roms),
            LibraryFolder(path: root2.path, kind: .roms),
        ])

        // Expected: 2x Zelda (GC), 2x PSX (MGS, Euro Racer), 1x Sonic Adventure (DC), 2x Genesis = 7
        #expect(items.count == 7)
        #expect(!items.contains { $0.title.uppercased() == "README" })
        #expect(items.filter { $0.platformSystem == .dreamcast }.map(\.title) == ["Sonic Adventure"])
        #expect(items.filter { $0.platformSystem == .psx }.map(\.title).sorted() == ["Euro Racer", "Metal Gear Solid"])
        let zeldas = items.filter { $0.platformSystem == .gameCube }
        #expect(zeldas.count == 2)
        #expect(zeldas[0].canonicalKey != zeldas[1].canonicalKey)
    }

    @Test("ROMScanner recognizes expanded Apple Silicon consoles including Switch 2, Wii U, PS2, PS3, Vita, Xbox, and retro add-ons")
    func testROMScannerExpandedConsoles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("lar-expanded-roms-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let fixtures: [(subdir: String, filename: String, expected: PlatformSystem)] = [
            ("switch", "Mario Odyssey.nsp", .nintendoSwitch),
            ("switch2", "Mario Kart World.nsp", .nintendoSwitch2),
            ("wiiu", "Xenoblade X.wua", .wiiU),
            ("ps2", "Shadow of the Colossus.chd", .ps2),
            ("ps3", "Demon's Souls.iso", .ps3),
            ("psvita", "Persona 4 Golden.vpk", .psVita),
            ("xbox", "Halo Combat Evolved.xiso", .xbox),
            ("segacd", "Sonic CD.chd", .segaCD),
            ("sega32x", "Knuckles Chaotix.32x", .sega32X),
            ("atari7800", "Food Fight.a78", .atari7800),
            ("atarilynx", "California Games.lnx", .atariLynx),
            ("wonderswan", "Gunpey.wsc", .wonderSwan),
            ("virtualboy", "Wario Land.vb", .virtualBoy),
        ]

        for f in fixtures {
            let dir = root.appendingPathComponent(f.subdir, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            fm.createFile(atPath: dir.appendingPathComponent(f.filename).path, contents: Data())
        }

        let items = ROMScanner().scan(folders: [LibraryFolder(path: root.path, kind: .roms)])
        #expect(items.count == fixtures.count)
        for f in fixtures {
            #expect(
                items.contains { $0.platformSystem == f.expected },
                "Expected ROMScanner to detect \(f.expected.rawValue) for \(f.subdir)/\(f.filename)"
            )
        }
    }
}

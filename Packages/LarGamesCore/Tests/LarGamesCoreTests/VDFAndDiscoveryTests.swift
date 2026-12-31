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

    @Test("SteamLibraryScanner classifies builds, reaches depth-3 Unreal executables, handles dotted macOS subdirs, and skips Proton/redists")
    func steamScannerClassification() throws {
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
        try fm.createDirectory(at: unrealDir.appendingPathComponent("Redists", isDirectory: true), withIntermediateDirectories: true)
        fm.createFile(atPath: unrealDir.appendingPathComponent("Redists/vcredist_x64.exe").path, contents: Data())
        fm.createFile(atPath: unrealDir.appendingPathComponent("StarGameLauncher.exe").path, contents: Data())
        fm.createFile(atPath: win64Dir.appendingPathComponent("StarGame-Win64-Shipping.exe").path, contents: Data())
        try """
        "AppState"
        {
            "appid" "22380"
            "name" "Star Game"
            "StateFlags" "6"
            "installdir" "StarGame"
            "buildid" "1510068"
            "TargetBuildID" "1510068"
        }
        """.write(to: steamapps.appendingPathComponent("appmanifest_22380.acf"), atomically: true, encoding: .utf8)

        // 3. Proton tool (by name prefix) and redistributable (by AppID) should both be skipped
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

        try fm.createDirectory(at: common.appendingPathComponent("Steamworks Shared", isDirectory: true), withIntermediateDirectories: true)
        try """
        "AppState"
        {
            "appid" "228980"
            "name" "Steamworks Common Redistributables"
            "StateFlags" "4"
            "installdir" "Steamworks Shared"
        }
        """.write(to: steamapps.appendingPathComponent("appmanifest_228980.acf"), atomically: true, encoding: .utf8)

        let scanner = SteamLibraryScanner(defaultSteamRoot: root)
        let batch = scanner.scanWithRoots()
        #expect(batch.items.count == 2)
        #expect(batch.scannedScopes.count == 1)

        let hades = try #require(batch.items.first { $0.steamAppID == 1145360 })
        #expect(hades.buildVariant == .macOS)
        #expect(hades.executablePath?.hasSuffix("Hades.app") == true)
        #expect(hades.updateRequired == false)

        let unreal = try #require(batch.items.first { $0.steamAppID == 22380 })
        #expect(unreal.buildVariant == .windows)
        #expect(unreal.executablePath?.hasSuffix("StarGame-Win64-Shipping.exe") == true)
        #expect(unreal.updateRequired == true)
    }

    @Test("ROMScanner ignores README.md, suppresses only cue/m3u-referenced tracks, resolves symlinked roots, and scopes provisional keys")
    func romScannerNormalizationDescriptorsAndSymlinks() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-roms-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let fm = FileManager.default

        let realRoot1 = base.appendingPathComponent("real-roms-1", isDirectory: true)
        let symlinkRoot1 = base.appendingPathComponent("symlink-roms-1", isDirectory: true)
        let root2 = base.appendingPathComponent("roms-2", isDirectory: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("gc", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("psx", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("genesis", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: realRoot1.appendingPathComponent("snes", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: root2.appendingPathComponent("gc", isDirectory: true), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkRoot1, withDestinationURL: realRoot1)

        // README.md inside snes/ AND genesis/ must never be imported; real .md ROM inside genesis/ IS imported
        try "# Docs".write(to: realRoot1.appendingPathComponent("snes/README.md"), atomically: true, encoding: .utf8)
        try "# Docs".write(to: realRoot1.appendingPathComponent("genesis/README.md"), atomically: true, encoding: .utf8)
        fm.createFile(atPath: realRoot1.appendingPathComponent("genesis/Sonic The Hedgehog (USA).md").path, contents: Data())

        // Mixed Genesis folder: Sega CD .cue references ONLY its own track .bin; unrelated Genesis .bin MUST remain visible!
        try """
        FILE "Sonic CD (USA) (Track 1).bin" BINARY
          TRACK 01 MODE1/2352
        """.write(to: realRoot1.appendingPathComponent("genesis/Sonic CD (USA).cue"), atomically: true, encoding: .utf8)
        fm.createFile(atPath: realRoot1.appendingPathComponent("genesis/Sonic CD (USA) (Track 1).bin").path, contents: Data())
        fm.createFile(atPath: realRoot1.appendingPathComponent("genesis/Streets of Rage 2 (USA).bin").path, contents: Data())

        // Multi-disc PSX .m3u referencing two .cue sheets (each referencing a .bin) -> should yield ONLY 1 entry (the .m3u)
        try """
        Final Fantasy VII (USA) (Disc 1).cue
        Final Fantasy VII (USA) (Disc 2).cue
        """.write(to: realRoot1.appendingPathComponent("psx/Final Fantasy VII (USA).m3u"), atomically: true, encoding: .utf8)
        try #"FILE "Final Fantasy VII (USA) (Disc 1).bin" BINARY"#.write(
            to: realRoot1.appendingPathComponent("psx/Final Fantasy VII (USA) (Disc 1).cue"),
            atomically: true,
            encoding: .utf8
        )
        try #"FILE "Final Fantasy VII (USA) (Disc 2).bin" BINARY"#.write(
            to: realRoot1.appendingPathComponent("psx/Final Fantasy VII (USA) (Disc 2).cue"),
            atomically: true,
            encoding: .utf8
        )
        fm.createFile(atPath: realRoot1.appendingPathComponent("psx/Final Fantasy VII (USA) (Disc 1).bin").path, contents: Data())
        fm.createFile(atPath: realRoot1.appendingPathComponent("psx/Final Fantasy VII (USA) (Disc 2).bin").path, contents: Data())

        // Same GameCube ROM across two folders produces distinct provisional keys
        fm.createFile(atPath: realRoot1.appendingPathComponent("gc/Legend of Zelda, The - The Wind Waker (USA).rvz").path, contents: Data())
        fm.createFile(atPath: root2.appendingPathComponent("gc/Legend of Zelda, The - The Wind Waker (USA).rvz").path, contents: Data())

        let folder1 = LibraryFolder(path: symlinkRoot1.path, kind: .roms)
        let folder2 = LibraryFolder(path: root2.path, kind: .roms)

        let items = ROMScanner().scan(folders: [folder1, folder2])

        // Expected: 2x Zelda (GC), 1x FF7 (.m3u PSX), 3x Genesis (Sonic .md, Sonic CD .cue, Streets of Rage 2 .bin) = 6 total
        #expect(items.count == 6)
        #expect(!items.contains { $0.title.uppercased() == "README" })

        let genesisTitles = Set(items.filter { $0.platformSystem == .genesis }.map(\.title))
        #expect(genesisTitles == ["Sonic The Hedgehog", "Sonic CD", "Streets of Rage 2"])

        let psxItems = items.filter { $0.platformSystem == .psx }
        #expect(psxItems.count == 1)
        #expect(psxItems[0].title == "Final Fantasy VII")
        #expect(psxItems[0].installPath.hasSuffix(".m3u"))

        let zeldas = items.filter { $0.platformSystem == .gameCube }
        #expect(zeldas.count == 2)
        #expect(zeldas[0].title == "The Legend of Zelda - The Wind Waker")
        #expect(zeldas[0].canonicalKey != zeldas[1].canonicalKey)
    }
}

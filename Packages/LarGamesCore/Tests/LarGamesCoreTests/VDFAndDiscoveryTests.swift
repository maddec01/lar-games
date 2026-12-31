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

    @Test("SteamLibraryScanner classifies macOS vs Windows builds, ranks executables, detects updates, and skips redistributables")
    func steamScannerClassification() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-steam-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
        let common = steamapps.appendingPathComponent("common", isDirectory: true)
        try fm.createDirectory(at: common, withIntermediateDirectories: true)

        // 1. Native macOS title (Hades)
        let hadesDir = common.appendingPathComponent("Hades", isDirectory: true)
        try fm.createDirectory(at: hadesDir.appendingPathComponent("Game.macOS.app", isDirectory: true), withIntermediateDirectories: true)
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

        // 2. Windows title with redistributables, launcher, and pending update
        let fnvDir = common.appendingPathComponent("Fallout New Vegas", isDirectory: true)
        try fm.createDirectory(at: fnvDir.appendingPathComponent("Redists", isDirectory: true), withIntermediateDirectories: true)
        fm.createFile(atPath: fnvDir.appendingPathComponent("Redists/vcredist_x86.exe").path, contents: Data())
        fm.createFile(atPath: fnvDir.appendingPathComponent("FalloutNVLauncher.exe").path, contents: Data())
        fm.createFile(atPath: fnvDir.appendingPathComponent("FalloutNV.exe").path, contents: Data())
        fm.createFile(atPath: fnvDir.appendingPathComponent("CrashHandler.exe").path, contents: Data())
        try """
        "AppState"
        {
            "appid" "22380"
            "name" "Fallout: New Vegas"
            "StateFlags" "6"
            "installdir" "Fallout New Vegas"
            "buildid" "1510068"
            "TargetBuildID" "1510068"
        }
        """.write(to: steamapps.appendingPathComponent("appmanifest_22380.acf"), atomically: true, encoding: .utf8)

        // 3. Redistributable app (228980) should be skipped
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
        let items = scanner.scan()
        #expect(items.count == 2)

        let hades = try #require(items.first { $0.steamAppID == 1145360 })
        #expect(hades.buildVariant == .macOS)
        #expect(hades.executablePath?.hasSuffix("Game.macOS.app") == true)
        #expect(hades.updateRequired == false)

        let fnv = try #require(items.first { $0.steamAppID == 22380 })
        #expect(fnv.buildVariant == .windows)
        #expect(fnv.executablePath?.hasSuffix("FalloutNV.exe") == true)
        #expect(fnv.updateRequired == true)
    }

    @Test("ROMScanner normalizes No-Intro titles, skips cue-backed bin tracks, and scopes provisional keys by folder")
    func romScannerNormalizationAndKeys() throws {
        let root1 = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-roms1-\(UUID().uuidString)", isDirectory: true)
        let root2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-roms2-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: root1)
            try? FileManager.default.removeItem(at: root2)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: root1.appendingPathComponent("gc", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: root1.appendingPathComponent("psx", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: root2.appendingPathComponent("gc", isDirectory: true), withIntermediateDirectories: true)

        fm.createFile(
            atPath: root1.appendingPathComponent("gc/Legend of Zelda, The - The Wind Waker (USA).rvz").path,
            contents: Data()
        )
        fm.createFile(
            atPath: root2.appendingPathComponent("gc/Legend of Zelda, The - The Wind Waker (USA).rvz").path,
            contents: Data()
        )
        // PSX cue + bin should yield only the .cue entry
        fm.createFile(atPath: root1.appendingPathComponent("psx/Metal Gear Solid (USA).cue").path, contents: Data())
        fm.createFile(atPath: root1.appendingPathComponent("psx/Metal Gear Solid (USA) (Track 1).bin").path, contents: Data())

        let folder1 = LibraryFolder(id: "folder-1", path: root1.path, kind: .roms)
        let folder2 = LibraryFolder(id: "folder-2", path: root2.path, kind: .roms)

        let items = ROMScanner().scan(folders: [folder1, folder2])
        #expect(items.count == 3)

        let zeldas = items.filter { $0.platformSystem == .gameCube }
        #expect(zeldas.count == 2)
        #expect(zeldas[0].title == "The Legend of Zelda - The Wind Waker")
        // Same relative path across two folders produces distinct provisional keys
        #expect(zeldas[0].canonicalKey != zeldas[1].canonicalKey)

        let psx = items.filter { $0.platformSystem == .psx }
        #expect(psx.count == 1)
        #expect(psx[0].title == "Metal Gear Solid")
    }
}

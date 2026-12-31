import CryptoKit
import Foundation

/// Read-only console and handheld ROM library scanner.
/// Infers `PlatformSystem` from folder hints, standard subfolder names (EmulationStation / RetroArch / Emudeck layout),
/// and ROM extensions; normalizes No-Intro / Redump filenames cleanly; assigns folder-scoped provisional keys.
public struct ROMScanner: Sendable {
    public init() {}

    /// Standard ROM folder names mapped to `PlatformSystem`.
    public static let folderNameToSystem: [String: PlatformSystem] = [
        "switch": .nintendoSwitch, "nsw": .nintendoSwitch, "nintendoswitch": .nintendoSwitch,
        "psp": .psp,
        "gb": .gameBoy, "gameboy": .gameBoy,
        "gbc": .gameBoyColor, "gameboycolor": .gameBoyColor,
        "gba": .gameBoyAdvance, "gameboyadvance": .gameBoyAdvance,
        "gc": .gameCube, "gamecube": .gameCube, "ngc": .gameCube,
        "wii": .wii,
        "snes": .snes, "sfc": .snes, "supernes": .snes,
        "nes": .nes, "fc": .nes, "famicom": .nes,
        "n64": .n64,
        "nds": .nds, "ds": .nds,
        "n3ds": .n3ds, "3ds": .n3ds,
        "psx": .psx, "ps1": .psx, "ps": .psx, "playstation": .psx,
        "saturn": .saturn,
        "dreamcast": .dreamcast, "dc": .dreamcast,
        "genesis": .genesis, "megadrive": .genesis, "md": .genesis, "segacd": .genesis,
        "mastersystem": .masterSystem, "sms": .masterSystem,
        "gamegear": .gameGear, "gg": .gameGear,
        "pcengine": .pcEngine, "pcenginecd": .pcEngine, "pce": .pcEngine, "tg16": .pcEngine,
        "atari2600": .atari2600, "a2600": .atari2600,
        "neogeo": .neoGeo,
        "ngp": .neoGeoPocket, "ngpc": .neoGeoPocket,
        "arcade": .arcade, "fbneo": .arcade, "mame": .arcade,
        "cps1": .arcade, "cps2": .arcade, "cps3": .arcade,
    ]

    /// Unambiguous ROM file extensions mapped to `PlatformSystem`.
    public static let extensionToSystem: [String: PlatformSystem] = [
        "nsp": .nintendoSwitch, "xci": .nintendoSwitch, "nca": .nintendoSwitch,
        "gb": .gameBoy,
        "gbc": .gameBoyColor,
        "gba": .gameBoyAdvance,
        "rvz": .gameCube, "gcz": .gameCube, "gcm": .gameCube,
        "wbfs": .wii, "wad": .wii,
        "sfc": .snes, "smc": .snes,
        "nes": .nes,
        "z64": .n64, "n64": .n64, "v64": .n64,
        "nds": .nds,
        "3ds": .n3ds, "cci": .n3ds, "cia": .n3ds,
        "cso": .psp,
        "md": .genesis, "gen": .genesis, "smd": .genesis,
        "sms": .masterSystem,
        "gg": .gameGear,
        "pce": .pcEngine,
        "a26": .atari2600,
        "ngp": .neoGeoPocket, "ngc": .neoGeoPocket,
        "gdi": .dreamcast, "cdi": .dreamcast,
    ]

    /// Container/disc extensions valid only when a system is already known from folder context.
    public static let genericROMExtensions: Set<String> = [
        "zip", "7z", "iso", "chd", "cue", "pbp", "m3u", "bin",
    ]

    /// All recognized ROM extensions.
    public static let supportedExtensions: Set<String> = Set(extensionToSystem.keys).union(genericROMExtensions)

    public func scan(folders: [LibraryFolder], fileManager: FileManager = .default) -> [DiscoveredGameItem] {
        var results: [DiscoveredGameItem] = []

        for folder in folders where folder.kind == .roms {
            let rootURL = URL(fileURLWithPath: folder.path, isDirectory: true)
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            let rootHint = folder.systemHint ?? Self.folderNameToSystem[rootURL.lastPathComponent.lowercased()]
            scanDirectory(
                currentURL: rootURL,
                rootURL: rootURL,
                folderID: folder.id,
                inheritedSystem: rootHint,
                depth: 0,
                fileManager: fileManager,
                results: &results
            )
        }

        return results
    }

    private func scanDirectory(
        currentURL: URL,
        rootURL: URL,
        folderID: String,
        inheritedSystem: PlatformSystem?,
        depth: Int,
        fileManager: FileManager,
        results: inout [DiscoveredGameItem]
    ) {
        guard depth <= 3 else { return }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: currentURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // If a directory contains .cue or .m3u sheets, skip loose .bin track files to avoid duplicate entries.
        let hasCueOrM3U = entries.contains {
            let ext = $0.pathExtension.lowercased()
            return ext == "cue" || ext == "m3u"
        }

        for entry in entries {
            let nameLower = entry.lastPathComponent.lowercased()
            if nameLower == "media" || nameLower == "images" || nameLower == "covers" || nameLower == "saves" || nameLower == "bios" {
                continue
            }

            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: entry.path, isDirectory: &isDir), isDir.boolValue {
                let subSystem = Self.folderNameToSystem[nameLower] ?? inheritedSystem
                scanDirectory(
                    currentURL: entry,
                    rootURL: rootURL,
                    folderID: folderID,
                    inheritedSystem: subSystem,
                    depth: depth + 1,
                    fileManager: fileManager,
                    results: &results
                )
                continue
            }

            let ext = entry.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }
            if ext == "bin" && hasCueOrM3U { continue }

            guard let system = Self.resolveSystem(extension: ext, folderSystem: inheritedSystem) else {
                continue
            }

            let relativePath = Self.relativePath(of: entry, under: rootURL)
            let provisionalKey = Self.provisionalCanonicalKey(
                system: system,
                libraryFolderID: folderID,
                relativePath: relativePath
            )
            let title = Self.normalizeTitle(fromFilename: entry.lastPathComponent)
            let sidecarHints = findSidecarArtwork(for: entry, fileManager: fileManager)

            results.append(DiscoveredGameItem(
                canonicalKey: provisionalKey,
                title: title,
                source: .rom,
                platformSystem: system,
                steamAppID: nil,
                buildVariant: .rom,
                installOwner: .user,
                installPath: entry.path,
                executablePath: entry.path,
                installedBuildID: nil,
                updateRequired: false,
                romHash: nil,
                localArtworkHints: sidecarHints
            ))
        }
    }

    public static func resolveSystem(extension ext: String, folderSystem: PlatformSystem?) -> PlatformSystem? {
        if let folderSystem {
            // Allow Wii .rvz/.iso inside a `wii` folder rather than overriding to .gameCube
            if (folderSystem == .wii && (ext == "rvz" || ext == "gcz" || ext == "iso")) {
                return .wii
            }
            if let explicit = extensionToSystem[ext], explicit == folderSystem {
                return explicit
            }
            if genericROMExtensions.contains(ext) {
                return folderSystem
            }
            return extensionToSystem[ext] ?? folderSystem
        }
        return extensionToSystem[ext]
    }

    /// Folder-scoped provisional canonical key per `docs/ARCHITECTURE.md`:
    /// `rom-provisional:<system>:<sha256(libraryFolderID + ":" + relativePath)>`.
    public static func provisionalCanonicalKey(
        system: PlatformSystem,
        libraryFolderID: String,
        relativePath: String
    ) -> String {
        let input = "\(libraryFolderID):\(relativePath)"
        let digest = SHA256.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "rom-provisional:\(system.rawValue):\(hex)"
    }

    /// Normalizes No-Intro / Redump ROM filenames into clean display titles.
    /// e.g. `"Legend of Zelda, The - The Wind Waker (USA) (Rev 2).rvz"` → `"The Legend of Zelda - The Wind Waker"`.
    public static func normalizeTitle(fromFilename filename: String) -> String {
        let stem = (filename as NSString).deletingPathExtension
        // Strip trailing parenthetical / bracketed region, revision, and dump tags
        var cleaned = stem.replacingOccurrences(
            of: #"\s*[\(\[][^\)\]]*[\)\]]"#,
            with: "",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(of: "_", with: " ")
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Move inverted trailing article before dash or end: "Legend of Zelda, The - Foo" -> "The Legend of Zelda - Foo"
        if let range = cleaned.range(of: #", (The|A|An)(?=\s+-|$)"#, options: .regularExpression) {
            let matched = String(cleaned[range])
            let article = matched.dropFirst(2) // drop ", "
            cleaned.removeSubrange(range)
            cleaned = "\(article) \(cleaned)"
        }

        return cleaned.isEmpty ? stem : cleaned
    }

    private static func relativePath(of fileURL: URL, under rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return fileURL.lastPathComponent
    }

    private func findSidecarArtwork(for romURL: URL, fileManager: FileManager) -> [ArtworkSlot: String] {
        let dir = romURL.deletingLastPathComponent()
        let stem = romURL.deletingPathExtension().lastPathComponent
        let imageExts = ["png", "jpg", "jpeg", "webp"]
        for ext in imageExts {
            let sidecar = dir.appendingPathComponent("\(stem).\(ext)")
            if fileManager.fileExists(atPath: sidecar.path) {
                return [.cover: sidecar.path]
            }
            let coverSubdir = dir.appendingPathComponent("covers/\(stem).\(ext)")
            if fileManager.fileExists(atPath: coverSubdir.path) {
                return [.cover: coverSubdir.path]
            }
        }
        return [:]
    }
}

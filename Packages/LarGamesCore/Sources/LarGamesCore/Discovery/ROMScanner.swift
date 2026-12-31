import CryptoKit
import Foundation

/// Read-only console and handheld ROM library scanner.
/// Infers `PlatformSystem` from folder hints, standard subfolder names (EmulationStation / RetroArch / EmuDeck layout),
/// and ROM extensions; normalizes No-Intro / Redump filenames cleanly; suppresses only files explicitly referenced by
/// `.cue` or `.m3u` descriptors; assigns folder-scoped provisional keys.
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
    /// Note: `.md` is intentionally excluded here so Markdown docs (`README.md`) are never misclassified;
    /// `.md` is accepted only inside a Genesis/MegaDrive folder context when not a common doc filename.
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
        "gen": .genesis, "smd": .genesis,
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

    /// Common documentation filenames excluded when `.md` appears inside a Genesis folder.
    private static let excludedMarkdownNames: Set<String> = [
        "readme.md", "changelog.md", "license.md", "notes.md", "contributing.md", "history.md", "authors.md",
    ]

    /// All recognized ROM extensions (including folder-scoped `.md`).
    public static let supportedExtensions: Set<String> = Set(extensionToSystem.keys)
        .union(genericROMExtensions)
        .union(["md"])

    public func scan(folders: [LibraryFolder], fileManager: FileManager = .default) -> [DiscoveredGameItem] {
        scanWithRoots(folders: folders, fileManager: fileManager).items
    }

    public func scanWithRoots(folders: [LibraryFolder], fileManager: FileManager = .default) -> ScanBatchResult {
        var results: [DiscoveredGameItem] = []
        var scopes: [ScannedRootScope] = []

        for folder in folders where folder.kind == .roms {
            let configuredURL = URL(fileURLWithPath: folder.path, isDirectory: true).standardizedFileURL
            let resolvedURL = configuredURL.resolvingSymlinksInPath().standardizedFileURL
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: resolvedURL.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            // Confirm the root directory is readable before recording it as a successfully scanned scope.
            guard (try? fileManager.contentsOfDirectory(atPath: resolvedURL.path)) != nil else {
                continue
            }

            scopes.append(ScannedRootScope(source: .rom, installOwner: .user, rootPath: resolvedURL.path))
            if configuredURL.path != resolvedURL.path {
                scopes.append(ScannedRootScope(source: .rom, installOwner: .user, rootPath: configuredURL.path))
            }

            let rootHint = folder.systemHint
                ?? Self.folderNameToSystem[configuredURL.lastPathComponent.lowercased()]
                ?? Self.folderNameToSystem[resolvedURL.lastPathComponent.lowercased()]

            scanDirectory(
                currentURL: resolvedURL,
                rootURL: resolvedURL,
                folderID: folder.id,
                inheritedSystem: rootHint,
                inheritedSuppressedPaths: [],
                depth: 0,
                fileManager: fileManager,
                results: &results
            )
        }

        return ScanBatchResult(items: results, scannedScopes: scopes)
    }

    private func scanDirectory(
        currentURL: URL,
        rootURL: URL,
        folderID: String,
        inheritedSystem: PlatformSystem?,
        inheritedSuppressedPaths: Set<String>,
        depth: Int,
        fileManager: FileManager,
        results: inout [DiscoveredGameItem]
    ) {
        guard depth <= 3 else { return }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: currentURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // Build exact suppression set from `.m3u` playlists and `.cue` sheets in this directory,
        // merged with any targets referenced by parent `.m3u` playlists.
        let suppressedPaths = inheritedSuppressedPaths.union(
            Self.collectReferencedDescriptorTargets(in: entries, baseDirectory: currentURL)
        )

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let nameLower = entry.lastPathComponent.lowercased()
            if nameLower == "media" || nameLower == "images" || nameLower == "covers" || nameLower == "saves" || nameLower == "bios" {
                continue
            }

            let resourceValues = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if resourceValues?.isSymbolicLink == true {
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
                    inheritedSuppressedPaths: suppressedPaths,
                    depth: depth + 1,
                    fileManager: fileManager,
                    results: &results
                )
                continue
            }

            let normalizedEntryPath = entry.standardizedFileURL.path.lowercased()
            if suppressedPaths.contains(normalizedEntryPath) {
                continue
            }

            let ext = entry.pathExtension.lowercased()
            guard Self.supportedExtensions.contains(ext) else { continue }
            if ext == "md" && Self.excludedMarkdownNames.contains(nameLower) {
                continue
            }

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
                installPath: entry.standardizedFileURL.path,
                executablePath: entry.standardizedFileURL.path,
                installedBuildID: nil,
                updateRequired: false,
                romHash: nil,
                localArtworkHints: sidecarHints
            ))
        }
    }

    /// Parses `.m3u` playlists and `.cue` sheets to collect the exact normalized file paths
    /// of referenced discs/tracks so they are not listed as duplicate standalone ROMs.
    static func collectReferencedDescriptorTargets(in entries: [URL], baseDirectory: URL) -> Set<String> {
        var suppressed: Set<String> = []
        var cueFilesToParse: [URL] = []

        for entry in entries {
            let ext = entry.pathExtension.lowercased()
            if ext == "m3u" {
                guard let content = try? String(contentsOf: entry, encoding: .utf8) else { continue }
                for rawLine in content.components(separatedBy: .newlines) {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                    let normalizedRel = trimmed.replacingOccurrences(of: "\\", with: "/")
                    let targetURL = URL(fileURLWithPath: normalizedRel, relativeTo: baseDirectory).standardizedFileURL
                    suppressed.insert(targetURL.path.lowercased())
                    if targetURL.pathExtension.lowercased() == "cue" {
                        cueFilesToParse.append(targetURL)
                    }
                }
            } else if ext == "cue" {
                cueFilesToParse.append(entry)
            }
        }

        for cueURL in cueFilesToParse {
            let cueDir = cueURL.deletingLastPathComponent()
            guard let content = try? String(contentsOf: cueURL, encoding: .utf8) else { continue }
            for targetRel in parseCueFileReferences(content) {
                let normalizedRel = targetRel.replacingOccurrences(of: "\\", with: "/")
                let targetURL = URL(fileURLWithPath: normalizedRel, relativeTo: cueDir).standardizedFileURL
                suppressed.insert(targetURL.path.lowercased())
            }
        }

        return suppressed
    }

    /// Extracts referenced filenames from CUE sheet `FILE "filename" BINARY` (or unquoted `FILE filename BINARY`) directives.
    static func parseCueFileReferences(_ cueText: String) -> [String] {
        var targets: [String] = []
        for rawLine in cueText.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > 5 else { continue }
            let prefix = trimmed.prefix(5).uppercased()
            guard prefix == "FILE " || prefix == "FILE\t" else { continue }

            let remainder = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            if remainder.hasPrefix("\"") {
                let afterOpen = remainder.dropFirst()
                if let closeIdx = afterOpen.firstIndex(of: "\"") {
                    let filename = String(afterOpen[..<closeIdx]).trimmingCharacters(in: .whitespaces)
                    if !filename.isEmpty { targets.append(filename) }
                }
            } else if let token = remainder.split(whereSeparator: \.isWhitespace).first, !token.isEmpty {
                targets.append(String(token))
            }
        }
        return targets
    }

    public static func resolveSystem(extension ext: String, folderSystem: PlatformSystem?) -> PlatformSystem? {
        if ext == "md" {
            // Only treat .md as Mega Drive / Genesis ROM when inside a Genesis folder context.
            return folderSystem == .genesis ? .genesis : nil
        }
        if let folderSystem {
            // Allow Wii .rvz/.gcz/.iso inside a `wii` folder rather than overriding to .gameCube
            if folderSystem == .wii && (ext == "rvz" || ext == "gcz" || ext == "iso") {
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
        var cleaned = stem.replacingOccurrences(
            of: #"\s*[\(\[][^\)\]]*[\)\]]"#,
            with: "",
            options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(of: "_", with: " ")
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let range = cleaned.range(of: #", (The|A|An)(?=\s+-|$)"#, options: .regularExpression) {
            let matched = String(cleaned[range])
            let article = matched.dropFirst(2)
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

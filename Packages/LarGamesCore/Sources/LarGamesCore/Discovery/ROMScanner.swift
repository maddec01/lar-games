import CryptoKit
import Foundation

/// Read-only console and handheld ROM library scanner.
/// Infers `PlatformSystem` from folder hints, standard subfolder names (EmulationStation / RetroArch / EmuDeck layout),
/// and ROM extensions; normalizes No-Intro / Redump filenames cleanly; suppresses ONLY files explicitly referenced by
/// `.m3u`, `.cue`, or Dreamcast `.gdi` descriptors across the folder tree (including sibling directories); tracks
/// unreadable subtrees so partial scan failures never prune valid installations; assigns folder-scoped provisional keys.
public struct ROMScanner: Sendable {
    public init() {}

    /// Standard ROM folder names mapped to `PlatformSystem`.
    public static let folderNameToSystem: [String: PlatformSystem] = [
        "switch": .nintendoSwitch, "nsw": .nintendoSwitch, "nintendoswitch": .nintendoSwitch,
        "switch2": .nintendoSwitch2, "nsw2": .nintendoSwitch2, "nintendoswitch2": .nintendoSwitch2,
        "wiiu": .wiiU, "wii-u": .wiiU, "wii_u": .wiiU,
        "wii": .wii,
        "gc": .gameCube, "gamecube": .gameCube, "ngc": .gameCube,
        "n3ds": .n3ds, "3ds": .n3ds,
        "nds": .nds, "ds": .nds,
        "n64": .n64,
        "snes": .snes, "sfc": .snes, "supernes": .snes,
        "nes": .nes, "fc": .nes, "famicom": .nes,
        "gba": .gameBoyAdvance, "gameboyadvance": .gameBoyAdvance,
        "gbc": .gameBoyColor, "gameboycolor": .gameBoyColor,
        "gb": .gameBoy, "gameboy": .gameBoy,
        "virtualboy": .virtualBoy, "vb": .virtualBoy,
        "ps3": .ps3, "playstation3": .ps3,
        "ps2": .ps2, "playstation2": .ps2,
        "psx": .psx, "ps1": .psx, "ps": .psx, "playstation": .psx,
        "psvita": .psVita, "vita": .psVita, "playstationvita": .psVita,
        "psp": .psp,
        "xbox": .xbox, "ogxbox": .xbox,
        "dreamcast": .dreamcast, "dc": .dreamcast,
        "saturn": .saturn,
        "genesis": .genesis, "megadrive": .genesis, "md": .genesis,
        "segacd": .segaCD, "megacd": .segaCD, "scd": .segaCD,
        "sega32x": .sega32X, "32x": .sega32X,
        "mastersystem": .masterSystem, "sms": .masterSystem,
        "gamegear": .gameGear, "gg": .gameGear,
        "pcengine": .pcEngine, "pcenginecd": .pcEngine, "pce": .pcEngine, "tg16": .pcEngine,
        "atari2600": .atari2600, "a2600": .atari2600,
        "atari7800": .atari7800, "a7800": .atari7800,
        "atarilynx": .atariLynx, "lynx": .atariLynx,
        "neogeo": .neoGeo,
        "ngp": .neoGeoPocket, "ngpc": .neoGeoPocket,
        "wonderswan": .wonderSwan, "wonderswancolor": .wonderSwan, "ws": .wonderSwan, "wsc": .wonderSwan,
        "arcade": .arcade, "fbneo": .arcade, "mame": .arcade,
        "cps1": .arcade, "cps2": .arcade, "cps3": .arcade,
    ]

    /// Unambiguous ROM file extensions mapped to `PlatformSystem`.
    /// Note: `.md` is excluded here so Markdown docs (`README.md`) are never misclassified;
    /// `.md` is accepted only inside a Genesis/MegaDrive folder context when not a common doc filename.
    public static let extensionToSystem: [String: PlatformSystem] = [
        "nsp": .nintendoSwitch, "xci": .nintendoSwitch, "nca": .nintendoSwitch,
        "wua": .wiiU, "wux": .wiiU, "wud": .wiiU, "rpx": .wiiU,
        "gb": .gameBoy,
        "gbc": .gameBoyColor,
        "gba": .gameBoyAdvance,
        "vb": .virtualBoy, "vboy": .virtualBoy,
        "rvz": .gameCube, "gcz": .gameCube, "gcm": .gameCube,
        "wbfs": .wii, "wad": .wii,
        "sfc": .snes, "smc": .snes,
        "nes": .nes,
        "z64": .n64, "n64": .n64, "v64": .n64,
        "nds": .nds,
        "3ds": .n3ds, "cci": .n3ds, "cia": .n3ds, "cxi": .n3ds,
        "vpk": .psVita,
        "cso": .psp,
        "xiso": .xbox, "xbe": .xbox,
        "gen": .genesis, "smd": .genesis,
        "32x": .sega32X,
        "sms": .masterSystem,
        "gg": .gameGear,
        "pce": .pcEngine,
        "a26": .atari2600,
        "a78": .atari7800,
        "lnx": .atariLynx,
        "ngp": .neoGeoPocket, "ngc": .neoGeoPocket,
        "ws": .wonderSwan, "wsc": .wonderSwan,
        "gdi": .dreamcast, "cdi": .dreamcast,
    ]

    /// Container/disc extensions valid only when a system is already known from folder context.
    public static let genericROMExtensions: Set<String> = [
        "zip", "7z", "iso", "chd", "cue", "pbp", "m3u", "bin", "pkg",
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

            // Confirm the root directory is readable before traversing.
            guard (try? fileManager.contentsOfDirectory(atPath: resolvedURL.path)) != nil else {
                continue
            }

            let rootHint = folder.systemHint
                ?? Self.folderNameToSystem[configuredURL.lastPathComponent.lowercased()]
                ?? Self.folderNameToSystem[resolvedURL.lastPathComponent.lowercased()]

            // Pass 1: Walk the tree once collecting candidate files, descriptor files (.m3u/.cue/.gdi),
            // AND any unreadable subdirectories so partial failures never prune valid installations.
            var candidates: [(url: URL, inheritedSystem: PlatformSystem?)] = []
            var descriptors: [URL] = []
            var unreadableSubtrees: Set<String> = []

            collectTree(
                currentURL: resolvedURL,
                inheritedSystem: rootHint,
                depth: 0,
                fileManager: fileManager,
                candidates: &candidates,
                descriptors: &descriptors,
                unreadableSubtrees: &unreadableSubtrees
            )

            // Pass 2: Parse all collected descriptors across the entire folder tree (handles sibling dirs like ../tracks/).
            let suppressedPaths = Self.collectReferencedDescriptorTargets(fromDescriptors: descriptors)

            for candidate in candidates {
                let entry = candidate.url
                let normalizedEntryPath = entry.standardizedFileURL.path.lowercased()
                if suppressedPaths.contains(normalizedEntryPath) {
                    continue
                }

                let ext = entry.pathExtension.lowercased()
                guard Self.supportedExtensions.contains(ext) else { continue }
                if ext == "md" && Self.excludedMarkdownNames.contains(entry.lastPathComponent.lowercased()) {
                    continue
                }
                guard let system = Self.resolveSystem(extension: ext, folderSystem: candidate.inheritedSystem) else {
                    continue
                }

                let relativePath = Self.relativePath(of: entry, under: resolvedURL)
                let provisionalKey = Self.provisionalCanonicalKey(
                    system: system,
                    libraryFolderID: folder.id,
                    relativePath: relativePath
                )
                let title = Self.normalizeTitle(fromFilename: entry.lastPathComponent)
                let sidecarHints = findSidecarArtwork(for: entry, fileManager: fileManager)
                var sidecarDims: [ArtworkSlot: (width: Int, height: Int)] = [:]
                for (slot, path) in sidecarHints {
                    if let d = ImageHeaderProbe.pixelDimensions(atPath: path) {
                        sidecarDims[slot] = d
                    }
                }

                let sidecarFingerprints = sidecarHints.reduce(into: [ArtworkSlot: String]()) { acc, pair in
                    if let fp = ImageHeaderProbe.fileFingerprint(atPath: pair.value) {
                        acc[pair.key] = fp
                    }
                }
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
                    localArtworkHints: sidecarHints,
                    artworkDimensions: sidecarDims,
                    artworkFingerprints: sidecarFingerprints,
                    isBuildResolved: true,
                    libraryFolderID: folder.id
                ))
            }

            scopes.append(ScannedRootScope(
                source: .rom,
                installOwner: .user,
                rootPath: resolvedURL.path,
                libraryFolderID: folder.id,
                excludedSubtrees: unreadableSubtrees
            ))
            if configuredURL.path != resolvedURL.path {
                scopes.append(ScannedRootScope(
                    source: .rom,
                    installOwner: .user,
                    rootPath: configuredURL.path,
                    libraryFolderID: folder.id,
                    excludedSubtrees: unreadableSubtrees
                ))
            }
        }

        return ScanBatchResult(items: results, scannedScopes: scopes)
    }

    private func collectTree(
        currentURL: URL,
        inheritedSystem: PlatformSystem?,
        depth: Int,
        fileManager: FileManager,
        candidates: inout [(url: URL, inheritedSystem: PlatformSystem?)],
        descriptors: inout [URL],
        unreadableSubtrees: inout Set<String>
    ) {
        guard depth <= 3 else { return }
        let entries: [URL]
        do {
            entries = try fileManager.contentsOfDirectory(
                at: currentURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            unreadableSubtrees.insert(currentURL.standardizedFileURL.path)
            return
        }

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
                collectTree(
                    currentURL: entry,
                    inheritedSystem: subSystem,
                    depth: depth + 1,
                    fileManager: fileManager,
                    candidates: &candidates,
                    descriptors: &descriptors,
                    unreadableSubtrees: &unreadableSubtrees
                )
                continue
            }

            let ext = entry.pathExtension.lowercased()
            if ext == "m3u" || ext == "cue" || ext == "gdi" {
                descriptors.append(entry)
            }
            candidates.append((entry, inheritedSystem))
        }
    }

    private static func readDescriptorText(at url: URL) -> String? {
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) { return utf8 }
        // Try Windows-1252 BEFORE ISO-Latin-1 so 0x80...0x9F characters (e.g. € or smart quotes)
        // decode properly instead of mapping to Latin-1 C1 control characters.
        if let cp1252 = try? String(contentsOf: url, encoding: .windowsCP1252) { return cp1252 }
        if let latin1 = try? String(contentsOf: url, encoding: .isoLatin1) { return latin1 }
        return nil
    }

    /// Parses `.m3u` playlists, `.cue` sheets, and Dreamcast `.gdi` descriptors across the whole folder tree
    /// to collect the exact normalized file paths of referenced discs/tracks so they are not duplicated.
    static func collectReferencedDescriptorTargets(fromDescriptors descriptors: [URL]) -> Set<String> {
        var suppressed: Set<String> = []
        var cueFilesToParse: [URL] = []
        var gdiFilesToParse: [URL] = []

        for entry in descriptors {
            let ext = entry.pathExtension.lowercased()
            let baseDir = entry.deletingLastPathComponent()
            if ext == "m3u" {
                guard let content = readDescriptorText(at: entry) else { continue }
                for rawLine in content.components(separatedBy: .newlines) {
                    let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                    let normalizedRel = trimmed.replacingOccurrences(of: "\\", with: "/")
                    let targetURL = URL(fileURLWithPath: normalizedRel, relativeTo: baseDir).standardizedFileURL
                    suppressed.insert(targetURL.path.lowercased())
                    let targetExt = targetURL.pathExtension.lowercased()
                    if targetExt == "cue" {
                        cueFilesToParse.append(targetURL)
                    } else if targetExt == "gdi" {
                        gdiFilesToParse.append(targetURL)
                    }
                }
            } else if ext == "cue" {
                cueFilesToParse.append(entry)
            } else if ext == "gdi" {
                gdiFilesToParse.append(entry)
            }
        }

        for cueURL in cueFilesToParse {
            let cueDir = cueURL.deletingLastPathComponent()
            guard let content = readDescriptorText(at: cueURL) else { continue }
            for targetRel in parseCueFileReferences(content) {
                let normalizedRel = targetRel.replacingOccurrences(of: "\\", with: "/")
                let targetURL = URL(fileURLWithPath: normalizedRel, relativeTo: cueDir).standardizedFileURL
                suppressed.insert(targetURL.path.lowercased())
            }
        }

        for gdiURL in gdiFilesToParse {
            let gdiDir = gdiURL.deletingLastPathComponent()
            guard let content = readDescriptorText(at: gdiURL) else { continue }
            for targetRel in parseGdiFileReferences(content) {
                let normalizedRel = targetRel.replacingOccurrences(of: "\\", with: "/")
                let targetURL = URL(fileURLWithPath: normalizedRel, relativeTo: gdiDir).standardizedFileURL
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

    /// Extracts referenced track filenames from Dreamcast `.gdi` lines (`<track> <lba> <type> <sectorSize> <filename> <offset>`).
    static func parseGdiFileReferences(_ gdiText: String) -> [String] {
        var targets: [String] = []
        let lines = gdiText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // First line is the track count integer; remaining lines describe tracks.
        for line in lines.dropFirst() {
            if let firstQuote = line.firstIndex(of: "\"") {
                let afterOpen = line[line.index(after: firstQuote)...]
                if let closeQuote = afterOpen.firstIndex(of: "\"") {
                    let filename = String(afterOpen[..<closeQuote]).trimmingCharacters(in: .whitespaces)
                    if !filename.isEmpty { targets.append(filename) }
                    continue
                }
            }
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count >= 5 {
                targets.append(String(parts[4]))
            }
        }
        return targets
    }

    public static func resolveSystem(extension ext: String, folderSystem: PlatformSystem?) -> PlatformSystem? {
        if ext == "md" {
            return folderSystem == .genesis ? .genesis : nil
        }
        if let folderSystem {
            if folderSystem == .wii && (ext == "rvz" || ext == "gcz" || ext == "iso") {
                return .wii
            }
            if folderSystem == .nintendoSwitch2 && (ext == "nsp" || ext == "xci" || ext == "nca") {
                return .nintendoSwitch2
            }
            if folderSystem == .ps2 && (ext == "cso" || ext == "iso" || ext == "chd" || ext == "bin" || ext == "cue") {
                return .ps2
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

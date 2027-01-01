import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Zero-login local artwork provider discovering:
/// - Steam `appcache/librarycache` and custom `userdata/*/config/grid` images
/// - ROM sidecar images (`<rom>.png`, `cover.*`, `hero.*`, `logo.*`)
/// - RetroArch (`Named_Boxarts/`, `Named_Titles/`, `Named_Snaps/`) & ES-DE (`downloaded_media/`) folders
/// - Embedded read-only PSP ISO (`PSP_GAME/ICON0.PNG`, `PIC1.PNG`, `PIC0.PNG`) and GameCube ISO `opening.bnr` art
/// - Standalone macOS `.app` bundle icons (`.icns`)
public struct LocalArtworkProvider: ArtworkProvider, Sendable {
    public let providerID: ArtworkProviderID = .local

    private let steamRoot: URL
    private let retroArchThumbnailsRoot: URL
    private let esdeMediaRoot: URL

    public init(
        steamRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true),
        retroArchThumbnailsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch/thumbnails", isDirectory: true),
        esdeMediaRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("ES-DE/downloaded_media", isDirectory: true)
    ) {
        self.steamRoot = steamRoot
        self.retroArchThumbnailsRoot = retroArchThumbnailsRoot
        self.esdeMediaRoot = esdeMediaRoot
    }

    public func isAvailable(secrets: any SecretStore) -> Bool { true }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        var found: [ArtworkCandidate] = []
        var seenPaths: Set<String> = []
        let fm = FileManager.default

        func addFile(_ path: String, label: String) {
            let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard seenPaths.insert(normalized).inserted,
                  fm.fileExists(atPath: normalized, isDirectory: &isDir),
                  !isDir.boolValue
            else { return }
            let dims = ImageHeaderProbe.pixelDimensions(atPath: normalized)
            found.append(ArtworkCandidate(
                providerID: .local,
                slot: slot,
                source: .localFile(normalized),
                label: label,
                width: dims?.width,
                height: dims?.height
            ))
        }

        // 1. Existing discovered local artwork record if it is a regular image file on disk
        if let existing = game.artwork[slot],
           let source = existing.sourceURL,
           source.hasPrefix("/") {
            addFile(source, label: "Current Local Art")
        }

        // 2. Steam local librarycache + userdata/*/config/grid custom art (strictly read-only!)
        if let appID = game.game.steamAppID {
            for (path, label) in findSteamLocalFiles(appID: appID, slot: slot, fm: fm) {
                addFile(path, label: label)
            }
        }

        // 3. ROM sidecars, RetroArch thumbnails, ES-DE media, and embedded ISO art
        if game.game.source == .rom {
            for inst in game.installations {
                let romURL = URL(fileURLWithPath: inst.installPath)
                for (path, label) in findROMSidecars(romURL: romURL, slot: slot, fm: fm) {
                    addFile(path, label: label)
                }

                // Embedded PSP ISO art (`ICON0.PNG` -> icon only, `PIC1.PNG` -> hero, `PIC0.PNG` -> logo)
                // Never emit tiny 144×80 ICON0.PNG as a cover ahead of real console box art.
                if game.game.platformSystem == .psp, romURL.pathExtension.lowercased() == "iso" {
                    let targetEntry: String? = switch slot {
                    case .icon: "PSP_GAME/ICON0.PNG"
                    case .hero: "PSP_GAME/PIC1.PNG"
                    case .logo: "PSP_GAME/PIC0.PNG"
                    case .cover: nil
                    }
                    if let targetEntry,
                       let pngData = EmbeddedROMArtworkExtractor.extractISO9660File(fromISO: romURL, path: targetEntry) {
                        let dims = Self.dimensions(from: pngData)
                        found.append(ArtworkCandidate(
                            providerID: .local,
                            slot: slot,
                            source: .embeddedData(pngData, suggestedExtension: "png"),
                            label: "Embedded PSP (\(URL(fileURLWithPath: targetEntry).lastPathComponent))",
                            width: dims?.width,
                            height: dims?.height
                        ))
                    }
                }

                // Embedded GameCube ISO banner (`opening.bnr`, 96×32) -> icon slot only, never cover!
                if game.game.platformSystem == .gameCube,
                   slot == .icon,
                   romURL.pathExtension.lowercased() == "iso",
                   let pngData = EmbeddedROMArtworkExtractor.extractGameCubeBannerPNG(fromISO: romURL) {
                    let dims = Self.dimensions(from: pngData)
                    found.append(ArtworkCandidate(
                        providerID: .local,
                        slot: slot,
                        source: .embeddedData(pngData, suggestedExtension: "png"),
                        label: "Embedded GameCube Banner",
                        width: dims?.width,
                        height: dims?.height
                    ))
                }
            }

            // RetroArch local thumbnails folder (`<root>/<System>/Named_Boxarts/<Title>.png`)
            if let raSystem = LibretroSystemMapping.libretroDirectory(for: game.game.platformSystem) {
                let sanitized = LibretroSystemMapping.sanitizeTitle(game.game.title)
                let subdirs: [(String, String)] = switch slot {
                case .cover: [("Named_Boxarts", "RetroArch Boxart")]
                case .hero: [("Named_Snaps", "RetroArch Snap"), ("Named_Titles", "RetroArch Title")]
                case .logo: [("Named_Logos", "RetroArch Logo")]
                case .icon: [("Named_Titles", "RetroArch Title"), ("Named_Boxarts", "RetroArch Boxart")]
                }
                for (sub, label) in subdirs {
                    for ext in ["png", "jpg", "jpeg", "webp"] {
                        let candidate = retroArchThumbnailsRoot
                            .appendingPathComponent(raSystem, isDirectory: true)
                            .appendingPathComponent(sub, isDirectory: true)
                            .appendingPathComponent("\(sanitized).\(ext)")
                        addFile(candidate.path, label: label)
                    }
                }
            }

            // ES-DE local downloaded_media folder (`<root>/<system>/<kind>/<stem>.png`)
            let esdeSubdirs: [(String, String)] = switch slot {
            case .cover: [("covers", "ES-DE Cover"), ("3dboxes", "ES-DE 3D Box")]
            case .hero: [("fanart", "ES-DE Fanart"), ("screenshots", "ES-DE Screenshot")]
            case .logo: [("marquees", "ES-DE Marquee")]
            case .icon: [("titlescreens", "ES-DE Title"), ("covers", "ES-DE Cover")]
            }
            var stems: [String] = []
            var seenStems: Set<String> = []
            for raw in game.installations.map({ URL(fileURLWithPath: $0.installPath).deletingPathExtension().lastPathComponent }) + [game.game.title] {
                if !raw.isEmpty, seenStems.insert(raw).inserted {
                    stems.append(raw)
                }
            }
            for (sub, label) in esdeSubdirs {
                for stem in stems {
                    for ext in ["png", "jpg", "jpeg", "webp"] {
                        let candidate = esdeMediaRoot
                            .appendingPathComponent(game.game.platformSystem.rawValue, isDirectory: true)
                            .appendingPathComponent(sub, isDirectory: true)
                            .appendingPathComponent("\(stem).\(ext)")
                        addFile(candidate.path, label: label)
                    }
                }
            }
        }

        // 4. Standalone macOS `.app` bundle `.icns` icon (icon slot only so it never overrides Steam covers)
        if slot == .icon {
            for inst in game.installations where inst.buildVariant == .macOS {
                let candidatePath = inst.executablePath ?? inst.installPath
                if candidatePath.hasSuffix(".app"),
                   let icnsURL = Self.resolveAppBundleIconURL(appBundlePath: candidatePath, fm: fm) {
                    addFile(icnsURL.path, label: "macOS App Icon")
                }
            }
        }

        return found
    }

    private func findSteamLocalFiles(appID: Int, slot: ArtworkSlot, fm: FileManager) -> [(String, String)] {
        var hits: [(String, String)] = []

        // A. Custom user grids (`userdata/<userId>/config/grid/<appId>...`)
        let userdata = steamRoot.appendingPathComponent("userdata", isDirectory: true)
        if let users = try? fm.contentsOfDirectory(at: userdata, includingPropertiesForKeys: nil)
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let suffixes: [String] = switch slot {
            case .cover: ["\(appID)p", "\(appID)"]
            case .hero: ["\(appID)_hero"]
            case .logo: ["\(appID)_logo"]
            case .icon: ["\(appID)_icon"]
            }
            for userDir in users {
                let gridDir = userDir.appendingPathComponent("config/grid", isDirectory: true)
                for stem in suffixes {
                    for ext in ["png", "jpg", "jpeg", "webp"] {
                        let file = gridDir.appendingPathComponent("\(stem).\(ext)")
                        if fm.fileExists(atPath: file.path) {
                            hits.append((file.path, "Steam Custom Grid"))
                        }
                    }
                }
            }
        }

        // B. Official Steam `appcache/librarycache` (both flat `<appId>_*.jpg` and nested `<appId>/...`)
        let cacheDir = steamRoot.appendingPathComponent("appcache/librarycache", isDirectory: true)
        let flatNames: [String] = switch slot {
        case .cover: ["\(appID)_library_600x900.jpg", "\(appID)_library_capsule.jpg", "\(appID)_header.jpg"]
        case .hero: ["\(appID)_library_hero.jpg"]
        case .logo: ["\(appID)_logo.png"]
        case .icon: ["\(appID)_icon.jpg", "\(appID)_icon.png"]
        }
        for name in flatNames {
            let file = cacheDir.appendingPathComponent(name)
            if fm.fileExists(atPath: file.path) {
                hits.append((file.path, "Steam Local Cache"))
            }
        }

        let appDir = cacheDir.appendingPathComponent("\(appID)", isDirectory: true)
        let nestedNames: [String] = switch slot {
        case .cover: ["library_600x900.jpg", "library_capsule.jpg", "header.jpg"]
        case .hero: ["library_hero.jpg"]
        case .logo: ["logo.png"]
        case .icon: ["icon.jpg", "icon.png"]
        }
        var searchDirs = [appDir]
        if let children = try? fm.contentsOfDirectory(
            at: appDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            for child in children where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                searchDirs.append(child)
            }
        }
        for dir in searchDirs {
            for name in nestedNames {
                let file = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: file.path) {
                    hits.append((file.path, "Steam Local Cache"))
                }
            }
        }

        return hits
    }

    private func findROMSidecars(romURL: URL, slot: ArtworkSlot, fm: FileManager) -> [(String, String)] {
        let dir = romURL.deletingLastPathComponent()
        let base = romURL.deletingPathExtension().lastPathComponent
        let stems: [String] = switch slot {
        case .cover: [base, "\(base)-cover", "\(base)_cover", "cover", "boxart"]
        case .hero: ["\(base)-hero", "\(base)_hero", "\(base)-fanart", "hero", "fanart"]
        case .logo: ["\(base)-logo", "\(base)_logo", "logo", "marquee"]
        case .icon: ["\(base)-icon", "\(base)_icon", "icon"]
        }
        var hits: [(String, String)] = []
        for stem in stems {
            for ext in ["png", "jpg", "jpeg", "webp"] {
                let candidate = dir.appendingPathComponent("\(stem).\(ext)")
                if fm.fileExists(atPath: candidate.path) {
                    hits.append((candidate.path, "ROM Folder Image"))
                }
            }
        }
        return hits
    }

    private static func resolveAppBundleIconURL(appBundlePath: String, fm: FileManager) -> URL? {
        let appURL = URL(fileURLWithPath: appBundlePath, isDirectory: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              var iconName = (plist["CFBundleIconFile"] as? String) ?? (plist["CFBundleIconName"] as? String),
              !iconName.isEmpty
        else { return nil }
        if !iconName.lowercased().hasSuffix(".icns") {
            iconName += ".icns"
        }
        let icnsURL = appURL.appendingPathComponent("Contents/Resources/\(iconName)")
        return fm.fileExists(atPath: icnsURL.path) ? icnsURL : nil
    }

    private static func dimensions(from data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0
        else { return nil }
        return (w, h)
    }
}

/// Pure-Swift, strictly read-only embedded ROM artwork extractor (PSP ISO-9660 `ICON0.PNG`/`PIC1.PNG`
/// and GameCube `opening.bnr` RGB5A3 96×32 banner). Never modifies ROM files.
public enum EmbeddedROMArtworkExtractor: Sendable {
    private static let sectorSize = 2048
    private static let maxExtractBytes = 8 * 1024 * 1024

    /// Reads an ISO-9660 Primary Volume Descriptor (sector 16) and traverses directory records to extract
    /// a file path like `"PSP_GAME/ICON0.PNG"` purely read-only.
    public static func extractISO9660File(fromISO isoURL: URL, path: String) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: isoURL) else { return nil }
        defer { try? fh.close() }

        // Read Primary Volume Descriptor at sector 16 (offset 32768)
        guard let pvd = readBytes(fh, offset: UInt64(16 * sectorSize), length: sectorSize),
              pvd.count == sectorSize,
              pvd[0] == 1,
              String(bytes: pvd[1...5], encoding: .ascii) == "CD001"
        else { return nil }

        // Root directory record starts at offset 156 inside PVD (34 bytes)
        let rootLBA = readUInt32LE(pvd, offset: 156 + 2)
        let rootSize = readUInt32LE(pvd, offset: 156 + 10)
        guard rootLBA > 0, rootSize > 0, rootSize <= 4 * 1024 * 1024 else { return nil }

        let components = path.split(separator: "/").map { String($0).uppercased() }
        guard !components.isEmpty else { return nil }

        var currentLBA = rootLBA
        var currentSize = rootSize

        for (idx, targetName) in components.enumerated() {
            let isFinal = idx == components.count - 1
            guard let dirData = readBytes(fh, offset: UInt64(currentLBA) * UInt64(sectorSize), length: Int(currentSize)) else {
                return nil
            }
            guard let record = findDirectoryRecord(in: dirData, named: targetName) else {
                return nil
            }
            let isDir = (record.flags & 0x02) != 0
            if isFinal {
                guard !isDir, record.size > 0, record.size <= UInt32(maxExtractBytes) else { return nil }
                return readBytes(fh, offset: UInt64(record.lba) * UInt64(sectorSize), length: Int(record.size))
            } else {
                guard isDir, record.size > 0, record.size <= 4 * 1024 * 1024 else { return nil }
                currentLBA = record.lba
                currentSize = record.size
            }
        }
        return nil
    }

    /// Extracts and decodes a GameCube ISO's `opening.bnr` (96×32 RGB5A3 tile-encoded banner) into PNG bytes.
    public static func extractGameCubeBannerPNG(fromISO isoURL: URL) -> Data? {
        guard let fh = try? FileHandle(forReadingFrom: isoURL) else { return nil }
        defer { try? fh.close() }

        // Verify GameCube disc magic `0xC2339F3D` at offset 0x1C and read FST offset/size at 0x424/0x428.
        guard let header = readBytes(fh, offset: 0, length: 0x440),
              header.count == 0x440,
              readUInt32BE(header, offset: 0x1C) == 0xC233_9F3D
        else { return nil }

        let fstOffset = UInt64(readUInt32BE(header, offset: 0x424))
        let fstSize = Int(readUInt32BE(header, offset: 0x428))
        guard fstOffset > 0, fstSize >= 12, fstSize <= 8 * 1024 * 1024,
              let fst = readBytes(fh, offset: fstOffset, length: fstSize),
              fst.count == fstSize,
              fst.count >= 12
        else { return nil }

        let entryCount = Int(readUInt32BE(fst, offset: 8))
        let (stringTableOffset, overflow) = entryCount.multipliedReportingOverflow(by: 12)
        guard !overflow, entryCount > 0, stringTableOffset > 0, stringTableOffset < fst.count else { return nil }

        for i in 1..<entryCount {
            let base = i * 12
            guard base + 12 <= fst.count else { break }
            let flags = fst[base]
            if flags != 0 { continue } // skip directories
            let nameOffset = Int(readUInt32BE(fst, offset: base) & 0x00FF_FFFF)
            guard let name = readCString(fst, offset: stringTableOffset + nameOffset),
                  name.lowercased() == "opening.bnr"
            else { continue }

            let fileOffset = UInt64(readUInt32BE(fst, offset: base + 4))
            let fileSize = Int(readUInt32BE(fst, offset: base + 8))
            guard fileSize >= 0x1820, fileSize <= 64 * 1024,
                  let bnr = readBytes(fh, offset: fileOffset, length: fileSize)
            else { return nil }

            return decodeGameCubeBannerToPNG(bnr)
        }
        return nil
    }

    /// Decodes GameCube `BNR1` / `BNR2` 96×32 RGB5A3 4×4-tiled pixel data (at offset `0x20`, length `0x1800`) to PNG.
    public static func decodeGameCubeBannerToPNG(_ bnrData: Data) -> Data? {
        guard bnrData.count >= 0x1820 else { return nil }
        let magic = String(bytes: bnrData[0..<4], encoding: .ascii)
        guard magic == "BNR1" || magic == "BNR2" else { return nil }

        let width = 96
        let height = 32
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var src = 0x20

        // GameCube RGB5A3 uses 4x4 pixel tiles across rows.
        for tileY in stride(from: 0, to: height, by: 4) {
            for tileX in stride(from: 0, to: width, by: 4) {
                for py in 0..<4 {
                    for px in 0..<4 {
                        guard src + 1 < bnrData.count else { return nil }
                        let pixel = (UInt16(bnrData[src]) << 8) | UInt16(bnrData[src + 1])
                        src += 2

                        let r, g, b, a: UInt8
                        if (pixel & 0x8000) != 0 {
                            // RGB555 opaque
                            let r5 = UInt8((pixel >> 10) & 0x1F)
                            let g5 = UInt8((pixel >> 5) & 0x1F)
                            let b5 = UInt8(pixel & 0x1F)
                            r = (r5 << 3) | (r5 >> 2)
                            g = (g5 << 3) | (g5 >> 2)
                            b = (b5 << 3) | (b5 >> 2)
                            a = 255
                        } else {
                            // ARGB3444
                            let a3 = UInt8((pixel >> 12) & 0x07)
                            let r4 = UInt8((pixel >> 8) & 0x0F)
                            let g4 = UInt8((pixel >> 4) & 0x0F)
                            let b4 = UInt8(pixel & 0x0F)
                            a = (a3 << 5) | (a3 << 2) | (a3 >> 1)
                            r = (r4 << 4) | r4
                            g = (g4 << 4) | g4
                            b = (b4 << 4) | b4
                        }

                        let dstIdx = ((tileY + py) * width + (tileX + px)) * 4
                        rgba[dstIdx] = r
                        rgba[dstIdx + 1] = g
                        rgba[dstIdx + 2] = b
                        rgba[dstIdx + 3] = a
                    }
                }
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cgImage = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              )
        else { return nil }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private struct ISODirRecord {
        let lba: UInt32
        let size: UInt32
        let flags: UInt8
    }

    private static func findDirectoryRecord(in dirData: Data, named targetUpper: String) -> ISODirRecord? {
        var offset = 0
        while offset < dirData.count {
            let recLen = Int(dirData[offset])
            if recLen == 0 {
                // Advance to next 2048-byte sector boundary
                let nextSector = ((offset / sectorSize) + 1) * sectorSize
                if nextSector >= dirData.count { break }
                offset = nextSector
                continue
            }
            guard offset + recLen <= dirData.count, recLen >= 34 else { break }
            let nameLen = Int(dirData[offset + 32])
            guard offset + 33 + nameLen <= offset + recLen else { break }

            let nameBytes = dirData[(offset + 33)..<(offset + 33 + nameLen)]
            if let rawName = String(bytes: nameBytes, encoding: .ascii) {
                let cleaned = rawName.split(separator: ";").first.map(String.init) ?? rawName
                if cleaned.uppercased() == targetUpper {
                    return ISODirRecord(
                        lba: readUInt32LE(dirData, offset: offset + 2),
                        size: readUInt32LE(dirData, offset: offset + 10),
                        flags: dirData[offset + 25]
                    )
                }
            }
            offset += recLen
        }
        return nil
    }

    private static func readBytes(_ fh: FileHandle, offset: UInt64, length: Int) -> Data? {
        guard length > 0 else { return nil }
        do {
            try fh.seek(toOffset: offset)
            return try fh.read(upToCount: length)
        } catch {
            return nil
        }
    }

    private static func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func readCString(_ data: Data, offset: Int) -> String? {
        guard offset >= 0, offset < data.count else { return nil }
        var end = offset
        while end < data.count && data[end] != 0 { end += 1 }
        return String(bytes: data[offset..<end], encoding: .utf8)
            ?? String(bytes: data[offset..<end], encoding: .isoLatin1)
    }
}

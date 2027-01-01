import CryptoKit
import Foundation

public struct ROMHashResult: Sendable, Equatable {
    public let raMD5: String
    public let platformSystem: PlatformSystem
    public let canonicalKey: String

    public init(raMD5: String, platformSystem: PlatformSystem) {
        self.raMD5 = raMD5.lowercased()
        self.platformSystem = platformSystem
        self.canonicalKey = "rom:\(platformSystem.rawValue):\(raMD5.lowercased())"
    }
}

public enum ROMHashError: Error, LocalizedError, Sendable {
    case fileNotFound(String)
    case unsupportedSystem(PlatformSystem)
    case compressedArchiveUnsupported(String)
    case unreadableROM(String)
    case invalidPSPISO(String)

    public var errorDescription: String? {
        switch self {
        case let .fileNotFound(path): return "ROM file not found at \(path)."
        case let .unsupportedSystem(sys): return "RetroAchievements hashing is not supported for \(sys.displayName)."
        case let .compressedArchiveUnsupported(ext): return "Unzip .\(ext) archives to a native ROM file before identifying RetroAchievements hashes."
        case let .unreadableROM(reason): return "Could not read ROM for hashing: \(reason)"
        case let .invalidPSPISO(reason): return "Could not locate PSP_GAME/PARAM.SFO and EBOOT.BIN in ISO: \(reason)"
        }
    }
}

/// Pure native Swift, read-only RetroAchievements (`rcheevos`-compatible) ROM hasher.
/// Streams files in 64 KiB chunks so large N64 cartridges or 1.5 GiB PSP ISOs use minimal memory.
public enum RetroAchievementsHasher: Sendable {
    private static let chunkSize = 65_536
    private static let n64MaxBytes: UInt64 = 64 * 1024 * 1024
    private static let compressedExtensions: Set<String> = ["zip", "7z", "rar", "gz", "xz", "tar", "chd"]

    public static func supports(system: PlatformSystem) -> Bool {
        switch system {
        case .nes, .snes, .n64, .gameBoy, .gameBoyColor, .gameBoyAdvance, .genesis, .masterSystem, .gameGear, .pcEngine, .psp:
            return true
        default:
            return false
        }
    }

    public static func hashROM(at romURL: URL, system: PlatformSystem) throws -> ROMHashResult {
        guard supports(system: system) else {
            throw ROMHashError.unsupportedSystem(system)
        }
        let ext = romURL.pathExtension.lowercased()
        if compressedExtensions.contains(ext) {
            throw ROMHashError.compressedArchiveUnsupported(ext)
        }
        guard FileManager.default.isReadableFile(atPath: romURL.path) else {
            throw ROMHashError.fileNotFound(romURL.path)
        }

        let digest: String
        switch system {
        case .nes:
            digest = try hashNES(at: romURL)
        case .snes:
            // Upstream `rcheevos` (`rc_hash_snes`): strip 512-byte copier header on an 8 KiB boundary (`size % 8192 == 512`).
            digest = try hashWithOptional512Header(at: romURL, boundary: 8192)
        case .pcEngine:
            // Upstream `rcheevos` (`rc_hash_pce`): strip 512-byte header when `size % 1024 == 512`.
            digest = try hashWithOptional512Header(at: romURL, boundary: 1024)
        case .n64:
            digest = try hashN64(at: romURL)
        case .gameBoy, .gameBoyColor, .gameBoyAdvance, .genesis, .masterSystem, .gameGear:
            // Upstream `rcheevos`: Master System hashes the whole file (no 512-byte header strip).
            digest = try hashRawStreaming(at: romURL, skipBytes: 0, maxBytes: nil)
        case .psp:
            digest = try hashPSPISO(at: romURL)
        default:
            throw ROMHashError.unsupportedSystem(system)
        }

        return ROMHashResult(raMD5: digest, platformSystem: system)
    }

    /// Reads the `DISC_ID` (e.g. `ULUS10336`) from a PSP ISO's `PSP_GAME/PARAM.SFO` read-only
    /// so Save Vault can scope `PSP/SAVEDATA` strictly to this title's save folders.
    public static func readPSPDiscID(fromISOAt url: URL) -> String? {
        guard url.pathExtension.lowercased() == "iso",
              FileManager.default.isReadableFile(atPath: url.path),
              let (_, sfoData, _) = try? readPSPISOEntries(at: url, loadSFOBytes: true),
              let sfoData else {
            return nil
        }
        return parseParamSFODiscID(from: sfoData)
    }

    /// Parses `DISC_ID` from a binary Sony PSF (`\0PSF`) `PARAM.SFO` buffer.
    public static func parseParamSFODiscID(from data: Data) -> String? {
        guard data.count >= 20,
              data[0] == 0x00, data[1] == 0x50, data[2] == 0x53, data[3] == 0x46 // "\0PSF"
        else { return nil }
        let keyTableStart = Int(readLE32(data, at: 8))
        let dataTableStart = Int(readLE32(data, at: 12))
        let entryCount = Int(readLE32(data, at: 16))
        guard keyTableStart >= 20, dataTableStart >= keyTableStart, entryCount > 0, entryCount <= 512 else {
            return nil
        }
        for i in 0..<entryCount {
            let entryOffset = 20 + i * 16
            guard entryOffset + 16 <= data.count else { break }
            let keyRelOffset = Int(UInt16(data[entryOffset]) | (UInt16(data[entryOffset + 1]) << 8))
            let dataLen = Int(readLE32(data, at: entryOffset + 4))
            let dataRelOffset = Int(readLE32(data, at: entryOffset + 12))

            let keyPos = keyTableStart + keyRelOffset
            guard keyPos < data.count else { continue }
            var keyEnd = keyPos
            while keyEnd < data.count && data[keyEnd] != 0 { keyEnd += 1 }
            let keyName = String(decoding: data[keyPos..<keyEnd], as: UTF8.self)
            guard keyName == "DISC_ID" else { continue }

            let valPos = dataTableStart + dataRelOffset
            guard dataLen > 0, valPos + dataLen <= data.count else { return nil }
            let rawVal = data[valPos..<(valPos + dataLen)]
            let trimmedBytes = rawVal.prefix(while: { $0 != 0 })
            let discID = String(decoding: trimmedBytes, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !discID.isEmpty,
                  discID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
                return nil
            }
            return discID
        }
        return nil
    }

    // MARK: - Cartridge Hashers

    /// NES (`rcheevos` v12.3.0 `rc_hash_nes`): skips ONLY the 16-byte `NES\x1A` iNES header (or 16-byte
    /// `FDS\x1A` Famicom Disk System header) and hashes the remaining payload (including any 512-byte trainer).
    private static func hashNES(at url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let header = try fh.read(upToCount: 16) ?? Data()
        let isINES = header.count >= 4
            && header[0] == 0x4E // 'N'
            && header[1] == 0x45 // 'E'
            && header[2] == 0x53 // 'S'
            && header[3] == 0x1A
        let isFDS = header.count >= 4
            && header[0] == 0x46 // 'F'
            && header[1] == 0x44 // 'D'
            && header[2] == 0x53 // 'S'
            && header[3] == 0x1A
        let skip: UInt64 = (isINES || isFDS) ? 16 : 0
        return try hashRawStreaming(at: url, skipBytes: skip, maxBytes: nil)
    }

    private static func hashWithOptional512Header(at url: URL, boundary: UInt64) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let skip: UInt64 = (fileSize > 512 && fileSize % boundary == 512) ? 512 : 0
        return try hashRawStreaming(at: url, skipBytes: skip, maxBytes: nil)
    }

    /// N64 (`rcheevos`): normalizes `.v64` (16-bit byte-swapped) and `.n64` (32-bit word-swapped)
    /// into big-endian `.z64` byte order with remainder buffering across arbitrary chunk sizes, capped at 64 MiB.
    private static func hashN64(at url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let magic = try fh.read(upToCount: 4) ?? Data()
        guard magic.count == 4 else {
            throw ROMHashError.unreadableROM("N64 ROM smaller than 4 bytes.")
        }
        try fh.seek(toOffset: 0)

        enum N64Order { case z64, v64, n64 }
        let order: N64Order
        if magic[0] == 0x37 && magic[1] == 0x80 && magic[2] == 0x40 && magic[3] == 0x12 {
            order = .v64
        } else if magic[0] == 0x40 && magic[1] == 0x12 && magic[2] == 0x37 && magic[3] == 0x80 {
            order = .n64
        } else {
            order = .z64
        }

        let unitSize: Int = {
            switch order {
            case .z64: return 1
            case .v64: return 2
            case .n64: return 4
            }
        }()

        var hasher = Insecure.MD5()
        var remaining = n64MaxBytes
        var carry: [UInt8] = []

        while remaining > 0 {
            let toRead = Int(min(UInt64(chunkSize), remaining))
            guard let chunk = try fh.read(upToCount: toRead), !chunk.isEmpty else { break }
            remaining -= UInt64(chunk.count)

            if order == .z64 {
                hasher.update(data: chunk)
                continue
            }

            var buf = carry
            buf.append(contentsOf: chunk)
            let alignedCount = buf.count - (buf.count % unitSize)
            if alignedCount > 0 {
                switch order {
                case .v64:
                    var i = 0
                    while i < alignedCount {
                        buf.swapAt(i, i + 1)
                        i += 2
                    }
                case .n64:
                    var i = 0
                    while i < alignedCount {
                        buf.swapAt(i, i + 3)
                        buf.swapAt(i + 1, i + 2)
                        i += 4
                    }
                case .z64:
                    break
                }
                hasher.update(data: buf[0..<alignedCount])
            }
            carry = alignedCount < buf.count ? Array(buf[alignedCount...]) : []
        }

        if !carry.isEmpty {
            hasher.update(data: carry)
        }
        return hexDigest(hasher.finalize())
    }

    private static func hashRawStreaming(at url: URL, skipBytes: UInt64, maxBytes: UInt64?) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        if skipBytes > 0 {
            try fh.seek(toOffset: skipBytes)
        }
        var hasher = Insecure.MD5()
        var remaining = maxBytes ?? UInt64.max
        while remaining > 0 {
            let toRead = Int(min(UInt64(chunkSize), remaining))
            guard let chunk = try fh.read(upToCount: toRead), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            if maxBytes != nil {
                remaining -= UInt64(chunk.count)
            }
        }
        return hexDigest(hasher.finalize())
    }

    // MARK: - PSP ISO-9660 Hasher (`PARAM.SFO` || `EBOOT.BIN`)

    private struct ISOEntry {
        let lba: UInt32
        let size: UInt32
        let isDirectory: Bool
    }

    private static func readPSPISOEntries(
        at url: URL,
        loadSFOBytes: Bool
    ) throws -> (paramSFO: ISOEntry, sfoBytes: Data?, eboot: ISOEntry) {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let sectorSize: UInt64 = 2048
        guard fileSize >= sectorSize * 17 else {
            throw ROMHashError.invalidPSPISO("File is smaller than an ISO-9660 Primary Volume Descriptor.")
        }

        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        func readBytes(offset: UInt64, length: Int) throws -> Data {
            guard length >= 0, offset <= fileSize, UInt64(length) <= fileSize - offset else {
                throw ROMHashError.invalidPSPISO("Out-of-bounds ISO read at offset \(offset).")
            }
            try fh.seek(toOffset: offset)
            return try fh.read(upToCount: length) ?? Data()
        }

        let pvd = try readBytes(offset: 16 * sectorSize, length: Int(sectorSize))
        guard pvd.count == Int(sectorSize),
              pvd[0] == 1,
              pvd[1] == 0x43, pvd[2] == 0x44, pvd[3] == 0x30, pvd[4] == 0x30, pvd[5] == 0x31
        else {
            throw ROMHashError.invalidPSPISO("Missing ISO-9660 CD001 Primary Volume Descriptor.")
        }

        let rootRecordOffset = 156
        let rootLBA = readLE32(pvd, at: rootRecordOffset + 2)
        let rootSize = readLE32(pvd, at: rootRecordOffset + 10)
        guard rootSize > 0, rootSize <= 4 * 1024 * 1024 else {
            throw ROMHashError.invalidPSPISO("Invalid ISO root directory extent.")
        }

        func findChild(named target: String, inDirLBA lba: UInt32, size: UInt32) throws -> ISOEntry? {
            guard size <= 8 * 1024 * 1024 else {
                throw ROMHashError.invalidPSPISO("Directory extent exceeds safety cap.")
            }
            let dirData = try readBytes(offset: UInt64(lba) * sectorSize, length: Int(size))
            let upperTarget = target.uppercased()
            var pos = 0
            while pos < dirData.count {
                let recLen = Int(dirData[pos])
                if recLen == 0 {
                    let nextSector = ((pos / Int(sectorSize)) + 1) * Int(sectorSize)
                    if nextSector <= pos || nextSector >= dirData.count { break }
                    pos = nextSector
                    continue
                }
                guard pos + recLen <= dirData.count, recLen >= 34 else { break }
                let entryLBA = readLE32(dirData, at: pos + 2)
                let entrySize = readLE32(dirData, at: pos + 10)
                let flags = dirData[pos + 25]
                let nameLen = Int(dirData[pos + 32])
                guard 33 + nameLen <= recLen else {
                    pos += recLen
                    continue
                }
                let nameSlice = dirData[(pos + 33)..<(pos + 33 + nameLen)]
                let rawName = String(decoding: nameSlice, as: UTF8.self)
                    .split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                if rawName.uppercased() == upperTarget {
                    return ISOEntry(lba: entryLBA, size: entrySize, isDirectory: (flags & 0x02) != 0)
                }
                pos += recLen
            }
            return nil
        }

        guard let pspGame = try findChild(named: "PSP_GAME", inDirLBA: rootLBA, size: rootSize),
              pspGame.isDirectory else {
            throw ROMHashError.invalidPSPISO("Missing PSP_GAME directory.")
        }
        guard let paramSFO = try findChild(named: "PARAM.SFO", inDirLBA: pspGame.lba, size: pspGame.size),
              !paramSFO.isDirectory else {
            throw ROMHashError.invalidPSPISO("Missing PSP_GAME/PARAM.SFO.")
        }
        guard let sysDir = try findChild(named: "SYSDIR", inDirLBA: pspGame.lba, size: pspGame.size),
              sysDir.isDirectory else {
            throw ROMHashError.invalidPSPISO("Missing PSP_GAME/SYSDIR.")
        }
        guard let eboot = try findChild(named: "EBOOT.BIN", inDirLBA: sysDir.lba, size: sysDir.size),
              !eboot.isDirectory else {
            throw ROMHashError.invalidPSPISO("Missing PSP_GAME/SYSDIR/EBOOT.BIN.")
        }

        var sfoData: Data?
        if loadSFOBytes && paramSFO.size <= 1024 * 1024 {
            sfoData = try readBytes(offset: UInt64(paramSFO.lba) * sectorSize, length: Int(paramSFO.size))
        }
        return (paramSFO, sfoData, eboot)
    }

    /// PSP ISO (`rcheevos`): MD5 of `PSP_GAME/PARAM.SFO` bytes concatenated with `PSP_GAME/SYSDIR/EBOOT.BIN` bytes.
    private static func hashPSPISO(at url: URL) throws -> String {
        let (paramSFO, _, eboot) = try readPSPISOEntries(at: url, loadSFOBytes: false)
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let sectorSize: UInt64 = 2048

        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        var hasher = Insecure.MD5()
        for entry in [paramSFO, eboot] {
            var remaining = UInt64(entry.size)
            let cursor = UInt64(entry.lba) * sectorSize
            guard cursor <= fileSize, remaining <= fileSize - cursor else {
                throw ROMHashError.invalidPSPISO("Extent exceeds ISO size.")
            }
            try fh.seek(toOffset: cursor)
            while remaining > 0 {
                let toRead = Int(min(remaining, UInt64(chunkSize)))
                guard let chunk = try fh.read(upToCount: toRead), !chunk.isEmpty else {
                    throw ROMHashError.invalidPSPISO("Unexpected EOF while streaming PSP ISO.")
                }
                hasher.update(data: chunk)
                remaining -= UInt64(chunk.count)
            }
        }
        return hexDigest(hasher.finalize())
    }

    private static func readLE32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func hexDigest(_ digest: Insecure.MD5Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}

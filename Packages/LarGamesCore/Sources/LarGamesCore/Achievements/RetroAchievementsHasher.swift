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
    case unreadableROM(String)
    case invalidPSPISO(String)

    public var errorDescription: String? {
        switch self {
        case let .fileNotFound(path): return "ROM file not found at \(path)."
        case let .unsupportedSystem(sys): return "RetroAchievements hashing is not supported for \(sys.displayName)."
        case let .unreadableROM(reason): return "Could not read ROM for hashing: \(reason)"
        case let .invalidPSPISO(reason): return "Could not locate PSP_GAME/PARAM.SFO and EBOOT.BIN in ISO: \(reason)"
        }
    }
}

/// Pure native Swift, read-only RetroAchievements (`rcheevos`-compatible) ROM hasher.
/// Streams files in 64 KiB chunks so large N64 cartridges or 1.5 GiB PSP ISOs use minimal memory.
public enum RetroAchievementsHasher: Sendable {
    private static let chunkSize = 65_536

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
        guard FileManager.default.isReadableFile(atPath: romURL.path) else {
            throw ROMHashError.fileNotFound(romURL.path)
        }

        let digest: String
        switch system {
        case .nes:
            digest = try hashNES(at: romURL)
        case .snes, .masterSystem, .pcEngine:
            digest = try hashWithOptional512Header(at: romURL)
        case .n64:
            digest = try hashN64(at: romURL)
        case .gameBoy, .gameBoyColor, .gameBoyAdvance, .genesis, .gameGear:
            digest = try hashRawStreaming(at: romURL, skipBytes: 0)
        case .psp:
            digest = try hashPSPISO(at: romURL)
        default:
            throw ROMHashError.unsupportedSystem(system)
        }

        return ROMHashResult(raMD5: digest, platformSystem: system)
    }

    // MARK: - Cartridge Hashers

    /// NES (`rcheevos`): skips 16-byte `NES\x1A` iNES header if present.
    private static func hashNES(at url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let header = try fh.read(upToCount: 16) ?? Data()
        let isINES = header.count >= 4
            && header[0] == 0x4E // 'N'
            && header[1] == 0x45 // 'E'
            && header[2] == 0x53 // 'S'
            && header[3] == 0x1A
        let skip: UInt64 = isINES ? 16 : 0
        return try hashRawStreaming(at: url, skipBytes: skip)
    }

    /// SNES / SMS / PCE (`rcheevos`): skips 512-byte copier header when `fileSize % 1024 == 512`.
    private static func hashWithOptional512Header(at url: URL) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let skip: UInt64 = (fileSize > 512 && fileSize % 1024 == 512) ? 512 : 0
        return try hashRawStreaming(at: url, skipBytes: skip)
    }

    /// N64 (`rcheevos`): normalizes `.v64` (16-bit byte-swapped) and `.n64` (32-bit word-swapped)
    /// into big-endian `.z64` byte order on the fly before MD5.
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

        var hasher = Insecure.MD5()
        while let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty {
            switch order {
            case .z64:
                hasher.update(data: chunk)
            case .v64:
                var swapped = [UInt8](chunk)
                let limit = swapped.count - (swapped.count % 2)
                var i = 0
                while i < limit {
                    swapped.swapAt(i, i + 1)
                    i += 2
                }
                hasher.update(data: swapped)
            case .n64:
                var swapped = [UInt8](chunk)
                let limit = swapped.count - (swapped.count % 4)
                var i = 0
                while i < limit {
                    swapped.swapAt(i, i + 3)
                    swapped.swapAt(i + 1, i + 2)
                    i += 4
                }
                hasher.update(data: swapped)
            }
        }
        return hexDigest(hasher.finalize())
    }

    private static func hashRawStreaming(at url: URL, skipBytes: UInt64) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        if skipBytes > 0 {
            try fh.seek(toOffset: skipBytes)
        }
        var hasher = Insecure.MD5()
        while let chunk = try fh.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hexDigest(hasher.finalize())
    }

    // MARK: - PSP ISO-9660 Hasher (`PARAM.SFO` || `EBOOT.BIN`)

    private struct ISOEntry {
        let lba: UInt32
        let size: UInt32
        let isDirectory: Bool
    }

    /// PSP ISO (`rcheevos`): MD5 of `PSP_GAME/PARAM.SFO` bytes concatenated with `PSP_GAME/SYSDIR/EBOOT.BIN` bytes.
    private static func hashPSPISO(at url: URL) throws -> String {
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

        // Primary Volume Descriptor at sector 16 (byte offset 32768)
        let pvd = try readBytes(offset: 16 * sectorSize, length: Int(sectorSize))
        guard pvd.count == Int(sectorSize),
              pvd[0] == 1,
              pvd[1] == 0x43, pvd[2] == 0x44, pvd[3] == 0x30, pvd[4] == 0x30, pvd[5] == 0x31 // "CD001"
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
                    // Advance to next 2048-byte sector boundary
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

        var hasher = Insecure.MD5()
        // Stream PARAM.SFO then EBOOT.BIN in 64 KiB chunks
        for entry in [paramSFO, eboot] {
            var remaining = UInt64(entry.size)
            var cursor = UInt64(entry.lba) * sectorSize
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
                cursor += UInt64(chunk.count)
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

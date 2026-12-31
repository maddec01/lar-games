import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ArtworkDiskCacheError: Error, LocalizedError, Sendable, Equatable {
    case unreadableImageData
    case fileTooLarge(Int)
    case notARegularFile
    case pathEscapesCacheRoot
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableImageData:
            return "The selected image could not be decoded as a valid picture."
        case let .fileTooLarge(limitMB):
            return "The selected image exceeds the \(limitMB) MB import limit."
        case .notARegularFile:
            return "Please choose an image file rather than a folder."
        case .pathEscapesCacheRoot:
            return "Blocked artwork cache path outside ArtworkCache directory."
        case let .writeFailed(msg):
            return "Could not save cached artwork: \(msg)"
        }
    }
}

public struct CachedArtworkEntry: Sendable, Equatable {
    public let relativePath: String
    public let absolutePath: String
    public let width: Int
    public let height: Int
    public let sha256: String
    public let byteCount: Int
}

/// Strictly local bounded disk cache at `~/Library/Application Support/Lar Games/ArtworkCache/` (never iCloud).
/// Downsamples images on store via `CGImageSourceCreateThumbnailAtIndex` to display-appropriate pixel budgets,
/// writes content-addressed files atomically, and enforces a configurable LRU byte budget.
public actor ArtworkDiskCache {
    public let rootDirectory: URL
    public let maxBytes: Int64

    public init(
        rootDirectory: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory,
        maxBytes: Int64 = 512 * 1024 * 1024
    ) {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.maxBytes = max(1024, maxBytes)
    }

    public static func maxPixelDimension(for slot: ArtworkSlot) -> Int {
        switch slot {
        case .cover: return 900
        case .hero: return 1920
        case .logo: return 900
        case .icon: return 512
        }
    }

    /// Validates, downsamples, and stores raw image bytes in `ArtworkCache/<bucket>/<sha256>.<ext>`.
    /// Preserves alpha transparency (PNG) for logos, icons, and images with alpha; uses high-quality JPEG
    /// for opaque covers/heroes to keep disk footprint tiny.
    public func storeImageData(
        _ rawData: Data,
        slot: ArtworkSlot,
        isUserOverride: Bool = false,
        protectedRelativePaths: Set<String> = []
    ) throws -> CachedArtworkEntry {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let origW = props[kCGImagePropertyPixelWidth] as? Int,
              let origH = props[kCGImagePropertyPixelHeight] as? Int,
              origW > 0, origH > 0
        else {
            throw ArtworkDiskCacheError.unreadableImageData
        }

        let maxDim = Self.maxPixelDimension(for: slot)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxDim, max(origW, origH)),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ArtworkDiskCacheError.unreadableImageData
        }

        let needsPNG = (slot == .logo || slot == .icon || Self.imageHasAlpha(cgImage))
        let utType: UTType = needsPNG ? .png : .jpeg
        let ext = needsPNG ? "png" : "jpg"

        let encodedData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(encodedData, utType.identifier as CFString, 1, nil) else {
            throw ArtworkDiskCacheError.writeFailed("Could not create image encoder.")
        }
        var destProps: [CFString: Any] = [:]
        if !needsPNG {
            destProps[kCGImageDestinationLossyCompressionQuality] = 0.88
        }
        CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ArtworkDiskCacheError.writeFailed("Could not finalize encoded image.")
        }

        let finalData = encodedData as Data
        let digest = SHA256.hash(data: finalData).map { String(format: "%02x", $0) }.joined()
        let bucket = isUserOverride ? "custom/\(slot.rawValue)" : slot.rawValue
        let relativePath = "\(bucket)/\(digest).\(ext)"
        let destinationURL = try resolveSafeURL(forRelativePath: relativePath)

        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: destinationURL.path) {
            try finalData.write(to: destinationURL, options: .atomic)
        } else {
            // Touch mtime so LRU recognizes active reuse.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destinationURL.path)
        }

        var protected = protectedRelativePaths
        protected.insert(relativePath)
        evictIfNeeded(protectedRelativePaths: protected)

        return CachedArtworkEntry(
            relativePath: relativePath,
            absolutePath: destinationURL.path,
            width: cgImage.width,
            height: cgImage.height,
            sha256: digest,
            byteCount: finalData.count
        )
    }

    /// Reads an image file from disk (rejecting folders, oversized files, and unreadable images)
    /// and caches a downsampled copy.
    public func storeImageFile(
        at url: URL,
        slot: ArtworkSlot,
        isUserOverride: Bool = false,
        protectedRelativePaths: Set<String> = []
    ) throws -> CachedArtworkEntry {
        let maxImportBytes = 50 * 1024 * 1024
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw ArtworkDiskCacheError.notARegularFile
        }
        if let fileSize = values.fileSize, fileSize > maxImportBytes {
            throw ArtworkDiskCacheError.fileTooLarge(maxImportBytes / (1024 * 1024))
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maxImportBytes else {
            throw ArtworkDiskCacheError.fileTooLarge(maxImportBytes / (1024 * 1024))
        }
        return try storeImageData(
            data,
            slot: slot,
            isUserOverride: isUserOverride,
            protectedRelativePaths: protectedRelativePaths
        )
    }

    /// Resolves a relative path strictly inside `rootDirectory`, rejecting traversal (`..`) or symlinks escaping root.
    public func resolveSafeURL(forRelativePath relativePath: String) throws -> URL {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else {
            throw ArtworkDiskCacheError.pathEscapesCacheRoot
        }
        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let candidate = canonicalRoot.appendingPathComponent(relativePath).standardizedFileURL
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard candidate.path.hasPrefix(rootPrefix), resolvedCandidate.path.hasPrefix(rootPrefix) else {
            throw ArtworkDiskCacheError.pathEscapesCacheRoot
        }
        return resolvedCandidate
    }

    /// Computes total disk bytes currently stored inside `ArtworkCache/`.
    public func totalDiskUsageBytes() -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }
            total += Int64(size)
        }
        return total
    }

    /// Removes cached automated artwork while preserving user-selected custom overrides (`custom/`)
    /// unless `includeUserOverrides` is explicitly true.
    public func clearCache(includeUserOverrides: Bool = false) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return }
        if includeUserOverrides {
            try fm.removeItem(at: rootDirectory)
            return
        }
        let entries = try fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil)
        for entry in entries where entry.lastPathComponent != "custom" {
            try? fm.removeItem(at: entry)
        }
    }

    /// Enforces `maxBytes` using oldest-mtime-first LRU eviction, skipping `custom/` overrides and `protectedRelativePaths`.
    public func evictIfNeeded(protectedRelativePaths: Set<String> = []) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path),
              let enumerator = fm.enumerator(
                at: rootDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
              )
        else { return }

        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        struct DiskItem {
            let url: URL
            let relativePath: String
            let size: Int64
            let modDate: Date
            let isProtected: Bool
        }

        var items: [DiskItem] = []
        var total: Int64 = 0

        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }

            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            let rel = resolved.hasPrefix(rootPrefix) ? String(resolved.dropFirst(rootPrefix.count)) : fileURL.lastPathComponent
            let isCustom = rel.hasPrefix("custom/")
            let isProtected = isCustom || protectedRelativePaths.contains(rel)
            let size64 = Int64(size)
            total += size64
            items.append(DiskItem(
                url: fileURL,
                relativePath: rel,
                size: size64,
                modDate: values.contentModificationDate ?? .distantPast,
                isProtected: isProtected
            ))
        }

        guard total > maxBytes else { return }
        let evictable = items.filter { !$0.isProtected }.sorted { $0.modDate < $1.modDate }
        for item in evictable where total > maxBytes {
            if (try? fm.removeItem(at: item.url)) != nil {
                total -= item.size
            }
        }
    }

    private static func imageHasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        default:
            return false
        }
    }
}

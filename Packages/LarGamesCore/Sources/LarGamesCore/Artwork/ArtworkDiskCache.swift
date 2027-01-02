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
            return "Blocked an unsafe artwork cache path."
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
    /// Any automated cache relative paths evicted to stay within `maxBytes`, so the caller can clear
    /// their `local_cache_path` in SQLite immediately.
    public let evictedRelativePaths: Set<String>

    public init(
        relativePath: String,
        absolutePath: String,
        width: Int,
        height: Int,
        sha256: String,
        byteCount: Int,
        evictedRelativePaths: Set<String> = []
    ) {
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.width = width
        self.height = height
        self.sha256 = sha256
        self.byteCount = byteCount
        self.evictedRelativePaths = evictedRelativePaths
    }
}

public struct ArtworkCacheDiskUsage: Sendable, Equatable {
    public let automatedBytes: Int64
    public let customOverrideBytes: Int64
    public var totalBytes: Int64 { automatedBytes + customOverrideBytes }

    public init(automatedBytes: Int64, customOverrideBytes: Int64) {
        self.automatedBytes = automatedBytes
        self.customOverrideBytes = customOverrideBytes
    }
}

/// Strictly local bounded disk cache at `~/Library/Application Support/Lar Games/ArtworkCache/` (never iCloud).
/// Downsamples images on store via `CGImageSourceCreateThumbnailAtIndex` to display-appropriate pixel budgets,
/// writes content-addressed files atomically, validates every ancestor component against symlink escapes,
/// reclaims unreferenced custom overrides, and enforces `maxBytes` across automated cache entries.
public actor ArtworkDiskCache {
    public let rootDirectory: URL
    public let storageAnchorRoot: URL?
    public let maxBytes: Int64

    public init(
        rootDirectory: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory,
        storageAnchorRoot: URL? = nil,
        maxBytes: Int64 = 512 * 1024 * 1024
    ) {
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.storageAnchorRoot = storageAnchorRoot?.standardizedFileURL
        self.maxBytes = max(1024, maxBytes)
    }

    /// Ensures `rootDirectory` is not a symbolic link and (when `storageAnchorRoot` is set) stays
    /// strictly inside `storageAnchorRoot` so tampered external drives can never redirect cache writes
    /// or destructive clears/evictions outside the user's storage root.
    private func verifyCacheRootConfinement() throws {
        guard ConfigFileWriter.isRealNonSymlinkEntry(at: rootDirectory) else {
            throw ArtworkDiskCacheError.pathEscapesCacheRoot
        }
        if let anchor = storageAnchorRoot {
            do {
                try ConfigFileWriter.verifyContainedDirectory(rootDirectory, inside: anchor)
            } catch {
                throw ArtworkDiskCacheError.pathEscapesCacheRoot
            }
        }
    }

    /// Copies user-chosen custom artwork overrides (`custom/<slot>/...`) from `oldCacheRoot` to
    /// `newCacheRoot` with strict symlink confinement so switching App Storage Location preserves
    /// all custom covers, heroes, logos, and icons without breaking SQLite relative paths.
    @discardableResult
    public static func migrateCustomOverrides(
        from oldCacheRoot: URL,
        to newCacheRoot: URL,
        oldAnchor: URL,
        newAnchor: URL
    ) throws -> Int {
        let fm = FileManager.default
        let oldCustom = oldCacheRoot.appendingPathComponent("custom", isDirectory: true)
        guard fm.fileExists(atPath: oldCustom.path) else { return 0 }
        try ConfigFileWriter.verifyContainedDirectory(oldCacheRoot, inside: oldAnchor)
        try ConfigFileWriter.verifyContainedDirectory(oldCustom, inside: oldAnchor)
        let newCustom = newCacheRoot.appendingPathComponent("custom", isDirectory: true)
        try ConfigFileWriter.ensureContainedDirectory(newCustom, inside: newAnchor)

        guard let enumerator = fm.enumerator(
            at: oldCustom,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        let oldCustomCanon = oldCustom.resolvingSymlinksInPath().standardizedFileURL.path
        let oldPrefix = oldCustomCanon.hasSuffix("/") ? oldCustomCanon : oldCustomCanon + "/"
        var copied = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink != true,
                  vals.isRegularFile == true
            else { continue }
            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(oldPrefix) else { continue }
            let rel = String(resolved.dropFirst(oldPrefix.count))
            let destURL = newCustom.appendingPathComponent(rel)
            if !fm.fileExists(atPath: destURL.path) {
                let data = try Data(contentsOf: fileURL)
                try ConfigFileWriter.writeAtomically(data, to: destURL, inside: newAnchor)
                copied += 1
            }
        }
        return copied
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
        try verifyCacheRootConfinement()
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            throw ArtworkDiskCacheError.unreadableImageData
        }
        let imageCount = CGImageSourceGetCount(source)
        guard imageCount > 0 else {
            throw ArtworkDiskCacheError.unreadableImageData
        }

        // Select the highest-resolution frame (essential for multi-resolution `.icns` bundles).
        var bestIndex = 0
        var origW = 0
        var origH = 0
        var bestArea = 0
        for idx in 0..<imageCount {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, idx, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int,
               w > 0, h > 0, w * h > bestArea {
                bestIndex = idx
                origW = w
                origH = h
                bestArea = w * h
            }
        }
        guard origW > 0, origH > 0 else {
            throw ArtworkDiskCacheError.unreadableImageData
        }

        let maxDim = Self.maxPixelDimension(for: slot)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxDim, max(origW, origH)),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary) else {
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
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        // Re-verify confinement after directory creation before writing bytes.
        let verifiedDestination = try resolveSafeURL(forRelativePath: relativePath)
        if !fm.fileExists(atPath: verifiedDestination.path) {
            try finalData.write(to: verifiedDestination, options: .atomic)
        } else {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: verifiedDestination.path)
        }

        let evicted = evictIfNeeded(
            protectedRelativePaths: protectedRelativePaths,
            justStoredRelativePath: relativePath
        )

        return CachedArtworkEntry(
            relativePath: relativePath,
            absolutePath: verifiedDestination.path,
            width: cgImage.width,
            height: cgImage.height,
            sha256: digest,
            byteCount: finalData.count,
            evictedRelativePaths: evicted
        )
    }

    /// Reads an image file from disk (resolving symlinks to regular image files while rejecting folders,
    /// oversized files, and unreadable images) and caches a downsampled copy.
    public func storeImageFile(
        at url: URL,
        slot: ArtworkSlot,
        isUserOverride: Bool = false,
        protectedRelativePaths: Set<String> = []
    ) throws -> CachedArtworkEntry {
        let maxImportBytes = 50 * 1024 * 1024
        let resolvedURL = url.resolvingSymlinksInPath()
        let values = try resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw ArtworkDiskCacheError.notARegularFile
        }
        if let fileSize = values.fileSize, fileSize > maxImportBytes {
            throw ArtworkDiskCacheError.fileTooLarge(maxImportBytes / (1024 * 1024))
        }
        let data = try Data(contentsOf: resolvedURL, options: .mappedIfSafe)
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

    /// Resolves a relative path strictly inside `rootDirectory`, rejecting traversal (`..`), absolute paths,
    /// and any symlinked intermediate directory or target file escaping `rootDirectory` (even when the final
    /// file does not yet exist on disk).
    public func resolveSafeURL(forRelativePath relativePath: String) throws -> URL {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/") else {
            throw ArtworkDiskCacheError.pathEscapesCacheRoot
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty else {
            throw ArtworkDiskCacheError.pathEscapesCacheRoot
        }
        for comp in components {
            if comp.isEmpty || comp == "." || comp == ".." {
                throw ArtworkDiskCacheError.pathEscapesCacheRoot
            }
        }

        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let fm = FileManager.default

        // Walk each path component from root downward so any symlinked parent or leaf
        // (including dangling symlinks) is caught BEFORE a new child file is created under it.
        var current = canonicalRoot
        for comp in components {
            current = current.appendingPathComponent(comp)
            if let attrs = try? fm.attributesOfItem(atPath: current.path) {
                if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                    throw ArtworkDiskCacheError.pathEscapesCacheRoot
                }
                let resolved = current.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPrefix) else {
                    throw ArtworkDiskCacheError.pathEscapesCacheRoot
                }
                current = resolved
            } else {
                let standardized = current.standardizedFileURL
                guard standardized.path.hasPrefix(rootPrefix) else {
                    throw ArtworkDiskCacheError.pathEscapesCacheRoot
                }
            }
        }
        return current.standardizedFileURL
    }

    /// Computes disk bytes split between automated cache files and active custom overrides.
    /// Pass `activeCustomPaths: nil` to classify all `custom/` files as custom; pass an explicit set
    /// (including `[]`) to count orphaned `custom/` files as reclaimable automated bytes.
    public func diskUsageSummary(activeCustomPaths: Set<String>? = nil) -> ArtworkCacheDiskUsage {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else {
            return ArtworkCacheDiskUsage(automatedBytes: 0, customOverrideBytes: 0)
        }
        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ArtworkCacheDiskUsage(automatedBytes: 0, customOverrideBytes: 0)
        }

        var automated: Int64 = 0
        var custom: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }
            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(rootPrefix) else { continue }
            let rel = String(resolved.dropFirst(rootPrefix.count))
            let isActiveCustom = rel.hasPrefix("custom/") && (activeCustomPaths?.contains(rel) ?? true)
            if isActiveCustom {
                custom += Int64(size)
            } else {
                automated += Int64(size)
            }
        }
        return ArtworkCacheDiskUsage(automatedBytes: automated, customOverrideBytes: custom)
    }

    public func totalDiskUsageBytes() -> Int64 {
        diskUsageSummary().totalBytes
    }

    /// Removes a specific cached file strictly inside `rootDirectory` if no longer referenced.
    public func removeFileIfPresent(relativePath: String) {
        guard (try? verifyCacheRootConfinement()) != nil else { return }
        guard let safeURL = try? resolveSafeURL(forRelativePath: relativePath) else { return }
        try? FileManager.default.removeItem(at: safeURL)
    }

    /// Removes all automated cached artwork AND any orphaned/unreferenced files inside `custom/`,
    /// preserving active referenced custom overrides unless `includeUserOverrides` is true.
    public func clearCache(
        includeUserOverrides: Bool = false,
        activeCustomRelativePaths: Set<String> = []
    ) throws {
        try verifyCacheRootConfinement()
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return }
        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        if includeUserOverrides {
            let entries = try fm.contentsOfDirectory(at: canonicalRoot, includingPropertiesForKeys: nil)
            for entry in entries {
                try? fm.removeItem(at: entry)
            }
            return
        }

        let topEntries = try fm.contentsOfDirectory(at: canonicalRoot, includingPropertiesForKeys: [.isSymbolicLinkKey])
        for entry in topEntries {
            let isSymlink = (try? entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            if isSymlink {
                // Remove stray symlinks without following them outside cache root.
                try? fm.removeItem(at: entry)
                continue
            }
            if entry.lastPathComponent != "custom" {
                try? fm.removeItem(at: entry)
            }
        }

        // Reclaim orphaned files inside `custom/` that are no longer referenced in SQLite.
        let customDir = canonicalRoot.appendingPathComponent("custom", isDirectory: true)
        if fm.fileExists(atPath: customDir.path),
           let enumerator = fm.enumerator(
            at: customDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
           ) {
            for case let fileURL as URL in enumerator {
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                    continue
                }
                if values.isSymbolicLink == true {
                    try? fm.removeItem(at: fileURL)
                    continue
                }
                guard values.isRegularFile == true else { continue }
                let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved.hasPrefix(rootPrefix) else { continue }
                let rel = String(resolved.dropFirst(rootPrefix.count))
                if !activeCustomRelativePaths.contains(rel) {
                    try? fm.removeItem(at: fileURL)
                }
            }
        }
    }

    /// Enforces `maxBytes` across automated cache entries using oldest-mtime-first LRU eviction:
    /// 1. First evicts all unreferenced files (including detached/orphaned `custom/` files).
    /// 2. If automated files still exceed `maxBytes`, evicts the oldest referenced automated files
    ///    (never evicting `justStoredRelativePath` or active referenced `custom/` overrides) and
    ///    returns their relative paths so SQLite clears their `local_cache_path`.
    @discardableResult
    public func evictIfNeeded(
        protectedRelativePaths: Set<String> = [],
        justStoredRelativePath: String? = nil
    ) -> Set<String> {
        guard (try? verifyCacheRootConfinement()) != nil else { return [] }
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootDirectory.path) else { return [] }
        let canonicalRoot = rootDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        struct DiskItem {
            let url: URL
            let relativePath: String
            let size: Int64
            let modDate: Date
            let isReferenced: Bool
            let isCustom: Bool
            let isJustStored: Bool
        }

        var items: [DiskItem] = []
        var automatedTotal: Int64 = 0

        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }

            let resolved = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(rootPrefix) else { continue }
            let rel = String(resolved.dropFirst(rootPrefix.count))
            let isCustom = rel.hasPrefix("custom/")
            let isJustStored = (rel == justStoredRelativePath)
            let isReferenced = isJustStored || protectedRelativePaths.contains(rel)
            let size64 = Int64(size)

            if !(isCustom && isReferenced) {
                automatedTotal += size64
            }
            items.append(DiskItem(
                url: fileURL,
                relativePath: rel,
                size: size64,
                modDate: values.contentModificationDate ?? .distantPast,
                isReferenced: isReferenced,
                isCustom: isCustom,
                isJustStored: isJustStored
            ))
        }

        var evictedPaths: Set<String> = []

        // Always reclaim unreferenced orphaned files first when over budget (or any orphaned custom files).
        let unreferenced = items
            .filter { !$0.isReferenced && !$0.isJustStored }
            .sorted { $0.modDate < $1.modDate }
        for item in unreferenced where automatedTotal > maxBytes || item.isCustom {
            if (try? fm.removeItem(at: item.url)) != nil {
                automatedTotal -= item.size
                evictedPaths.insert(item.relativePath)
            }
        }

        // If automated cache STILL exceeds `maxBytes`, evict oldest referenced automated files
        // (preserving active `custom/` overrides and `justStoredRelativePath`).
        if automatedTotal > maxBytes {
            let evictableAutomated = items
                .filter { $0.isReferenced && !$0.isCustom && !$0.isJustStored }
                .sorted { $0.modDate < $1.modDate }
            for item in evictableAutomated where automatedTotal > maxBytes {
                if (try? fm.removeItem(at: item.url)) != nil {
                    automatedTotal -= item.size
                    evictedPaths.insert(item.relativePath)
                }
            }
        }

        return evictedPaths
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

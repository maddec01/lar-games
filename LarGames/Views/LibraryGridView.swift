import AppKit
import ImageIO
import LarGamesCore
import SwiftUI

/// Lightweight local-file image loader with bounded NSCache, asynchronous header-only aspect probing,
/// and CGImageSource downsampling. Never performs synchronous disk I/O on the main thread during layout.
final class LocalImageCache: @unchecked Sendable {
    static let shared = LocalImageCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 250
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    private let aspectCache = NSCache<NSString, NSNumber>()

    /// Pure lexical, zero-disk-I/O path resolver safe for SwiftUI `body` layout & task-ID keys.
    /// Rejects absolute or traversal `localCachePath` strings; full symlink-resolved confinement and
    /// disk-existence fallback run off the main thread inside `resolveVerifiedPathOffMainThread`.
    static func resolveLocalPath(
        for record: GameArtworkRecord?,
        cacheRoot: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory
    ) -> String? {
        guard let record else { return nil }
        if let rel = record.localCachePath, !rel.isEmpty {
            guard !rel.hasPrefix("/") else { return nil }
            let components = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard !components.isEmpty,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
            else { return nil }
            let normalizedRoot = cacheRoot.standardizedFileURL
            let prefix = normalizedRoot.path.hasSuffix("/") ? normalizedRoot.path : normalizedRoot.path + "/"
            let candidate = normalizedRoot.appendingPathComponent(rel).standardizedFileURL
            guard candidate.path.hasPrefix(prefix) else { return nil }
            return candidate.path
        }
        if let source = record.sourceURL, source.hasPrefix("/") {
            return source
        }
        return nil
    }

    /// Off-main-thread resolver enforcing symlink-resolved confinement inside `cacheRoot` AND verifying
    /// file existence, falling back seamlessly to a local `record.sourceURL` if the cache file was deleted.
    private nonisolated static func resolveVerifiedPathOffMainThread(
        for record: GameArtworkRecord?,
        cacheRoot: URL
    ) -> String? {
        guard let record else { return nil }
        let fm = FileManager.default
        if let rel = record.localCachePath, !rel.isEmpty, !rel.hasPrefix("/") {
            let components = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if !components.isEmpty && components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) {
                let canonicalRoot = cacheRoot.resolvingSymlinksInPath().standardizedFileURL
                let prefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
                var current = canonicalRoot
                var safe = true
                for comp in components {
                    current = current.appendingPathComponent(comp)
                    if let attrs = try? fm.attributesOfItem(atPath: current.path) {
                        if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                            safe = false
                            break
                        }
                        let resolved = current.resolvingSymlinksInPath().standardizedFileURL
                        if !resolved.path.hasPrefix(prefix) {
                            safe = false
                            break
                        }
                        current = resolved
                    } else {
                        safe = false
                        break
                    }
                }
                if safe && fm.fileExists(atPath: current.path) {
                    return current.path
                }
            }
        }
        if let source = record.sourceURL, source.hasPrefix("/"), fm.fileExists(atPath: source) {
            return source
        }
        return nil
    }

    /// Off-main-thread artwork thumbnail loader supporting symlink-confined cache resolution with automatic
    /// fallback to local source files (and optional `.app` bundle icon) when a cached file is absent.
    func loadArtworkThumbnail(
        for record: GameArtworkRecord?,
        secondaryRecord: GameArtworkRecord? = nil,
        cacheRoot: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory,
        fallbackPath: String? = nil,
        maxPixelSize: Int = 600,
        versionToken: String = ""
    ) async -> NSImage? {
        let resolvedPath = await Task.detached(priority: .utility) { () -> String? in
            if Task.isCancelled { return nil }
            if let primary = Self.resolveVerifiedPathOffMainThread(for: record, cacheRoot: cacheRoot) {
                return primary
            }
            if let secondary = Self.resolveVerifiedPathOffMainThread(for: secondaryRecord, cacheRoot: cacheRoot) {
                return secondary
            }
            if let fallbackPath, FileManager.default.fileExists(atPath: fallbackPath) {
                return fallbackPath
            }
            return nil
        }.value
        guard let resolvedPath, !Task.isCancelled else { return nil }
        return await loadThumbnail(atPath: resolvedPath, maxPixelSize: maxPixelSize, versionToken: versionToken)
    }

    func cachedImage(forKey key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func decodeDownsampledThumbnail(from data: Data, cacheKey: String, maxPixelSize: Int = 480) async -> NSImage? {
        return await Task.detached(priority: .utility) { [cache] () -> NSImage? in
            if Task.isCancelled { return nil }
            let nsKey = cacheKey as NSString
            if let existing = cache.object(forKey: nsKey) {
                return existing
            }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            cache.setObject(image, forKey: nsKey, cost: cgImage.bytesPerRow * cgImage.height)
            return image
        }.value
    }

    /// Builds a fast cache key that includes file modification date & byte size so replacing an artwork
    /// image at the same path invalidates cached thumbnails and aspect ratios immediately.
    private static func fileVersionStamp(atPath path: String) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return "0" }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return "\(Int64(mtime * 1000)):\(size)"
    }

    /// Returns a cached aspect ratio purely from memory (zero disk I/O, safe in SwiftUI `body`).
    func cachedAspectRatio(atPath path: String) -> Double? {
        guard let cached = aspectCache.object(forKey: path as NSString) else { return nil }
        let value = cached.doubleValue
        return value > 0 ? value : nil
    }

    /// Reads image pixel aspect ratio off the main thread via `ImageHeaderProbe`, keying the cache by
    /// file mtime + size (or caller `versionToken`) so in-place image replacements refresh immediately.
    func probeAspectRatioAsync(atPath path: String, versionToken: String = "") async -> Double? {
        return await Task.detached(priority: .utility) { [aspectCache] () -> Double? in
            if Task.isCancelled { return nil }
            let stamp = versionToken.isEmpty ? Self.fileVersionStamp(atPath: path) : versionToken
            let key = "\(path)#\(stamp)" as NSString
            if let cached = aspectCache.object(forKey: key) {
                let value = cached.doubleValue
                if value > 0 {
                    aspectCache.setObject(cached, forKey: path as NSString)
                    return value
                }
                return nil
            }
            let url = URL(fileURLWithPath: path)
            if url.pathExtension.lowercased() == "app" {
                aspectCache.setObject(NSNumber(value: 1.0), forKey: key)
                aspectCache.setObject(NSNumber(value: 1.0), forKey: path as NSString)
                return 1.0
            }
            guard let dims = ImageHeaderProbe.pixelDimensions(atPath: path), dims.width > 0, dims.height > 0 else {
                aspectCache.setObject(NSNumber(value: 0.0), forKey: key)
                aspectCache.setObject(NSNumber(value: 0.0), forKey: path as NSString)
                return nil
            }
            let ratio = Double(dims.width) / Double(dims.height)
            aspectCache.setObject(NSNumber(value: ratio), forKey: key)
            aspectCache.setObject(NSNumber(value: ratio), forKey: path as NSString)
            return ratio
        }.value
    }

    func loadThumbnail(atPath path: String, maxPixelSize: Int = 600, versionToken: String = "") async -> NSImage? {
        return await Task.detached(priority: .utility) { [cache] () -> NSImage? in
            if Task.isCancelled { return nil }
            let stamp = versionToken.isEmpty ? Self.fileVersionStamp(atPath: path) : versionToken
            let key = "\(path)#\(maxPixelSize)#\(stamp)" as NSString
            if let cached = cache.object(forKey: key) {
                return cached
            }
            let url = URL(fileURLWithPath: path)
            if url.pathExtension.lowercased() == "app" {
                let icon = NSWorkspace.shared.icon(forFile: path)
                icon.size = NSSize(width: 256, height: 256)
                cache.setObject(icon, forKey: key, cost: 256 * 256 * 4)
                return icon
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let frameCount = CGImageSourceGetCount(source)
            guard frameCount > 0 else { return nil }
            var bestIndex = 0
            var bestArea = 0
            for idx in 0..<frameCount {
                if let props = CGImageSourceCopyPropertiesAtIndex(source, idx, nil) as? [CFString: Any],
                   let w = props[kCGImagePropertyPixelWidth] as? Int,
                   let h = props[kCGImagePropertyPixelHeight] as? Int,
                   w * h > bestArea {
                    bestIndex = idx
                    bestArea = w * h
                }
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary) else {
                return nil
            }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            let cost = cgImage.bytesPerRow * cgImage.height
            cache.setObject(image, forKey: key, cost: cost)
            return image
        }.value
    }
}

/// Curated harmonious studio palettes for collector-sleeve fallback cards & ambient hero washes.
/// Deterministic FNV-1a selection over `syncID` so colors stay stable across launches and never look muddy.
enum CollectorPalette {
    struct Swatch {
        let top: Color
        let bottom: Color
        let glow: Color
    }

    private static let swatches: [Swatch] = [
        // Deep sapphire
        Swatch(
            top: Color(red: 0.14, green: 0.24, blue: 0.46),
            bottom: Color(red: 0.07, green: 0.11, blue: 0.23),
            glow: Color(red: 0.28, green: 0.48, blue: 0.88)
        ),
        // Crimson velvet
        Swatch(
            top: Color(red: 0.48, green: 0.13, blue: 0.22),
            bottom: Color(red: 0.19, green: 0.06, blue: 0.11),
            glow: Color(red: 0.86, green: 0.25, blue: 0.38)
        ),
        // Forest emerald
        Swatch(
            top: Color(red: 0.10, green: 0.38, blue: 0.34),
            bottom: Color(red: 0.05, green: 0.17, blue: 0.18),
            glow: Color(red: 0.18, green: 0.72, blue: 0.62)
        ),
        // Royal amethyst
        Swatch(
            top: Color(red: 0.30, green: 0.17, blue: 0.48),
            bottom: Color(red: 0.13, green: 0.08, blue: 0.24),
            glow: Color(red: 0.58, green: 0.36, blue: 0.90)
        ),
        // Marine teal
        Swatch(
            top: Color(red: 0.10, green: 0.34, blue: 0.46),
            bottom: Color(red: 0.05, green: 0.15, blue: 0.24),
            glow: Color(red: 0.22, green: 0.66, blue: 0.84)
        ),
        // Midnight slate indigo
        Swatch(
            top: Color(red: 0.20, green: 0.23, blue: 0.36),
            bottom: Color(red: 0.09, green: 0.10, blue: 0.18),
            glow: Color(red: 0.44, green: 0.52, blue: 0.82)
        ),
        // Burnished copper plum
        Swatch(
            top: Color(red: 0.46, green: 0.21, blue: 0.16),
            bottom: Color(red: 0.19, green: 0.09, blue: 0.09),
            glow: Color(red: 0.88, green: 0.45, blue: 0.30)
        ),
    ]

    static func swatch(for identifier: String) -> Swatch {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in identifier.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return swatches[Int(hash % UInt64(swatches.count))]
    }
}

/// Clean, full-bleed game cover artwork with macOS hover affordances (open circle + `…` menu + ambient glow)
/// and collector-sleeve procedural fallback art (zero badge clutter over cover corners, zero cropped typography).
struct GameCoverArtworkView: View {
    let libraryGame: LibraryGame
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    var achievementProgress: Double? = nil
    var cacheRoot: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory
    var onOpenDetail: (() -> Void)? = nil
    var onToggleFavorite: (() -> Void)? = nil
    var onChangeArtwork: (() -> Void)? = nil
    var onRescrapeArtwork: (() -> Void)? = nil
    var onHideGame: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedImage: NSImage?
    @State private var isHovered = false
    @State private var isOpenHovered = false
    @State private var isMenuHovered = false

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var palette: CollectorPalette.Swatch {
        CollectorPalette.swatch(for: libraryGame.game.syncID)
    }

    private var artworkSourcePath: String? {
        if let coverPath = LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.cover], cacheRoot: cacheRoot) {
            return coverPath
        }
        if let iconPath = LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.icon], cacheRoot: cacheRoot) {
            return iconPath
        }
        if let primary = libraryGame.primaryInstallation,
           primary.buildVariant == .macOS,
           let exe = primary.executablePath,
           exe.hasSuffix(".app") {
            return exe
        }
        return nil
    }

    private var artworkTaskID: String {
        let coverUpdated = libraryGame.artwork[.cover]?.updatedAt.timeIntervalSince1970 ?? 0
        let iconUpdated = libraryGame.artwork[.icon]?.updatedAt.timeIntervalSince1970 ?? 0
        return "\(artworkSourcePath ?? "none")|\(coverUpdated)|\(iconUpdated)"
    }

    /// Uses a fitted blurred backdrop whenever the image's natural shape diverges materially from
    /// the card slot (including tall 0.59 PSP covers, 1:1 square GB/GBC covers, 1.38 SNES boxes,
    /// and 460x215 Steam headers inside Uniform 2:3 Posters) so cover art and typography are never clipped.
    private func needsFittedBackdrop(_ image: NSImage) -> Bool {
        guard image.size.height > 0, height > 0 else { return false }
        let imageAspect = Double(image.size.width / image.size.height)
        let cardAspect = Double(width / height)
        return (imageAspect / cardAspect) > 1.12 || (cardAspect / imageAspect) > 1.07
    }

    var body: some View {
        let cornerRadius: CGFloat = 10

        Color.clear
            .frame(width: width, height: height)
            .overlay {
                if let loadedImage {
                    if artworkSourcePath?.hasSuffix(".app") == true {
                        collectorSleeveBackdrop
                            .overlay {
                                Image(nsImage: loadedImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .padding(min(width, height) * 0.16)
                                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                            }
                    } else if needsFittedBackdrop(loadedImage) {
                        // Oversized saturated blur over a dark base yields a vibrant dominant-color glow
                        // with zero grey edge bleed and zero readable ghost text.
                        ZStack {
                            Color.black
                            Image(nsImage: loadedImage)
                                .resizable()
                                .interpolation(.medium)
                                .aspectRatio(contentMode: .fill)
                                .scaleEffect(1.65)
                                .saturation(1.28)
                                .blur(radius: 40, opaque: true)
                            Color.black.opacity(0.24)
                        }
                    } else {
                        Image(nsImage: loadedImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    }
                } else {
                    collectorSleeveFallback
                }
            }
            // Separate overlay constrained strictly to `(width, height)` so `.fit` foreground art is never
            // stretched by the `.fill` backdrop, with crisp rounded corners clipped directly to the fitted image.
            .overlay {
                if let loadedImage, artworkSourcePath?.hasSuffix(".app") != true, needsFittedBackdrop(loadedImage) {
                    Image(nsImage: loadedImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                        }
                        .shadow(color: .black.opacity(0.50), radius: 8, y: 3)
                        .padding(7)
                }
            }
            // Ultra-clean update indicator only when an update is pending — stays visible even on hover.
            .overlay(alignment: .topLeading) {
                if libraryGame.hasUpdateAvailable {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                        Text("Update")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.black.opacity(0.66)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    .padding(8)
                }
            }
            .overlay {
                if isHovered, onOpenDetail != nil {
                    hoverOverlay(cornerRadius: cornerRadius)
                }
            }
            .larArtworkProgress(achievementProgress, isHovered: isHovered)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: cornerRadius - 1, style: .continuous)
                        .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.36 : 0.82), lineWidth: 1)
                        .padding(2)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? accentColor
                            : (isHovered ? Color.white.opacity(colorScheme == .dark ? 0.24 : 0.0) : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10)),
                        lineWidth: isSelected ? 2.5 : 0.85
                    )
            }
            .shadow(
                color: isSelected
                    ? accentColor.opacity(colorScheme == .dark ? 0.42 : 0.26)
                    : (isHovered ? palette.glow.opacity(colorScheme == .dark ? 0.34 : 0.20) : Color.black.opacity(colorScheme == .dark ? 0.32 : 0.11)),
                radius: isSelected ? 12 : (isHovered ? 12 : 5),
                y: isSelected ? 5 : (isHovered ? 6 : 2.5)
            )
            .scaleEffect(isHovered ? 1.018 : 1.0)
            .animation(.easeOut(duration: 0.15), value: isHovered)
            .onHover { isHovered = $0 }
            .task(id: artworkTaskID) {
                let fallbackAppPath: String? = {
                    guard let primary = libraryGame.primaryInstallation,
                          primary.buildVariant == .macOS,
                          let exe = primary.executablePath,
                          exe.hasSuffix(".app")
                    else { return nil }
                    return exe
                }()
                let maxPx = Int(max(width, height) * 2.2)
                let img = await LocalImageCache.shared.loadArtworkThumbnail(
                    for: libraryGame.artwork[.cover],
                    secondaryRecord: libraryGame.artwork[.icon],
                    cacheRoot: cacheRoot,
                    fallbackPath: fallbackAppPath,
                    maxPixelSize: max(420, min(maxPx, 760)),
                    versionToken: artworkTaskID
                )
                guard !Task.isCancelled else { return }
                loadedImage = img
            }
            .onDisappear {
                loadedImage = nil
            }
    }

    private func hoverOverlay(cornerRadius: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.22))
                .allowsHitTesting(false)

            if let onOpenDetail {
                Button(action: onOpenDetail) {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isOpenHovered ? Color.black : Color.white)
                        .frame(width: 42, height: 42)
                        .background(
                            isOpenHovered ? Color.white.opacity(0.95) : Color.black.opacity(0.60),
                            in: Circle()
                        )
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(isOpenHovered ? 0 : 0.28), lineWidth: 0.75)
                        }
                        .scaleEffect(isOpenHovered ? 1.08 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: isOpenHovered)
                }
                .buttonStyle(.plain)
                .onHover { isOpenHovered = $0 }
                .help("Show details for \(libraryGame.game.title)")
            }
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                if let onOpenDetail {
                    Button("Show Details") { onOpenDetail() }
                }
                if let onToggleFavorite {
                    Button(libraryGame.game.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                        onToggleFavorite()
                    }
                }
                if onChangeArtwork != nil || onRescrapeArtwork != nil {
                    Divider()
                    if let onChangeArtwork {
                        Button("Change Artwork…") { onChangeArtwork() }
                    }
                    if let onRescrapeArtwork {
                        Button("Refresh Artwork") { onRescrapeArtwork() }
                    }
                }
                if !libraryGame.isInstalled, let onHideGame {
                    Divider()
                    Button("Remove from Library", role: .destructive) { onHideGame() }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isMenuHovered ? Color.black : Color.white)
                    .frame(width: 28, height: 28)
                    .background(
                        isMenuHovered ? Color.white.opacity(0.92) : Color.black.opacity(0.56),
                        in: Circle()
                    )
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(isMenuHovered ? 0 : 0.24), lineWidth: 0.5)
                    }
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .onHover { isMenuHovered = $0 }
            .padding(8)
        }
        .transition(.opacity.animation(.easeOut(duration: 0.14)))
    }

    private var collectorSleeveBackdrop: some View {
        ZStack {
            LinearGradient(
                colors: [palette.top, palette.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [palette.glow.opacity(0.28), Color.clear],
                center: .topTrailing,
                startRadius: 8,
                endRadius: max(width, height) * 0.9
            )
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.white.opacity(0.14), Color.black.opacity(0.18), Color.clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 9)
                Spacer()
            }
        }
    }

    /// Deliberate collector-sleeve aesthetic for games without cover art yet:
    /// rich studio palette + case spine + large crisp platform silhouette (never repeating the title twice).
    private var collectorSleeveFallback: some View {
        ZStack {
            collectorSleeveBackdrop
            VStack(spacing: 10) {
                PlatformGlyphView(
                    system: libraryGame.game.platformSystem,
                    size: min(width, height) * 0.34,
                    color: Color.white.opacity(0.86)
                )
                .shadow(color: .black.opacity(0.28), radius: 6, y: 2)

                Text(libraryGame.game.platformSystem.shortBadge)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .tracking(1.6)
                    .foregroundStyle(Color.white.opacity(0.42))
            }
        }
    }
}

struct LibraryGridView: View {
    @Bindable var appState: AppState
    @Binding var packedRows: [ShelfRow]
    let onOpenDetail: (LibraryGame) -> Void
    var onChangeArtwork: ((LibraryGame) -> Void)? = nil

    nonisolated static let shelfSpacing: CGFloat = 18
    nonisolated static let horizontalPadding: CGFloat = 24

    @State private var containerWidth: CGFloat = 900
    @State private var hasMeasuredWidth = false
    @State private var needsInitialScrollRestore = true
    @State private var probedAspects: [String: Double] = [:]

    var body: some View {
        let displayedGames = appState.filteredGames
        let aspectMap = resolvedArtworkAspects(for: displayedGames)
        let available = max(240, containerWidth - Self.horizontalPadding * 2)
        let rows = AdaptiveShelfPacker.pack(
            games: displayedGames,
            availableWidth: available,
            mode: appState.gridAspectMode,
            artworkAspects: aspectMap,
            spacing: Self.shelfSpacing
        )
        let missingDimensionKey = displayedGames
            .compactMap { item -> String? in
                guard let record = item.artwork[.cover] ?? item.artwork[.icon] else { return nil }
                if let w = record.width, let h = record.height, w > 0, h > 0 { return nil }
                guard let path = LocalImageCache.resolveLocalPath(for: record, cacheRoot: appState.paths.artworkCacheDirectory) else { return nil }
                return "\(item.id)=\(path)#\(record.updatedAt.timeIntervalSince1970)"
            }
            .joined(separator: "|")

        VStack(spacing: 0) {
            if appState.filterMode != .all {
                activeFilterStrip
            }

            if displayedGames.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 24) {
                            ForEach(rows) { row in
                                HStack(alignment: .top, spacing: Self.shelfSpacing) {
                                    ForEach(row.entries) { entry in
                                        shelfCard(entry: entry, artworkHeight: row.artworkHeight)
                                            .id(entry.id)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .id("row-\(row.index)")
                            }
                        }
                        .padding(.horizontal, Self.horizontalPadding)
                        .padding(.top, 16)
                        .padding(.bottom, 28)
                    }
                    .onGeometryChange(for: CGFloat.self) { geo in
                        geo.size.width
                    } action: { newWidth in
                        guard newWidth > 1 else { return }
                        if abs(newWidth - containerWidth) > 1 {
                            containerWidth = newWidth
                        }
                        if !hasMeasuredWidth {
                            hasMeasuredWidth = true
                        }
                    }
                    .onChange(of: rows.map { "\($0.index):\($0.entries.map(\.id).joined(separator: ","))" }) { _, _ in
                        packedRows = rows
                    }
                    .onAppear {
                        packedRows = rows
                    }
                    // Restore selected row ONLY after `onGeometryChange` settles on the real viewport width
                    // and `rows` have repacked for that width (works cleanly at 880pt, 900pt, 1180pt, 1600pt+).
                    .task(id: hasMeasuredWidth ? "\(Int(containerWidth))|\(rows.count)" : "pending") {
                        guard hasMeasuredWidth, needsInitialScrollRestore else { return }
                        // Debounce multi-pass split-view width settling before scrolling and clearing the flag.
                        try? await Task.sleep(for: .milliseconds(32))
                        guard !Task.isCancelled else { return }
                        needsInitialScrollRestore = false
                        guard let selectedID = appState.selectedGameID,
                              let row = rows.first(where: { $0.entries.contains { $0.id == selectedID } })
                        else { return }
                        proxy.scrollTo("row-\(row.index)", anchor: .center)
                    }
                    .onChange(of: appState.selectedGameID) { _, newID in
                        guard let newID,
                              let row = rows.first(where: { $0.entries.contains { $0.id == newID } })
                        else { return }
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo("row-\(row.index)", anchor: .center)
                        }
                    }
                }
            }
        }
        // Off-main-thread fallback probe ONLY for legacy rows that lack persisted SQLite `width`/`height`.
        .task(id: missingDimensionKey) {
            guard !missingDimensionKey.isEmpty else { return }
            var updates: [String: Double] = [:]
            for item in displayedGames {
                guard let record = item.artwork[.cover] ?? item.artwork[.icon],
                      record.width == nil || record.height == nil,
                      let path = LocalImageCache.resolveLocalPath(for: record, cacheRoot: appState.paths.artworkCacheDirectory)
                else { continue }
                if let ratio = await LocalImageCache.shared.probeAspectRatioAsync(atPath: path) {
                    guard !Task.isCancelled else { return }
                    updates[item.id] = ratio
                }
            }
            if !updates.isEmpty {
                probedAspects.merge(updates) { _, new in new }
            }
        }
    }

    private func shelfCard(entry: ShelfRow.Entry, artworkHeight: CGFloat) -> some View {
        let item = entry.game
        let trailingMeta = trailingCaptionMeta(for: item)
        let achSummary = appState.achievementSummariesByGameID[item.id]
        let achProgress: Double? = {
            guard let achSummary, achSummary.totalCount > 0, achSummary.unlockedCount > 0 else { return nil }
            return achSummary.completionFraction
        }()
        return VStack(alignment: .leading, spacing: 7) {
            GameCoverArtworkView(
                libraryGame: item,
                width: entry.width,
                height: artworkHeight,
                isSelected: appState.selectedGameID == item.id,
                achievementProgress: achProgress,
                cacheRoot: appState.paths.artworkCacheDirectory,
                onOpenDetail: {
                    appState.selectedGameID = item.id
                    onOpenDetail(item)
                },
                onToggleFavorite: {
                    Task { await appState.toggleFavorite(gameID: item.id) }
                },
                onChangeArtwork: onChangeArtwork.map { handler in
                    { handler(item) }
                },
                onRescrapeArtwork: {
                    Task { _ = await appState.scrapeArtwork(for: item) }
                },
                onHideGame: {
                    Task { await appState.hideGame(gameID: item.id) }
                }
            )

            VStack(alignment: .leading, spacing: 2.5) {
                Text(verbatim: item.game.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .larSingleLine()

                // Platform name yields gracefully while playtime & favorite star keep layout priority
                // (modeled after `lar-apple`'s `LarTVCardMetadata` so playtime numbers are never sliced mid-digit).
                HStack(spacing: 4) {
                    PlatformGlyphView(system: item.game.platformSystem, size: 11)
                        .foregroundStyle(.secondary)
                        .layoutPriority(2)

                    Text(verbatim: item.game.platformSystem.displayName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .larSingleLine()

                    if let trailingMeta {
                        Text(verbatim: "· \(trailingMeta)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                    }

                    if item.game.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                            .layoutPriority(2)
                    }
                }
            }
            .frame(width: entry.width, alignment: .leading)
        }
        .frame(width: entry.width, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            appState.selectedGameID = item.id
            onOpenDetail(item)
        }
        .help(item.game.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(for: item))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) {
            appState.selectedGameID = item.id
            onOpenDetail(item)
        }
        .contextMenu {
            Button("Show Details") {
                appState.selectedGameID = item.id
                onOpenDetail(item)
            }
            Button(item.game.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                Task { await appState.toggleFavorite(gameID: item.id) }
            }
            Divider()
            if let onChangeArtwork {
                Button("Change Artwork…") {
                    onChangeArtwork(item)
                }
            }
            Button("Refresh Artwork") {
                Task { _ = await appState.scrapeArtwork(for: item) }
            }
            if !item.isInstalled {
                Divider()
                Button("Remove from Library", role: .destructive) {
                    Task { await appState.hideGame(gameID: item.id) }
                }
            }
        }
    }

    private func trailingCaptionMeta(for item: LibraryGame) -> String? {
        if item.combinedPlaytimeSeconds > 0 {
            return AppState.formatPlaytime(seconds: item.combinedPlaytimeSeconds)
        }
        if !item.isInstalled {
            return "Not Installed"
        }
        return nil
    }

    private func accessibilityLabel(for item: LibraryGame) -> String {
        var parts = [item.game.title, item.game.platformSystem.displayName]
        if let meta = trailingCaptionMeta(for: item) {
            parts.append(meta)
        }
        if item.game.isFavorite {
            parts.append("Favorite")
        }
        return parts.joined(separator: ", ")
    }

    /// Pure in-memory aspect lookup: reads SQLite-persisted `width`/`height` only when a displayable
    /// local file actually exists for the record, then memory-cached async probes — strictly zero disk I/O.
    private func resolvedArtworkAspects(for games: [LibraryGame]) -> [String: Double] {
        var map: [String: Double] = [:]
        map.reserveCapacity(games.count)
        for item in games {
            if let record = item.artwork[.cover] ?? item.artwork[.icon],
               let path = LocalImageCache.resolveLocalPath(for: record, cacheRoot: appState.paths.artworkCacheDirectory) {
                if let w = record.width, let h = record.height, w > 0, h > 0 {
                    map[item.id] = Double(w) / Double(h)
                } else if let probed = probedAspects[item.id] {
                    map[item.id] = probed
                } else if let cached = LocalImageCache.shared.cachedAspectRatio(atPath: path) {
                    map[item.id] = cached
                }
            }
        }
        return map
    }

    private var activeFilterStrip: some View {
        HStack(spacing: 8) {
            Label("Filtered by \(appState.filterMode.rawValue)", systemImage: "line.3.horizontal.decrease.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Button("Clear") {
                withAnimation(.easeOut(duration: 0.14)) {
                    appState.filterMode = .all
                }
            }
            .buttonStyle(.link)
            .font(.caption.weight(.semibold))
            Spacer()
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var emptyState: some View {
        let isFiltered = !appState.searchText.isEmpty || appState.filterMode != .all
        return ContentUnavailableView {
            if isFiltered {
                Label("No Matching Games", systemImage: "magnifyingglass")
            } else if appState.selectedSection == .favorites {
                Label("No Favorites Yet", systemImage: "star")
            } else if appState.selectedSection == .recentlyPlayed {
                Label("No Recently Played Games", systemImage: "clock")
            } else {
                Label("No Games Found", systemImage: "gamecontroller")
            }
        } description: {
            if isFiltered {
                Text("Try adjusting your search or clearing the filter.")
            } else if appState.selectedSection == .favorites {
                Text("Mark a game as a favorite to see it here.")
            } else if appState.selectedSection == .recentlyPlayed {
                Text("Games you play will appear here.")
            } else {
                Text("Add a ROMs folder or Steam library in Settings, or rescan your library.")
            }
        } actions: {
            if !appState.searchText.isEmpty {
                Button("Clear Search") {
                    appState.searchText = ""
                }
            } else if appState.filterMode != .all {
                Button("Clear Filter") {
                    appState.filterMode = .all
                }
            } else if appState.selectedSection != .favorites && appState.selectedSection != .recentlyPlayed {
                Button("Rescan Library") {
                    Task { await appState.scanLibrary() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

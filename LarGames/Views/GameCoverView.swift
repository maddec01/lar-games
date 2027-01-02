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
        c.countLimit = 600
        c.totalCostLimit = 160 * 1024 * 1024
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
        let resolvedPath = await Task.detached(priority: .userInitiated) { () -> String? in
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

    func store(_ image: NSImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * 4))
    }

    /// The image without its fully clear margins.
    nonisolated static func trimmingClearEdges(of image: NSImage) -> NSImage {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let width = source.width, height = source.height
        var alpha = [UInt8](repeating: 0, count: width * height)
        let isDrawn = alpha.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
            ) else { return false }
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return image }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > 8 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        guard right >= left, bottom >= top, let cropped = source.cropping(to: bounds) else { return image }
        return NSImage(cgImage: cropped, size: bounds.size)
    }

    /// The image's colors in a handful of pixels: stretched over a large area it reads as a soft blur of the picture,
    /// without a live blur filter on every card.
    nonisolated func ambientImage(for image: NSImage, key: String) -> NSImage? {
        let cacheKey = "ambient|\(key)" as NSString
        if let cached = cache.object(forKey: cacheKey) { return cached }
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(
                  data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        guard let small = context.makeImage() else { return nil }
        let result = NSImage(cgImage: small, size: NSSize(width: 8, height: 8))
        cache.setObject(result, forKey: cacheKey, cost: 256)
        return result
    }

    func decodeDownsampledThumbnail(from data: Data, cacheKey: String, maxPixelSize: Int = 480) async -> NSImage? {
        return await Task.detached(priority: .userInitiated) { [cache] () -> NSImage? in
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

    /// Reads image pixel aspect ratio off the main thread via `ImageHeaderProbe`, keying the cache by
    /// file mtime + size (or caller `versionToken`) so in-place image replacements refresh immediately.
    func probeAspectRatioAsync(atPath path: String, versionToken: String = "") async -> Double? {
        return await Task.detached(priority: .userInitiated) { [aspectCache] () -> Double? in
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
        return await Task.detached(priority: .userInitiated) { [cache] () -> NSImage? in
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

/// A game's cover at a given size: its art whole, over its own colors where the shapes differ, or a sleeve in the
/// game's color with its platform while it has none.
struct GameCoverView: View {
    let game: LibraryGame
    let width: CGFloat
    let height: CGFloat
    let cacheRoot: URL
    var progress: Double?
    var isSelected = false
    var isHovered = false
    /// Shows Steam's own poster for an owned game that has no art on this Mac yet.
    var allowsRemoteSteamCover = false

    @State private var loaded: LoadedCover?

    struct LoadedCover {
        let key: String
        let image: NSImage
        let ambient: NSImage?
    }

    private var appBundlePath: String? {
        guard let primary = game.primaryInstallation, primary.buildVariant == .macOS,
              let executable = primary.executablePath, executable.hasSuffix(".app")
        else { return nil }
        return executable
    }

    private var hasLocalArt: Bool { game.artwork[.cover] != nil || game.artwork[.icon] != nil }
    /// An app's own icon floats on the sleeve rather than filling it.
    private var showsAppIcon: Bool { !hasLocalArt && appBundlePath != nil }

    private var key: String {
        let cover = game.artwork[.cover]
        let icon = game.artwork[.icon]
        let name = cover?.localCachePath ?? cover?.sourceURL ?? icon?.localCachePath ?? icon?.sourceURL ?? appBundlePath
        let updated = (cover ?? icon)?.updatedAt.timeIntervalSince1970 ?? 0
        return "cover|\(game.id)|\(name ?? "none")|\(updated)|\(pixelSize)"
    }

    /// One of a few sizes, so resizing the window goes on using the image in memory.
    private var pixelSize: Int {
        let side = max(width, height) * 2
        return side <= 480 ? 480 : side <= 640 ? 640 : 800
    }

    /// The art in memory is drawn with the card, so scrolling back never flashes the sleeve.
    private var cover: LoadedCover? {
        if let loaded, loaded.key == key { return loaded }
        guard let image = LocalImageCache.shared.cachedImage(forKey: key) else { return nil }
        return LoadedCover(
            key: key, image: image, ambient: LocalImageCache.shared.cachedImage(forKey: "ambient|\(key)")
        )
    }

    private func fills(_ image: NSImage) -> Bool {
        guard image.size.height > 0, height > 0 else { return true }
        let ratio = (image.size.width / image.size.height) / (width / height)
        return ratio > 0.93 && ratio < 1.12
    }

    var body: some View {
        let shape = RoundedRectangle(
            cornerRadius: LarMetrics.artworkCornerRadius(side: min(width, height)), style: .continuous
        )
        content
            .frame(width: width, height: height)
            .larArtworkProgress(progress, isHovered: isHovered)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
            .overlay {
                if isSelected {
                    shape.stroke(LarColor.accent, lineWidth: 3).padding(-3)
                }
            }
            .overlay(alignment: .topLeading) {
                if game.hasUpdateAvailable {
                    Image(systemName: "arrow.down.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, LarTheme.brandFill)
                        .font(.title3)
                        .padding(LarSpacing.related)
                        .accessibilityLabel("Update available")
                }
            }
            // On an opaque shape behind the art, so the shadow never has to trace it; it shows through the progress slot.
            .background { shape.fill(LarColor.background).padding(1).shadow(color: .black.opacity(0.22), radius: 6, y: 3) }
            .task(id: key) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let cover {
            if showsAppIcon {
                sleeve.overlay {
                    Image(nsImage: cover.image).resizable().scaledToFit().padding(min(width, height) * 0.16)
                }
            } else if fills(cover.image) {
                Image(nsImage: cover.image).resizable().scaledToFill()
            } else {
                Color.black
                    .overlay {
                        if let ambient = cover.ambient {
                            Image(nsImage: ambient).resizable().interpolation(.high).scaledToFill().opacity(0.7)
                        }
                    }
                    .clipped()
                    .overlay {
                        Image(nsImage: cover.image).resizable().scaledToFit()
                    }
            }
        } else {
            sleeve.overlay {
                VStack(spacing: LarSpacing.related) {
                    PlatformGlyphView(
                        system: game.game.platformSystem, size: min(width, height) * (width >= 90 ? 0.3 : 0.5), color: .white.opacity(0.85)
                    )
                    if width >= 90 {
                        Text(verbatim: game.game.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    }
                }
                .padding(width >= 90 ? LarSpacing.standard : 0)
            }
        }
    }

    private var sleeve: some View {
        let palette = CollectorPalette.swatch(for: game.game.syncID)
        return LinearGradient(colors: [palette.top, palette.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func load() async {
        let key = key
        if let cover, cover.key == key {
            if loaded?.key != key { loaded = cover }
            return
        }
        var image = await LocalImageCache.shared.loadArtworkThumbnail(
            for: game.artwork[.cover], secondaryRecord: game.artwork[.icon], cacheRoot: cacheRoot,
            fallbackPath: appBundlePath, maxPixelSize: pixelSize,
            versionToken: String((game.artwork[.cover] ?? game.artwork[.icon])?.updatedAt.timeIntervalSince1970 ?? 0)
        )
        if image == nil, allowsRemoteSteamCover, let appID = game.game.steamAppID {
            image = await SteamRemoteCover.load(appID: appID)
        }
        guard let image, !Task.isCancelled else { return }
        let needsAmbient = !fills(image) && !showsAppIcon
        let ambient = await Task.detached(priority: .userInitiated) {
            needsAmbient ? LocalImageCache.shared.ambientImage(for: image, key: key) : nil
        }.value
        guard !Task.isCancelled else { return }
        LocalImageCache.shared.store(image, forKey: key)
        loaded = LoadedCover(key: key, image: image, ambient: ambient)
    }
}

/// Steam's public posters for owned games that aren't installed.
private enum SteamRemoteCover {
    static let client = URLSessionArtworkHTTPClient()

    static func load(appID: Int) async -> NSImage? {
        let cacheKey = "steam-cdn-cover|\(appID)"
        if let cached = LocalImageCache.shared.cachedImage(forKey: cacheKey) { return cached }
        for name in ["library_600x900_2x.jpg", "library_capsule.jpg", "header.jpg"] {
            guard !Task.isCancelled,
                  let url = URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/\(name)")
            else { return nil }
            if let response = try? await client.send(URLRequest(url: url), maxBytes: 4 * 1024 * 1024),
               (200..<300).contains(response.statusCode),
               response.headers.first(where: { $0.key.lowercased() == "content-type" })?.value.lowercased()
                   .hasPrefix("image/") == true,
               let image = await LocalImageCache.shared.decodeDownsampledThumbnail(
                   from: response.data, cacheKey: cacheKey, maxPixelSize: 600
               ) {
                return image
            }
        }
        return nil
    }
}

/// A game in a shelf or a grid: its cover with its title and facts beneath, opening its details.
struct GameCard: View {
    @Bindable var appState: AppState
    let game: LibraryGame
    let width: CGFloat
    let height: CGFloat
    var isSelected = false
    /// Names the platform under the title, off on a page that shows only one.
    var showsPlatform = true

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.related) {
            GameCoverView(
                game: game, width: width, height: height, cacheRoot: appState.paths.artworkCacheDirectory,
                progress: appState.achievementProgress(for: game), isSelected: isSelected, isHovered: isHovered,
                allowsRemoteSteamCover: game.game.source == .steam
            )
            .overlay {
                if isHovered { hoverActions }
            }
            caption
        }
        .frame(width: width, alignment: .leading)
        .contentShape(.rect)
        .onTapGesture { appState.open(game) }
        .onHover { hovering in
            withAnimation(LarMotion.quick) { isHovered = hovering }
        }
        .contextMenu { GameMenuItems(appState: appState, game: game) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { appState.open(game) }
        .accessibilityAction(named: appState.playState(for: game).title) { Task { await appState.play(game) } }
        .accessibilityAction(named: game.game.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            Task { await appState.toggleFavorite(gameID: game.id) }
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: LarSpacing.hairline) {
            HStack(spacing: LarSpacing.compact) {
                Text(verbatim: game.game.title).font(.callout.weight(.medium)).larSingleLine()
                if game.game.isFavorite {
                    Image(systemName: "star.fill").font(.caption2).foregroundStyle(LarColor.gold)
                }
            }
            Text(verbatim: facts).font(.caption).foregroundStyle(.secondary).larSingleLine()
        }
    }

    private var facts: String {
        var facts: [String] = []
        if showsPlatform { facts.append(game.game.platformSystem.displayName) }
        if game.combinedPlaytimeSeconds > 0 {
            facts.append(AppState.formatPlaytime(seconds: game.combinedPlaytimeSeconds))
        } else if !game.isInstalled {
            facts.append("Not Installed")
        } else if !showsPlatform {
            facts.append("Unplayed")
        }
        return facts.joined(separator: " · ")
    }

    private var accessibilityLabel: String {
        ([game.game.title, facts] + (game.game.isFavorite ? ["Favorite"] : [])).joined(separator: ", ")
    }

    /// Play in the middle and a menu in the corner, as Lar Video's cards have them; a click elsewhere opens the game.
    private var hoverActions: some View {
        let state = appState.playState(for: game)
        return ZStack(alignment: .topTrailing) {
            RoundedRectangle(
                cornerRadius: LarMetrics.artworkCornerRadius(side: min(width, height)), style: .continuous
            )
            .fill(.black.opacity(0.28))
            .allowsHitTesting(false)
            Button(state.title, systemImage: state.systemImage) { Task { await appState.play(game) } }
                .buttonStyle(CoverActionStyle(diameter: 44, font: .title3))
                .disabled(!state.isActionable)
                .help(state.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Menu {
                GameMenuItems(appState: appState, game: game)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(CoverActionStyle(diameter: 28, font: .callout))
            .fixedSize()
            .padding(LarSpacing.related)
        }
        .transition(.opacity)
    }
}

private struct CoverActionStyle: ButtonStyle {
    let diameter: CGFloat
    let font: Font
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(font.weight(.semibold))
            .foregroundStyle(isHovered ? .black : .white)
            .frame(width: diameter, height: diameter)
            .background(isHovered ? Color.white : Color.black.opacity(0.6), in: .circle)
            .contentShape(.circle)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { isHovered = $0 }
    }
}

/// What can be done with a game, the same in its card's menu, its context menu and its page's "…" menu.
struct GameMenuItems: View {
    @Bindable var appState: AppState
    let game: LibraryGame
    var includesOpen = true

    var body: some View {
        if includesOpen {
            Button("Show Details", systemImage: "info.circle") { appState.open(game) }
        }
        Button(
            game.game.isFavorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: game.game.isFavorite ? "star.slash" : "star"
        ) {
            Task { await appState.toggleFavorite(gameID: game.id) }
        }
        Divider()
        Button("Change Artwork…", systemImage: "photo") { appState.artworkPickerGame = game }
        Button("Refresh Artwork", systemImage: "arrow.clockwise") {
            Task { _ = await appState.scrapeArtwork(for: game) }
        }
        if let installation = appState.preferredInstallation(for: game) {
            Divider()
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.selectFile(
                    installation.customExecutablePath ?? installation.executablePath ?? installation.installPath,
                    inFileViewerRootedAtPath: ""
                )
            }
        } else {
            Divider()
            Button("Remove from Library", systemImage: "trash", role: .destructive) {
                Task { await appState.hideGame(gameID: game.id) }
            }
        }
    }
}

/// Games side by side under a title that opens the whole list.
struct GameShelf: View {
    @Bindable var appState: AppState
    let title: String
    let games: [LibraryGame]
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            Group {
                if let action { LarSectionLink(title, action: action) } else { LarSectionHeader(title) }
            }
            .padding(.horizontal, LarSpacing.page)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: LarMetrics.shelfSpacing) {
                    ForEach(games) { game in
                        GameCard(
                            appState: appState, game: game,
                            width: floor(LarMetrics.shelfCoverHeight * game.coverAspect(mode: appState.gridAspectMode)),
                            height: LarMetrics.shelfCoverHeight
                        )
                    }
                }
                .scrollTargetLayout()
                // Room for the covers' shadows, which the scroll view would cut off.
                .padding(.vertical, LarSpacing.related)
            }
            .contentMargins(.horizontal, LarSpacing.page, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.never)
            .padding(.vertical, -LarSpacing.related)
        }
    }
}

extension LibraryGame {
    /// The cover's width over its height: its own shape, as far as a shelf can take it, or a 2:3 poster.
    func coverAspect(mode: GridAspectMode, probed: Double? = nil) -> CGFloat {
        guard mode == .nativeBoxShape else { return 2.0 / 3.0 }
        let record = artwork[.cover] ?? artwork[.icon]
        let measured: Double? = if let width = record?.width, let height = record?.height, width > 0, height > 0 {
            Double(width) / Double(height)
        } else {
            probed
        }
        return CGFloat(min(max(measured ?? game.platformSystem.nativeBoxAspectRatio, 0.58), 1.9))
    }
}

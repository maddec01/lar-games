import AppKit
import ImageIO
import LarGamesCore
import SwiftUI

/// Lightweight local-file image loader with bounded NSCache, header-only aspect measurement,
/// and CGImageSource downsampling.
final class LocalImageCache: @unchecked Sendable {
    static let shared = LocalImageCache()

    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 250
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    private let aspectCache = NSCache<NSString, NSNumber>()

    /// Resolves an artwork record to a local file path (supporting both future relative `ArtworkCache/` paths
    /// and local source file paths discovered by scanners).
    static func resolveLocalPath(
        for record: GameArtworkRecord?,
        cacheRoot: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory
    ) -> String? {
        guard let record else { return nil }
        if let rel = record.localCachePath, !rel.isEmpty {
            if rel.hasPrefix("/") { return rel }
            return cacheRoot.appendingPathComponent(rel).path
        }
        if let source = record.sourceURL, source.hasPrefix("/") {
            return source
        }
        return nil
    }

    /// Reads image pixel aspect ratio directly from file headers (`CGImageSourceCopyPropertiesAtIndex`)
    /// without decoding pixels, so the adaptive shelf knows every cover's true proportions immediately.
    func imageAspectRatio(atPath path: String) -> Double? {
        let key = path as NSString
        if let cached = aspectCache.object(forKey: key) {
            let value = cached.doubleValue
            return value > 0 ? value : nil
        }
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "app" {
            aspectCache.setObject(NSNumber(value: 1.0), forKey: key)
            return 1.0
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double,
              w > 0, h > 0
        else {
            aspectCache.setObject(NSNumber(value: 0.0), forKey: key)
            return nil
        }
        let orientation = (props[kCGImagePropertyOrientation] as? Int) ?? 1
        let ratio = (orientation >= 5 && orientation <= 8) ? (h / w) : (w / h)
        aspectCache.setObject(NSNumber(value: ratio), forKey: key)
        return ratio
    }

    func loadThumbnail(atPath path: String, maxPixelSize: Int = 600) async -> NSImage? {
        let key = "\(path)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        return await Task.detached(priority: .utility) { [cache] () -> NSImage? in
            if Task.isCancelled { return nil }
            let url = URL(fileURLWithPath: path)
            if url.pathExtension.lowercased() == "app" {
                let icon = NSWorkspace.shared.icon(forFile: path)
                icon.size = NSSize(width: 256, height: 256)
                cache.setObject(icon, forKey: key, cost: 256 * 256 * 4)
                return icon
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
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

/// Clean, full-bleed game cover artwork with gaming-pop hover affordances (Play circle + `…` menu + ambient glow)
/// and collector-sleeve procedural fallback art (zero badge clutter over cover corners, zero muddy slabs).
struct GameCoverArtworkView: View {
    let libraryGame: LibraryGame
    let width: CGFloat
    let height: CGFloat
    let isSelected: Bool
    var onOpenDetail: (() -> Void)? = nil
    var onToggleFavorite: (() -> Void)? = nil
    var onHideGame: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedImage: NSImage?
    @State private var isHovered = false
    @State private var isPlayHovered = false
    @State private var isMenuHovered = false

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var palette: CollectorPalette.Swatch {
        CollectorPalette.swatch(for: libraryGame.game.syncID)
    }

    private var artworkSourcePath: String? {
        if let coverPath = LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.cover]) {
            return coverPath
        }
        if let iconPath = LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.icon]) {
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

    /// Detects severe aspect mismatch ONLY when the user explicitly chose Uniform 2:3 Posters
    /// and a wide banner (e.g. 460x215) is placed in a portrait slot.
    private func needsFittedBackdrop(_ image: NSImage) -> Bool {
        guard image.size.height > 0, height > 0 else { return false }
        let imageAspect = Double(image.size.width / image.size.height)
        let cardAspect = Double(width / height)
        return (imageAspect / cardAspect) > 1.72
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
                        Image(nsImage: loadedImage)
                            .resizable()
                            .interpolation(.medium)
                            .aspectRatio(contentMode: .fill)
                            .blur(radius: 16)
                            .overlay(Color.black.opacity(0.46))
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
            // Separate overlay constrained strictly to `(width, height)` so `.fit` foreground art is never stretched
            // by the blurred `.fill` backdrop's unconstrained layout width.
            .overlay {
                if let loadedImage, artworkSourcePath?.hasSuffix(".app") != true, needsFittedBackdrop(loadedImage) {
                    Image(nsImage: loadedImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: width - 10, maxHeight: height - 10)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .shadow(color: .black.opacity(0.50), radius: 8, y: 3)
                }
            }
            // Only show an ultra-clean update indicator when an update is actually pending — never noisy platform pills!
            .overlay(alignment: .topLeading) {
                if libraryGame.hasUpdateAvailable && !isHovered {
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
            // macOS hover affordances modeled after `lar-apple`'s `LarArtworkCard`: Play circle + top-trailing `…` menu
            .overlay {
                if isHovered, onOpenDetail != nil {
                    hoverOverlay(cornerRadius: cornerRadius)
                }
            }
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
                guard let path = artworkSourcePath else {
                    loadedImage = nil
                    return
                }
                let maxPx = Int(max(width, height) * 2.2)
                let img = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: max(420, min(maxPx, 760)))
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
                .fill(Color.black.opacity(0.24))
                .allowsHitTesting(false)

            if let onOpenDetail {
                Button(action: onOpenDetail) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isPlayHovered ? Color.black : Color.white)
                        .offset(x: 1)
                        .frame(width: 44, height: 44)
                        .background(
                            isPlayHovered ? Color.white.opacity(0.95) : Color.black.opacity(0.62),
                            in: Circle()
                        )
                        .overlay {
                            Circle().strokeBorder(Color.white.opacity(isPlayHovered ? 0 : 0.28), lineWidth: 0.75)
                        }
                        .scaleEffect(isPlayHovered ? 1.08 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: isPlayHovered)
                }
                .buttonStyle(.plain)
                .onHover { isPlayHovered = $0 }
                .help("Open \(libraryGame.game.title)")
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
            // Soft studio rim glow
            RadialGradient(
                colors: [palette.glow.opacity(0.28), Color.clear],
                center: .topTrailing,
                startRadius: 8,
                endRadius: max(width, height) * 0.9
            )
            // Subtle case-spine highlight along the leading edge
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
    /// rich studio palette + case spine + large crisp platform silhouette (NEVER repeating the title twice).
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

    nonisolated static let shelfSpacing: CGFloat = 18
    nonisolated static let horizontalPadding: CGFloat = 24

    @State private var containerWidth: CGFloat = 900

    var body: some View {
        let displayedGames = appState.filteredGames
        let aspectMap = measureArtworkAspects(for: displayedGames)
        let available = max(240, containerWidth - Self.horizontalPadding * 2)
        let rows = AdaptiveShelfPacker.pack(
            games: displayedGames,
            availableWidth: available,
            mode: appState.gridAspectMode,
            artworkAspects: aspectMap,
            spacing: Self.shelfSpacing
        )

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
                            }
                        }
                        .padding(.horizontal, Self.horizontalPadding)
                        .padding(.top, 16)
                        .padding(.bottom, 28)
                    }
                    .onGeometryChange(for: CGFloat.self) { geo in
                        geo.size.width
                    } action: { newWidth in
                        if abs(newWidth - containerWidth) > 1 {
                            containerWidth = newWidth
                        }
                    }
                    .onChange(of: rows.map { "\($0.index):\($0.entries.map(\.id).joined(separator: ","))" }) { _, _ in
                        packedRows = rows
                    }
                    .onAppear {
                        packedRows = rows
                        if let selectedID = appState.selectedGameID,
                           displayedGames.contains(where: { $0.id == selectedID }) {
                            proxy.scrollTo(selectedID, anchor: .center)
                        }
                    }
                    .onChange(of: appState.selectedGameID) { _, newID in
                        guard let newID, displayedGames.contains(where: { $0.id == newID }) else { return }
                        withAnimation(.easeOut(duration: 0.16)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func shelfCard(entry: ShelfRow.Entry, artworkHeight: CGFloat) -> some View {
        let item = entry.game
        return VStack(alignment: .leading, spacing: 7) {
            GameCoverArtworkView(
                libraryGame: item,
                width: entry.width,
                height: artworkHeight,
                isSelected: appState.selectedGameID == item.id,
                onOpenDetail: {
                    appState.selectedGameID = item.id
                    onOpenDetail(item)
                },
                onToggleFavorite: {
                    Task { await appState.toggleFavorite(gameID: item.id) }
                },
                onHideGame: {
                    Task { await appState.hideGame(gameID: item.id) }
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onTapGesture {
                appState.selectedGameID = item.id
                onOpenDetail(item)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                Text(verbatim: item.game.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .larSingleLine()

                HStack(spacing: 5) {
                    PlatformGlyphView(system: item.game.platformSystem, size: 11)
                        .foregroundStyle(.secondary)

                    Text(verbatim: captionSubtitle(for: item))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .larSingleLine()

                    if item.game.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                            .layoutPriority(1)
                    }
                }
            }
            .frame(width: entry.width, alignment: .leading)
        }
        .frame(width: entry.width, alignment: .leading)
        .contextMenu {
            Button("Show Details") {
                appState.selectedGameID = item.id
                onOpenDetail(item)
            }
            Button(item.game.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                Task { await appState.toggleFavorite(gameID: item.id) }
            }
            if !item.isInstalled {
                Divider()
                Button("Remove from Library", role: .destructive) {
                    Task { await appState.hideGame(gameID: item.id) }
                }
            }
        }
    }

    private func captionSubtitle(for item: LibraryGame) -> String {
        var parts = [item.game.platformSystem.displayName]
        if item.combinedPlaytimeSeconds > 0 {
            parts.append(AppState.formatPlaytime(seconds: item.combinedPlaytimeSeconds))
        } else if !item.isInstalled {
            parts.append("Not Installed")
        }
        return parts.joined(separator: " · ")
    }

    private func measureArtworkAspects(for games: [LibraryGame]) -> [String: Double] {
        var map: [String: Double] = [:]
        map.reserveCapacity(games.count)
        for item in games {
            if let record = item.artwork[.cover] ?? item.artwork[.icon] {
                if let w = record.width, let h = record.height, w > 0, h > 0 {
                    map[item.id] = Double(w) / Double(h)
                } else if let path = LocalImageCache.resolveLocalPath(for: record),
                          let ratio = LocalImageCache.shared.imageAspectRatio(atPath: path) {
                    map[item.id] = ratio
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
        ContentUnavailableView {
            Label(
                appState.searchText.isEmpty ? "No Games Found" : "No Matching Games",
                systemImage: appState.searchText.isEmpty ? "gamecontroller" : "magnifyingglass"
            )
        } description: {
            if appState.searchText.isEmpty {
                Text("Add a ROM folder or Steam library in Settings, or refresh your library.")
            } else {
                Text("Try clearing your search or platform filter.")
            }
        } actions: {
            if appState.searchText.isEmpty {
                Button("Refresh Library") {
                    Task { await appState.scanLibrary() }
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button("Clear Search") {
                    appState.searchText = ""
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

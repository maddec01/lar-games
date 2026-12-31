import AppKit
import ImageIO
import LarGamesCore
import SwiftUI

/// Lightweight local-file image loader with bounded NSCache and CGImageSource downsampling.
final class LocalImageCache: @unchecked Sendable {
    static let shared = LocalImageCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 250
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    /// Resolves an artwork record to a local file path (supporting both future relative `ArtworkCache/` paths
    /// and local source file paths discovered by scanners).
    static func resolveLocalPath(for record: GameArtworkRecord?, cacheRoot: URL = LarGamesPaths.defaultLocal().artworkCacheDirectory) -> String? {
        guard let record else { return nil }
        if let rel = record.localCachePath, !rel.isEmpty {
            if rel.hasPrefix("/") {
                return rel
            }
            return cacheRoot.appendingPathComponent(rel).path
        }
        if let source = record.sourceURL, source.hasPrefix("/") {
            return source
        }
        return nil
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

/// Deterministic FNV-1a 64-bit hash over UTF-8 bytes so procedural card hues are stable across restarts
/// and never trap on `Int.min`.
enum DeterministicColorSeed {
    static func hue(for identifier: String) -> Double {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in identifier.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Double(hash % 360) / 360.0
    }
}

struct GameCoverThumbnailView: View {
    let libraryGame: LibraryGame
    let aspectRatio: Double
    let isSelected: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var loadedImage: NSImage?
    @State private var isHovering = false

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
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

    var body: some View {
        // Color.clear sets the exact aspect-ratio bounds BEFORE overlaying `.fill` artwork so mismatched
        // image proportions (e.g. 460x215 Steam headers or square covers) never overflow or clip badges.
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let loadedImage {
                    if artworkSourcePath?.hasSuffix(".app") == true {
                        proceduralBackdrop
                            .overlay {
                                Image(nsImage: loadedImage)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .padding(24)
                                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                            }
                    } else {
                        Image(nsImage: loadedImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    }
                } else {
                    proceduralFallbackCard
                }
            }
            .overlay(alignment: .top) {
                topBadges
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? accentColor
                            : (isHovering ? Color.primary.opacity(0.28) : Color.primary.opacity(0.11)),
                        lineWidth: isSelected ? 2.5 : 1
                    )
            }
            .shadow(
                color: .black.opacity(isSelected ? 0.30 : (isHovering ? 0.22 : 0.12)),
                radius: isSelected ? 10 : (isHovering ? 7 : 4),
                y: isSelected ? 4 : (isHovering ? 3 : 2)
            )
            .scaleEffect(isHovering ? 1.015 : 1.0)
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .onHover { isHovering = $0 }
            .task(id: artworkTaskID) {
                guard let path = artworkSourcePath else {
                    loadedImage = nil
                    return
                }
                let img = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: 520)
                guard !Task.isCancelled else { return }
                loadedImage = img
            }
            .onDisappear {
                loadedImage = nil
            }
    }

    private var topBadges: some View {
        HStack(spacing: 5) {
            Text(libraryGame.game.platformSystem.shortBadge)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.4)
                .foregroundStyle(.white)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(.black.opacity(0.68))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                )

            Spacer()

            if libraryGame.hasUpdateAvailable {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().strokeBorder(.black.opacity(0.6), lineWidth: 1))
                    .help("Update available")
            }

            if libraryGame.game.isFavorite {
                Image(systemName: "star.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.yellow)
                    .padding(4)
                    .background(Circle().fill(.black.opacity(0.58)))
            }
        }
        .padding(8)
    }

    private var proceduralBackdrop: some View {
        let hue = DeterministicColorSeed.hue(for: libraryGame.game.syncID)
        return ZStack {
            LinearGradient(
                colors: [
                    Color(hue: hue, saturation: 0.42, brightness: 0.30),
                    Color(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1.0), saturation: 0.36, brightness: 0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color.white.opacity(0.10), Color.clear],
                center: .topLeading,
                startRadius: 4,
                endRadius: 150
            )
        }
    }

    private var proceduralFallbackCard: some View {
        ZStack {
            proceduralBackdrop
            VStack(spacing: 10) {
                Spacer(minLength: 22)
                Image(systemName: libraryGame.game.platformSystem.sfSymbolName)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.white.opacity(0.50))
                Text(libraryGame.game.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 12)
                Spacer(minLength: 10)
            }
        }
    }
}

struct LibraryGridView: View {
    @Bindable var appState: AppState
    @Binding var columnCount: Int
    let onOpenDetail: (LibraryGame) -> Void

    private static let minCardWidth: CGFloat = 156
    private static let gridSpacing: CGFloat = 18
    private static let horizontalPadding: CGFloat = 22

    private let columns = [
        GridItem(.adaptive(minimum: minCardWidth, maximum: 196), spacing: gridSpacing, alignment: .top),
    ]

    var body: some View {
        let displayedGames = appState.filteredGames

        VStack(spacing: 0) {
            filterHeader(count: displayedGames.count)
            Divider()

            if displayedGames.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(displayedGames) { item in
                                Button {
                                    appState.selectedGameID = item.id
                                    onOpenDetail(item)
                                } label: {
                                    VStack(alignment: .leading, spacing: 7) {
                                        GameCoverThumbnailView(
                                            libraryGame: item,
                                            aspectRatio: item.game.platformSystem.cardAspectRatio(for: appState.gridAspectMode),
                                            isSelected: appState.selectedGameID == item.id
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.game.title)
                                                .font(.callout.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            HStack(spacing: 5) {
                                                Text(item.game.platformSystem.displayName)
                                                if item.combinedPlaytimeSeconds > 0 {
                                                    Text("·")
                                                    Text(AppState.formatPlaytime(seconds: item.combinedPlaytimeSeconds))
                                                } else if !item.isInstalled {
                                                    Text("·")
                                                    Text("Not Installed")
                                                }
                                            }
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        }
                                        .padding(.horizontal, 2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                                .contextMenu {
                                    Button(item.game.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                                        Task { await appState.toggleFavorite(gameID: item.id) }
                                    }
                                    Button("Show Details") {
                                        appState.selectedGameID = item.id
                                        onOpenDetail(item)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, Self.horizontalPadding)
                        .padding(.vertical, 20)
                    }
                    .onGeometryChange(for: Int.self) { proxy in
                        let available = max(0, proxy.size.width - (Self.horizontalPadding * 2))
                        return max(1, Int((available + Self.gridSpacing) / (Self.minCardWidth + Self.gridSpacing)))
                    } action: { newCount in
                        columnCount = newCount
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

    private func filterHeader(count: Int) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(appState.selectedSection.title)
                    .font(.title3.weight(.semibold))
                Text("\(count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
            }

            Spacer()

            Picker("Filter", selection: $appState.filterMode) {
                ForEach(LibraryFilterMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 280)

            Picker("Sort", selection: $appState.sortMode) {
                ForEach(LibrarySortMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 146)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(
                appState.searchText.isEmpty ? "No Games Found" : "No Matching Games",
                systemImage: appState.searchText.isEmpty ? "gamecontroller" : "magnifyingglass"
            )
        } description: {
            if appState.searchText.isEmpty {
                Text("Add a ROM folder or Steam library in Settings, or rescan your existing libraries.")
            } else {
                Text("Try clearing your search filter.")
            }
        } actions: {
            if appState.searchText.isEmpty {
                Button("Rescan Library") {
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

import AppKit
import ImageIO
import LarGamesCore
import SwiftUI

/// Lightweight local-file image loader with bounded NSCache and CGImageSource downsampling.
/// PR 3 extends this with multi-provider network fetching, disk caching, and Change Artwork UI.
final class LocalImageCache: @unchecked Sendable {
    static let shared = LocalImageCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 250
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    func loadThumbnail(atPath path: String, maxPixelSize: Int = 600) async -> NSImage? {
        let key = "\(path)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        return await Task.detached(priority: .utility) { [cache] () -> NSImage? in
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

struct GameCoverThumbnailView: View {
    let libraryGame: LibraryGame
    let aspectRatio: Double
    let isSelected: Bool

    @State private var loadedImage: NSImage?

    private var accentColor: Color {
        Color(
            red: LarBrandGeometry.accentSRGB.r,
            green: LarBrandGeometry.accentSRGB.g,
            blue: LarBrandGeometry.accentSRGB.b
        )
    }

    private var artworkSourcePath: String? {
        if let coverPath = libraryGame.artwork[.cover]?.localCachePath {
            return coverPath
        }
        if let iconPath = libraryGame.artwork[.icon]?.localCachePath {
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

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let loadedImage {
                if artworkSourcePath?.hasSuffix(".app") == true {
                    proceduralBackdrop
                        .overlay(
                            Image(nsImage: loadedImage)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .padding(26)
                        )
                } else {
                    Image(nsImage: loadedImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }
            } else {
                proceduralFallbackCard
            }

            // Top badges (platform + update dot + favorite)
            VStack {
                HStack(spacing: 4) {
                    Text(libraryGame.game.platformSystem.shortBadge)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(.black.opacity(0.62)))

                    Spacer()

                    if libraryGame.hasUpdateAvailable {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 7, height: 7)
                            .help("Update available")
                    }
                    if libraryGame.game.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.yellow)
                            .shadow(color: .black.opacity(0.5), radius: 2)
                    }
                }
                .padding(8)
                Spacer()
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? accentColor : Color.primary.opacity(0.10),
                    lineWidth: isSelected ? 2.5 : 1
                )
        )
        .shadow(color: .black.opacity(isSelected ? 0.30 : 0.14), radius: isSelected ? 10 : 4, y: isSelected ? 4 : 2)
        .task(id: artworkSourcePath) {
            if let path = artworkSourcePath {
                loadedImage = await LocalImageCache.shared.loadThumbnail(atPath: path, maxPixelSize: 520)
            } else {
                loadedImage = nil
            }
        }
    }

    private var proceduralBackdrop: some View {
        let hue = Double(abs(libraryGame.game.canonicalKey.hashValue) % 360) / 360.0
        return LinearGradient(
            colors: [
                Color(hue: hue, saturation: 0.38, brightness: 0.28),
                Color(hue: hue, saturation: 0.30, brightness: 0.14),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private var proceduralFallbackCard: some View {
        ZStack {
            proceduralBackdrop
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: libraryGame.game.platformSystem.sfSymbolName)
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                Text(libraryGame.game.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 12)
                Spacer()
            }
        }
    }
}

struct LibraryGridView: View {
    @Bindable var appState: AppState
    let onOpenDetail: (LibraryGame) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 156, maximum: 196), spacing: 18, alignment: .top),
    ]

    var body: some View {
        VStack(spacing: 0) {
            filterHeader
            Divider()

            if appState.filteredGames.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(appState.filteredGames) { item in
                            Button {
                                appState.selectedGameID = item.id
                                onOpenDetail(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    GameCoverThumbnailView(
                                        libraryGame: item,
                                        aspectRatio: item.game.platformSystem.cardAspectRatio(for: appState.gridAspectMode),
                                        isSelected: appState.selectedGameID == item.id
                                    )
                                    Text(item.game.title)
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(item.game.platformSystem.displayName)
                                        if item.combinedPlaytimeSeconds > 0 {
                                            Text("·")
                                            Text(AppState.formatPlaytime(seconds: item.combinedPlaytimeSeconds))
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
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
                    .padding(20)
                }
            }
        }
    }

    private var filterHeader: some View {
        HStack(spacing: 12) {
            Text(appState.selectedSection.title)
                .font(.title3.weight(.semibold))
            Text("\(appState.filteredGames.count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.07)))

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
            .frame(width: 140)
        }
        .padding(.horizontal, 20)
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

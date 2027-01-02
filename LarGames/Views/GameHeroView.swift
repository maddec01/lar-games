import LarGamesCore
import SwiftUI

/// What is done to the image, away from the main thread, before it's shown.
enum ArtworkTreatment: String {
    case none
    /// Without clear margins, which would set a logo off the page's inset.
    case trimmed
    /// A handful of pixels to stretch into a wash of its colors.
    case ambient
}

/// One of a game's images at a given size, from memory at once where it's there and from disk otherwise.
struct GameArtwork<Content: View>: View {
    let game: LibraryGame
    let slot: ArtworkSlot
    let cacheRoot: URL
    var pixelSize = 1600
    var treatment = ArtworkTreatment.none
    @ViewBuilder let content: (NSImage?) -> Content

    @State private var loaded: (key: String, image: NSImage)?

    private var key: String {
        let record = game.artwork[slot]
        return "\(slot.rawValue)|\(treatment.rawValue)|\(game.id)|\(record?.updatedAt.timeIntervalSince1970 ?? 0)|\(pixelSize)"
    }

    private var image: NSImage? {
        if let loaded, loaded.key == key { return loaded.image }
        return LocalImageCache.shared.cachedImage(forKey: key)
    }

    var body: some View {
        content(game.artwork[slot] == nil ? nil : image)
            .task(id: key) {
                let key = key
                guard let record = game.artwork[slot] else { return }
                if let image = LocalImageCache.shared.cachedImage(forKey: key) {
                    loaded = (key, image)
                    return
                }
                // Moving quickly through games in Couch Mode loads only the one it stops on.
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                var image = await LocalImageCache.shared.loadArtworkThumbnail(
                    for: record, cacheRoot: cacheRoot, maxPixelSize: pixelSize,
                    versionToken: String(record.updatedAt.timeIntervalSince1970)
                )
                if treatment != .none, let untreated = image {
                    let treatment = treatment
                    image = await Task.detached {
                        treatment == .trimmed
                            ? LocalImageCache.trimmingClearEdges(of: untreated)
                            : LocalImageCache.shared.ambientImage(for: untreated, key: key)
                    }.value
                }
                guard let image, !Task.isCancelled else { return }
                LocalImageCache.shared.store(image, forKey: key)
                withAnimation(LarMotion.reveal) { loaded = (key, image) }
            }
    }
}

/// A game's key art filling the space it's given, or without any the colors of its cover.
struct GameBackdrop: View {
    let game: LibraryGame
    let cacheRoot: URL

    var body: some View {
        GameArtwork(game: game, slot: .hero, cacheRoot: cacheRoot) { hero in
            Color.clear.overlay(alignment: .top) {
                if let hero {
                    Image(nsImage: hero).resizable().scaledToFill().transition(.opacity)
                } else {
                    GameAmbience(game: game, cacheRoot: cacheRoot)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// The colors of a game's cover, or its sleeve's, as a soft wash.
struct GameAmbience: View {
    let game: LibraryGame
    let cacheRoot: URL

    var body: some View {
        GameArtwork(
            game: game, slot: .cover, cacheRoot: cacheRoot, pixelSize: 480, treatment: .ambient
        ) { ambient in
            let palette = CollectorPalette.swatch(for: game.game.syncID)
            LinearGradient(
                colors: [palette.top, palette.bottom], startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .overlay {
                if let ambient { Image(nsImage: ambient).resizable().interpolation(.high) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A game's logo, or its name set large.
struct GameTitleArt: View {
    let game: LibraryGame
    let cacheRoot: URL
    var maxLogoSize = CGSize(width: 380, height: 110)
    var font: Font = .system(size: 34, weight: .bold)

    var body: some View {
        GameArtwork(game: game, slot: .logo, cacheRoot: cacheRoot, pixelSize: 800, treatment: .trimmed) { logo in
            if let logo {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxLogoSize.width, maxHeight: maxLogoSize.height, alignment: .bottomLeading)
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
            } else {
                Text(verbatim: game.game.title)
                    .font(font)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(game.game.title)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A game's facts on one line: where it's from, and how it stands on this Mac.
struct GameFactsLine: View {
    let appState: AppState
    let game: LibraryGame
    var glyphSize: CGFloat = 16
    var showsPlay = false

    var body: some View {
        HStack(spacing: LarSpacing.related) {
            PlatformGlyphView(system: game.game.platformSystem, size: glyphSize)
            Text(verbatim: facts)
            if game.hasUpdateAvailable {
                LarTag("Update Available", systemImage: "arrow.down.circle.fill", tint: LarColor.warning)
            }
        }
        .lineLimit(1)
    }

    private var facts: String {
        var facts = [game.sourceLabel(installation: appState.preferredInstallation(for: game))]
        if !game.isInstalled { facts.append("Not Installed") }
        if showsPlay {
            if game.combinedPlaytimeSeconds > 0 {
                facts.append("\(AppState.formatPlaytime(seconds: game.combinedPlaytimeSeconds)) played")
            }
            if let last = game.lastPlayedAt { facts.append("Last played \(last.larRelativeDay)") }
        }
        return facts.joined(separator: "  ·  ")
    }
}

extension Date {
    /// Today or Yesterday, else the day, with its year only when it isn't this one.
    var larRelativeDay: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return "today" }
        if calendar.isDateInYesterday(self) { return "yesterday" }
        if calendar.isDate(self, equalTo: .now, toGranularity: .year) {
            return formatted(.dateTime.day().month(.abbreviated))
        }
        return formatted(.dateTime.day().month(.abbreviated).year())
    }

    var larDayTitle: String {
        let day = larRelativeDay
        return day.prefix(1).uppercased() + day.dropFirst()
    }
}

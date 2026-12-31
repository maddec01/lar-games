import AppKit
import LarGamesCore
import SwiftUI

/// Full-bleed cinematic Game Detail page inspired by `lar-apple`'s `LarHeroHeader`,
/// with ambient color wash, bold gaming-pop Play CTA, uncluttered metadata strip, and native installation rows.
struct GameDetailView: View {
    @Bindable var appState: AppState
    let libraryGame: LibraryGame
    var confirmTrigger: Int = 0
    let onBack: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var heroImage: NSImage?
    @State private var logoImage: NSImage?
    @State private var showingOverrides = false
    @State private var launchNote: String?

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var palette: CollectorPalette.Swatch {
        CollectorPalette.swatch(for: libraryGame.game.syncID)
    }

    private var effectiveDisplayPolicy: DisplayPolicy {
        libraryGame.override?.displayPolicy ?? appState.globalDisplayPolicy
    }

    private var heroArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.hero])
    }

    private var logoArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.logo])
    }

    private var artworkTaskID: String {
        let heroTs = libraryGame.artwork[.hero]?.updatedAt.timeIntervalSince1970 ?? 0
        let logoTs = libraryGame.artwork[.logo]?.updatedAt.timeIntervalSince1970 ?? 0
        return "\(libraryGame.id)|\(heroArtworkPath ?? "")|\(heroTs)|\(logoArtworkPath ?? "")|\(logoTs)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                cinematicHeroHeader

                VStack(alignment: .leading, spacing: 26) {
                    if let launchNote {
                        launchNoteBanner(launchNote)
                    }

                    overviewStrip
                    installationsSection
                }
                .padding(.horizontal, 32)
                .padding(.top, 22)
                .padding(.bottom, 36)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $showingOverrides) {
            GameOverridesSheet(
                libraryGame: libraryGame,
                globalDisplayPolicy: appState.globalDisplayPolicy,
                onSave: { updated, instID, customExe, customPrefix in
                    await appState.saveOverride(
                        updated,
                        installationID: instID,
                        customExecutablePath: customExe,
                        winePrefixPath: customPrefix
                    )
                },
                onReset: { instID in
                    await appState.clearOverride(
                        gameID: libraryGame.id,
                        installationID: instID
                    )
                }
            )
        }
        .onChange(of: libraryGame.id) { _, _ in
            launchNote = nil
        }
        .onChange(of: confirmTrigger) { _, newValue in
            guard newValue > 0 else { return }
            triggerPrimaryAction()
        }
        .task(id: artworkTaskID) {
            heroImage = nil
            logoImage = nil
            if let heroPath = heroArtworkPath {
                let loaded = await LocalImageCache.shared.loadThumbnail(atPath: heroPath, maxPixelSize: 1600)
                guard !Task.isCancelled else { return }
                heroImage = loaded
            }
            if let logoPath = logoArtworkPath {
                let loaded = await LocalImageCache.shared.loadThumbnail(atPath: logoPath, maxPixelSize: 640)
                guard !Task.isCancelled else { return }
                logoImage = loaded
            }
        }
    }

    private func triggerPrimaryAction() {
        if let primary = libraryGame.primaryInstallation {
            let target = primary.customExecutablePath ?? primary.executablePath ?? primary.installPath
            launchNote = "Game launching is coming soon. Resolved target: \(target)"
        } else {
            launchNote = "Remote installation is coming soon."
        }
    }

    private var heroEyebrowText: String {
        let platform = libraryGame.game.platformSystem.displayName
        guard let primary = libraryGame.primaryInstallation else {
            return "\(platform) · Not Installed"
        }
        let build = buildLabel(primary)
        if build.lowercased().hasPrefix(platform.lowercased()) {
            return build
        }
        return "\(platform) · \(build)"
    }

    private var heroFactsLine: String {
        var facts: [String] = []
        if libraryGame.combinedPlaytimeSeconds > 0 {
            facts.append("\(AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds)) played")
        } else {
            facts.append("Unplayed")
        }
        if let lastPlayed = libraryGame.lastPlayedAt {
            facts.append("Last played \(lastPlayed.formatted(date: .abbreviated, time: .omitted))")
        }
        facts.append(effectiveDisplayPolicy.title)
        return facts.joined(separator: "  ·  ")
    }

    /// Full-bleed edge-to-edge hero inspired by `LarWideCinematicHero`, bleeding up beneath the title bar
    /// and dissolving gracefully into the page surface with dominant-color atmosphere.
    private var cinematicHeroHeader: some View {
        let heroHeight: CGFloat = 340
        let pageBackground = Color(nsColor: .windowBackgroundColor)

        return Color.clear
            .frame(height: heroHeight)
            .overlay {
                if let heroImage {
                    Image(nsImage: heroImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [palette.top, palette.bottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        RadialGradient(
                            colors: [palette.glow.opacity(0.32), Color.clear],
                            center: .topTrailing,
                            startRadius: 20,
                            endRadius: 480
                        )
                        // Subtle large platform hardware silhouette on trailing side (like `LarHeroSeededWash`)
                        HStack {
                            Spacer()
                            PlatformGlyphView(
                                system: libraryGame.game.platformSystem,
                                size: 164,
                                color: .white.opacity(0.11)
                            )
                            .padding(.trailing, 54)
                            .padding(.bottom, 16)
                        }
                    }
                }
            }
            // Leading readability wash + smooth bottom dissolve into the page surface
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.72), location: 0.0),
                        .init(color: .black.opacity(0.28), location: 0.48),
                        .init(color: .clear, location: 0.80),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .overlay {
                if colorScheme == .dark {
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.24), location: 0.0),
                            .init(color: .clear, location: 0.25),
                            .init(color: pageBackground.opacity(0.42), location: 0.68),
                            .init(color: pageBackground, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    // In Light mode, keep a clean photographic bottom scrim ending cleanly against the light page
                    // (matching `LarFullBleedHero.scrim` so dark art never leaves a muddy grey band).
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.22), location: 0.0),
                            .init(color: .clear, location: 0.28),
                            .init(color: .black.opacity(0.48), location: 0.72),
                            .init(color: .black.opacity(0.78), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .overlay(alignment: .topLeading) {
                Button(action: onBack) {
                    Label("Library", systemImage: "chevron.left")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(.black.opacity(0.40))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
                        )
                }
                .buttonStyle(.plain)
                .padding(.leading, 28)
                .padding(.top, 46)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 7) {
                        PlatformGlyphView(
                            system: libraryGame.game.platformSystem,
                            size: 14,
                            color: .white.opacity(0.88)
                        )
                        Text(heroEyebrowText)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.86))
                        if libraryGame.hasUpdateAvailable {
                            Text("·")
                                .foregroundStyle(.white.opacity(0.6))
                            Label("Update Available", systemImage: "arrow.down.circle.fill")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    }

                    if let logoImage {
                        Image(nsImage: logoImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: 360, maxHeight: 88, alignment: .leading)
                            .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
                    } else {
                        Text(libraryGame.game.title)
                            .font(.system(size: 38, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                            .lineLimit(2)
                    }

                    Text(heroFactsLine)
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.78))

                    heroActionRow
                        .padding(.top, 4)
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 26)
            }
            .clipped()
    }

    private var heroActionRow: some View {
        HStack(spacing: 10) {
            Button(action: triggerPrimaryAction) {
                Label(
                    libraryGame.isInstalled ? "Play" : "Install",
                    systemImage: libraryGame.isInstalled ? "play.fill" : "arrow.down.circle"
                )
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LarTheme.brandFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.24), lineWidth: 0.75)
                )
                .shadow(color: LarTheme.brandFill.opacity(0.55), radius: 12, y: 4)
            }
            .buttonStyle(.plain)

            Button {
                Task { await appState.toggleFavorite(gameID: libraryGame.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: libraryGame.game.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(libraryGame.game.isFavorite ? Color.yellow : Color.white)
                    Text(libraryGame.game.isFavorite ? "Favorited" : "Favorite")
                        .foregroundStyle(.white)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(height: 38)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)

            Button {
                showingOverrides = true
            } label: {
                Label("Game Options…", systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.white.opacity(0.14))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                    )
            }
            .buttonStyle(.plain)

            if !libraryGame.isInstalled {
                Button(role: .destructive) {
                    Task {
                        await appState.hideGame(gameID: libraryGame.id)
                        onBack()
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 38, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.white.opacity(0.14))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
                .help("Remove from Library")
            }

            Spacer()
        }
    }

    private func launchNoteBanner(_ note: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(accentColor)
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    /// Clean, uncluttered editorial metadata strip (no cramped wireframe cards).
    private var overviewStrip: some View {
        HStack(alignment: .top, spacing: 36) {
            detailMetric(
                label: "PLAYTIME",
                value: AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds),
                caption: libraryGame.lastPlayedAt.map { "Last played \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "No recorded sessions"
            )
            detailMetric(
                label: "DISPLAY MODE",
                value: effectiveDisplayPolicy.title,
                caption: libraryGame.override?.displayPolicy != nil ? "Per-game override" : "Global default"
            )
            detailMetric(
                label: "SAVE VAULT",
                value: "Not Configured",
                caption: "Automatic snapshots coming soon"
            )
            Spacer(minLength: 0)
        }
        .padding(.bottom, 4)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func detailMetric(label: String, value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, 16)
    }

    private var installationsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Installations")
                .font(.title3.weight(.semibold))

            if libraryGame.installations.isEmpty {
                Text("Not currently installed on this Mac.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(libraryGame.installations.enumerated()), id: \.element.id) { index, inst in
                        HStack(spacing: 14) {
                            PlatformGlyphView(
                                system: inst.buildVariant == .windows ? .windows : libraryGame.game.platformSystem,
                                size: 20
                            )
                            .foregroundStyle(.secondary)
                            .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(buildLabel(inst))
                                        .font(.subheadline.weight(.semibold))
                                    if inst.id == libraryGame.primaryInstallation?.id && libraryGame.installations.count > 1 {
                                        Text("Primary")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(accentColor)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)))
                                    }
                                }
                                Text(inst.installPath)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer()

                            Button("Reveal in Finder") {
                                NSWorkspace.shared.selectFile(
                                    inst.customExecutablePath ?? inst.executablePath ?? inst.installPath,
                                    inFileViewerRootedAtPath: ""
                                )
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        if index < libraryGame.installations.count - 1 {
                            Divider()
                                .padding(.leading, 56)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
            }
        }
    }

    private func buildLabel(_ inst: GameInstallation) -> String {
        switch inst.buildVariant {
        case .macOS: return "macOS Native (\(inst.installOwner.rawValue.capitalized))"
        case .windows: return "Windows ARM64 Runtime (\(inst.installOwner.rawValue.capitalized))"
        case .rom: return "ROM (\(libraryGame.game.platformSystem.displayName))"
        }
    }
}

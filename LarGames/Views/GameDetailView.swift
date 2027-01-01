import AppKit
import LarGamesCore
import SwiftUI

/// Adaptive macOS Game Detail page inspired by `lar-apple`'s `LarHeroHeader`:
/// - Dark mode: full-bleed cinematic hero bleeding cleanly beneath the translucent toolbar and dissolving into the page.
/// - Light mode: luminous `LarWideHero`-style ambient tint wash with a crisp rounded cover card beside bold dark typography,
///   avoiding harsh black-to-white cliffs and dark toolbar bands.
struct GameDetailView: View {
    @Bindable var appState: AppState
    let libraryGame: LibraryGame
    var confirmTrigger: Int = 0
    let onBack: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var heroImage: NSImage?
    @State private var coverImage: NSImage?
    @State private var logoImage: NSImage?
    @State private var showingOverrides = false
    @State private var showingArtworkPicker = false
    @State private var confirmingReleaseLock = false
    @State private var launchNote: String?

    private var accentColor: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var palette: CollectorPalette.Swatch {
        CollectorPalette.swatch(for: libraryGame.game.syncID)
    }

    private var effectiveDisplayPolicy: DisplayPolicy {
        appState.effectiveDisplayPolicy(for: libraryGame)
    }

    private var resolvedDisplay: ResolvedDisplayPolicy {
        appState.resolvedDisplayPolicy(for: libraryGame)
    }

    private var activeSession: ActiveSessionState? {
        appState.activeSession(for: libraryGame.id)
    }

    private var isLaunchingDismissedPending: Bool {
        activeSession?.status == .launching && activeSession?.uiDismissedLaunchBanner == true
    }

    private var isPreparingLaunch: Bool {
        appState.launchingGameIDs.contains(libraryGame.id)
    }

    private var isInstalling: Bool {
        appState.installingGameID == libraryGame.id
    }

    private var activeInstallProgressText: String? {
        isInstalling ? appState.installProgressByGameID[libraryGame.id] : nil
    }

    private var installOutcomeBannerText: String? {
        isInstalling ? nil : appState.installStatusBannerByGameID[libraryGame.id]
    }

    private var heroArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.hero], cacheRoot: appState.paths.artworkCacheDirectory)
    }

    private var coverArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.cover], cacheRoot: appState.paths.artworkCacheDirectory)
            ?? LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.icon], cacheRoot: appState.paths.artworkCacheDirectory)
    }

    private var logoArtworkPath: String? {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.logo], cacheRoot: appState.paths.artworkCacheDirectory)
    }

    private var artworkTaskID: String {
        let heroTs = libraryGame.artwork[.hero]?.updatedAt.timeIntervalSince1970 ?? 0
        let coverTs = libraryGame.artwork[.cover]?.updatedAt.timeIntervalSince1970 ?? 0
        let iconTs = libraryGame.artwork[.icon]?.updatedAt.timeIntervalSince1970 ?? 0
        let logoTs = libraryGame.artwork[.logo]?.updatedAt.timeIntervalSince1970 ?? 0
        return "\(libraryGame.id)|\(heroArtworkPath ?? "")|\(heroTs)|\(coverArtworkPath ?? "")|\(coverTs)|\(iconTs)|\(logoArtworkPath ?? "")|\(logoTs)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if colorScheme == .dark {
                    darkCinematicHeroHeader
                } else {
                    lightAmbientHeroHeader
                }

                VStack(alignment: .leading, spacing: 26) {
                    if let active = activeSession {
                        activeSessionBanner(active)
                    } else if let progress = activeInstallProgressText {
                        launchNoteBanner(progress, onDismiss: nil)
                    } else if let launchNote {
                        launchNoteBanner(launchNote) {
                            self.launchNote = nil
                        }
                    } else if let outcome = installOutcomeBannerText {
                        launchNoteBanner(outcome) {
                            appState.dismissInstallStatusBanner(for: libraryGame.id)
                        }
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
        .modifier(SoftTopScrollEdgeEffect())
        .sheet(isPresented: $showingArtworkPicker) {
            ChangeArtworkSheet(appState: appState, libraryGame: libraryGame)
        }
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
        .confirmationDialog(
            "Release Save Lock?",
            isPresented: $confirmingReleaseLock,
            titleVisibility: .visible
        ) {
            Button("Confirm Steam Aborted — Release Lock", role: .destructive) {
                Task {
                    await appState.cancelLaunch(libraryGame.id, confirmAbort: true)
                    launchNote = nil
                }
            }
            Button("Keep Save Lock", role: .cancel) {}
        } message: {
            Text("Only confirm this if Steam cancelled or failed to start \(libraryGame.game.title). Releasing the lock while the game is still running could allow conflicting save restores.")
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
            coverImage = nil
            logoImage = nil
            let cacheRoot = appState.paths.artworkCacheDirectory
            if libraryGame.artwork[.hero] != nil {
                let loaded = await LocalImageCache.shared.loadArtworkThumbnail(
                    for: libraryGame.artwork[.hero],
                    cacheRoot: cacheRoot,
                    maxPixelSize: 1600,
                    versionToken: artworkTaskID
                )
                guard !Task.isCancelled else { return }
                heroImage = loaded
            }
            if libraryGame.artwork[.cover] != nil || libraryGame.artwork[.icon] != nil {
                let loaded = await LocalImageCache.shared.loadArtworkThumbnail(
                    for: libraryGame.artwork[.cover],
                    secondaryRecord: libraryGame.artwork[.icon],
                    cacheRoot: cacheRoot,
                    maxPixelSize: 720,
                    versionToken: artworkTaskID
                )
                guard !Task.isCancelled else { return }
                coverImage = loaded
            }
            if libraryGame.artwork[.logo] != nil {
                let loaded = await LocalImageCache.shared.loadArtworkThumbnail(
                    for: libraryGame.artwork[.logo],
                    cacheRoot: cacheRoot,
                    maxPixelSize: 640,
                    versionToken: artworkTaskID
                )
                guard !Task.isCancelled else { return }
                logoImage = loaded
            }
        }
    }

    private func triggerPrimaryAction() {
        guard !isPreparingLaunch, !isInstalling else { return }
        if let active = activeSession {
            if active.status == .launching {
                if active.uiDismissedLaunchBanner {
                    confirmingReleaseLock = true
                } else {
                    Task {
                        await appState.cancelLaunch(libraryGame.id, confirmAbort: false)
                    }
                }
            } else {
                Task {
                    await appState.stopGame(libraryGame.id)
                    launchNote = "Stopping \(libraryGame.game.title)…"
                }
            }
            return
        }
        Task {
            launchNote = await appState.launchGame(libraryGame)
        }
    }

    private var heroEyebrowText: String {
        let platform = libraryGame.game.platformSystem.displayName
        guard let primary = appState.preferredInstallation(for: libraryGame) else {
            return "\(platform) · Not Installed"
        }
        switch primary.buildVariant {
        case .macOS:
            return "\(platform) · Native (\(primary.installOwner.rawValue.capitalized))"
        case .windows:
            return "\(platform) · Windows Runtime (\(primary.installOwner.rawValue.capitalized))"
        case .rom:
            return "\(platform) · ROM"
        }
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
        return facts.joined(separator: "  ·  ")
    }

    private var sourceMetricValue: String {
        switch libraryGame.game.source {
        case .steam:
            if let appID = libraryGame.game.steamAppID {
                return "Steam · #\(appID)"
            }
            return "Steam Library"
        case .rom:
            return "Local ROM"
        case .standalone:
            return "macOS App"
        }
    }

    private var sourceMetricCaption: String {
        let count = libraryGame.installations.count
        if count == 0 { return "Not installed on this Mac" }
        return count == 1 ? "1 local installation" : "\(count) local installations"
    }

    // MARK: - Dark Mode Full-Bleed Cinematic Hero

    private var darkCinematicHeroHeader: some View {
        let heroHeight: CGFloat = 330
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
                        HStack {
                            Spacer()
                            PlatformGlyphView(
                                system: libraryGame.game.platformSystem,
                                size: 156,
                                color: .white.opacity(0.11),
                                allowCustomPack: false
                            )
                            .padding(.trailing, 54)
                            .padding(.bottom, 14)
                        }
                    }
                }
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.70), location: 0.0),
                        .init(color: .black.opacity(0.26), location: 0.48),
                        .init(color: .clear, location: 0.80),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.24), location: 0.0),
                        .init(color: .clear, location: 0.22),
                        .init(color: pageBackground.opacity(0.32), location: 0.55),
                        .init(color: pageBackground.opacity(0.78), location: 0.82),
                        .init(color: pageBackground, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 11) {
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
                            .frame(maxWidth: 360, maxHeight: 84, alignment: .leading)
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

                    heroActionRow(isOverDarkHero: true)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 24)
            }
            .clipped()
    }

    // MARK: - Light Mode Luminous Ambient Header (`LarWideHero` Craft)

    private var lightAmbientHeroHeader: some View {
        let pageBackground = Color(nsColor: .windowBackgroundColor)
        let cardHeight: CGFloat = 196
        let coverAspect: CGFloat = {
            if let img = coverImage, img.size.height > 0 {
                return CGFloat(min(max(Double(img.size.width / img.size.height), 0.62), 1.65))
            }
            return CGFloat(min(max(libraryGame.game.platformSystem.nativeBoxAspectRatio, 0.66), 1.45))
        }()
        let cardWidth = floor(cardHeight * coverAspect)

        return ZStack(alignment: .bottomLeading) {
            // Soft luminous ambient wash dissolving smoothly into the Light window surface — zero hard seam!
            ZStack {
                if let heroImage {
                    Image(nsImage: heroImage)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fill)
                        .scaleEffect(1.25)
                        .blur(radius: 36, opaque: true)
                        .opacity(0.18)
                } else {
                    LinearGradient(
                        colors: [palette.glow.opacity(0.14), palette.top.opacity(0.06), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }

                LinearGradient(
                    stops: [
                        .init(color: pageBackground.opacity(0.10), location: 0.0),
                        .init(color: pageBackground.opacity(0.60), location: 0.65),
                        .init(color: pageBackground, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()

            HStack(alignment: .bottom, spacing: 26) {
                GameCoverArtworkView(
                    libraryGame: libraryGame,
                    width: cardWidth,
                    height: cardHeight,
                    isSelected: false,
                    cacheRoot: appState.paths.artworkCacheDirectory
                )
                .shadow(color: palette.glow.opacity(0.22), radius: 14, y: 6)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        PlatformGlyphView(system: libraryGame.game.platformSystem, size: 13)
                            .foregroundStyle(.secondary)
                        Text(heroEyebrowText)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if libraryGame.hasUpdateAvailable {
                            Text("·")
                                .foregroundStyle(.tertiary)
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
                            .frame(maxWidth: 320, maxHeight: 68, alignment: .leading)
                            .shadow(color: .black.opacity(0.16), radius: 4, y: 1)
                    } else {
                        Text(libraryGame.game.title)
                            .font(.system(size: 34, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                    }

                    Text(heroFactsLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    heroActionRow(isOverDarkHero: false)
                        .padding(.top, 4)
                }
                .padding(.bottom, 4)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 32)
            .padding(.top, 72)
            .padding(.bottom, 22)
        }
        .overlay(alignment: .bottom) {
            Divider()
                .padding(.horizontal, 32)
        }
    }

    // MARK: - Action Row

    private func heroActionRow(isOverDarkHero: Bool) -> some View {
        let secondaryBg: Color = isOverDarkHero ? .white.opacity(0.14) : Color(nsColor: .controlBackgroundColor)
        let secondaryStroke: Color = isOverDarkHero ? .white.opacity(0.22) : Color.primary.opacity(0.12)
        let secondaryText: Color = isOverDarkHero ? .white : .primary

        let primaryButtonFill: Color = {
            if activeSession?.status == .running {
                return Color(red: 0.72, green: 0.14, blue: 0.16)
            }
            if isLaunchingDismissedPending {
                return Color.secondary.opacity(0.45)
            }
            return LarTheme.brandFill
        }()
        let primaryTitle: String = {
            if isPreparingLaunch {
                return "Starting…"
            }
            if let active = activeSession {
                if active.status == .launching {
                    return active.uiDismissedLaunchBanner ? "Save Lock Active" : "Launching…"
                }
                return "Stop"
            }
            if isInstalling {
                return "Installing…"
            }
            return libraryGame.isInstalled ? "Play" : "Install"
        }()
        let primaryIcon: String = {
            if isPreparingLaunch {
                return "hourglass"
            }
            if let active = activeSession {
                if active.status == .launching {
                    return active.uiDismissedLaunchBanner ? "lock.fill" : "hourglass"
                }
                return "stop.fill"
            }
            if isInstalling {
                return "arrow.down.circle"
            }
            return libraryGame.isInstalled ? "play.fill" : "arrow.down.circle"
        }()

        let playButton = Button(action: triggerPrimaryAction) {
            Label(primaryTitle, systemImage: primaryIcon)
                .font(.headline)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, 24)
                .frame(height: 36)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(primaryButtonFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                )
                .shadow(color: primaryButtonFill.opacity(isOverDarkHero ? 0.52 : 0.30), radius: 10, y: 3)
        }
        .buttonStyle(.plain)
        .disabled(isInstalling || isPreparingLaunch)

        let favoriteButton = Button {
            Task { await appState.toggleFavorite(gameID: libraryGame.id) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: libraryGame.game.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(libraryGame.game.isFavorite ? Color.yellow : secondaryText)
                Text(libraryGame.game.isFavorite ? "Favorited" : "Favorite")
                    .foregroundStyle(secondaryText)
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(secondaryBg))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(secondaryStroke, lineWidth: 0.75))
        }
        .buttonStyle(.plain)

        let artworkButton = Button {
            showingArtworkPicker = true
        } label: {
            Label("Change Artwork…", systemImage: "photo.on.rectangle.angled")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(secondaryText)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(secondaryBg))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(secondaryStroke, lineWidth: 0.75))
        }
        .buttonStyle(.plain)

        let optionsButton = Button {
            showingOverrides = true
        } label: {
            Label("Game Options…", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(secondaryText)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(secondaryBg))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(secondaryStroke, lineWidth: 0.75))
        }
        .buttonStyle(.plain)

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                playButton
                favoriteButton
                artworkButton
                optionsButton
                if !libraryGame.isInstalled {
                    removeActionButton(secondaryBg: secondaryBg, secondaryStroke: secondaryStroke, secondaryText: secondaryText)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    playButton
                    favoriteButton
                    if !libraryGame.isInstalled {
                        removeActionButton(secondaryBg: secondaryBg, secondaryStroke: secondaryStroke, secondaryText: secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    artworkButton
                    optionsButton
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func removeActionButton(secondaryBg: Color, secondaryStroke: Color, secondaryText: Color) -> some View {
        Button(role: .destructive) {
            Task {
                await appState.hideGame(gameID: libraryGame.id)
                onBack()
            }
        } label: {
            Image(systemName: "trash")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(secondaryText.opacity(0.9))
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(secondaryBg))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(secondaryStroke, lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .help("Remove from Library")
    }

    private func launchNoteBanner(_ note: String, onDismiss: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(accentColor)
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer()
            if let onDismiss {
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }

    private func activeSessionBanner(_ session: ActiveSessionState) -> some View {
        let isRunning = session.status == .running
        let isDismissedLaunch = session.status == .launching && session.uiDismissedLaunchBanner
        let tint: Color = isRunning
            ? (colorScheme == .dark ? Color(red: 0.42, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.44, blue: 0.18))
            : (colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0))

        return HStack(spacing: 10) {
            if isDismissedLaunch {
                Image(systemName: "lock.shield")
                    .foregroundStyle(tint)
                Text("Steam handoff pending · Save locks stay active until the game exits")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Button("Release Lock…") {
                    confirmingReleaseLock = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                Text(
                    isRunning
                        ? "Running via \(runnerDisplayName(session.runnerID)) · Save container protected"
                        : "Launching via \(runnerDisplayName(session.runnerID))…"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                Spacer()
                if session.status == .launching {
                    Button("Cancel Launch") {
                        Task { await appState.cancelLaunch(libraryGame.id, confirmAbort: false) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
    }

    private func runnerDisplayName(_ runnerID: RunnerID) -> String {
        switch runnerID {
        case .nativeMacOS: return "Native macOS"
        case .windowsProton: return "Windows ARM64 Proton/FEX"
        case .retroArch: return "RetroArch"
        case .ppsspp: return "PPSSPP"
        case .dolphin: return "Dolphin"
        case .switchMetal: return "Switch Emulator"
        }
    }

    /// Clean, non-redundant editorial metadata strip (playtime already shines in the hero!).
    private var overviewStrip: some View {
        let approxColor: Color = colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 38) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("DISPLAY MODE")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(effectiveDisplayPolicy.title)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                        if resolvedDisplay.support == .approximate {
                            Text("Approximate")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(approxColor)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(approxColor.opacity(colorScheme == .dark ? 0.18 : 0.12)))
                        }
                    }
                    Text(appState.displayPolicySourceCaption(for: libraryGame))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 16)

                let vaultSummary = appState.saveSnapshotCountsByGameID[libraryGame.id]
                let vaultValue: String = {
                    guard let s = vaultSummary, s.count > 0 else { return "Ready" }
                    return s.count == 1 ? "1 Snapshot" : "\(s.count) Snapshots"
                }()
                let vaultCaption: String = {
                    if let latest = vaultSummary?.latestAt {
                        return "Latest \(latest.formatted(date: .abbreviated, time: .shortened))"
                    }
                    return "Auto-snapshots on exit"
                }()
                detailMetric(
                    label: "SAVE VAULT",
                    value: vaultValue,
                    caption: vaultCaption
                )

                if let achSummary = appState.achievementSummariesByGameID[libraryGame.id], achSummary.totalCount > 0 {
                    detailMetric(
                        label: "ACHIEVEMENTS",
                        value: "\(achSummary.unlockedCount) / \(achSummary.totalCount)",
                        caption: achSummary.hardcoreCount > 0
                            ? "\(achSummary.hardcoreCount) Hardcore"
                            : "\(Int((achSummary.completionFraction * 100).rounded()))% complete"
                    )
                }

                detailMetric(
                    label: "SOURCE",
                    value: sourceMetricValue,
                    caption: sourceMetricCaption
                )
                Spacer(minLength: 0)
            }

            if let note = resolvedDisplay.note {
                HStack(spacing: 7) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(approxColor)
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 12)
            }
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
                                    Text(installationRowTitle(inst))
                                        .font(.subheadline.weight(.semibold))
                                    if inst.id == appState.preferredInstallation(for: libraryGame)?.id && libraryGame.installations.count > 1 {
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

    private func installationRowTitle(_ inst: GameInstallation) -> String {
        switch inst.buildVariant {
        case .macOS: return "macOS Native (\(inst.installOwner.rawValue.capitalized))"
        case .windows: return "Windows ARM64 Runtime (\(inst.installOwner.rawValue.capitalized))"
        case .rom: return "\(libraryGame.game.platformSystem.displayName) ROM"
        }
    }
}

private struct SoftTopScrollEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

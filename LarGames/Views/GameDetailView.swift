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
    @State private var showingRASignIn = false
    @State private var confirmingReleaseLock = false
    @State private var launchNote: String?
    @State private var achievementFilter: Int = 0 // 0 = All, 1 = Unlocked, 2 = Locked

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
            || appState.activeLaunchPreparation?.game.id == libraryGame.id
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
                    runtimeAndDisplaySection
                    achievementsDetailSection
                    playtimeHistorySection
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
        .task(id: libraryGame.id) {
            await appState.loadGameDetailsData(for: libraryGame)
        }
        .sheet(isPresented: $showingArtworkPicker) {
            ChangeArtworkSheet(appState: appState, libraryGame: libraryGame)
        }
        .sheet(isPresented: $showingRASignIn) {
            RetroAchievementsSignInSheet(appState: appState) {
                showingRASignIn = false
                Task { await appState.loadGameDetailsData(for: libraryGame, forceSyncAchievements: true) }
            }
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
            "Unlock Saves?",
            isPresented: $confirmingReleaseLock,
            titleVisibility: .visible
        ) {
            Button("Unlock Saves", role: .destructive) {
                Task {
                    await appState.cancelLaunch(libraryGame.id, confirmAbort: true)
                    launchNote = nil
                }
            }
            Button("Keep Locked", role: .cancel) {}
        } message: {
            Text("Only unlock saves if \(libraryGame.game.title) failed to start. Unlocking while the game is running could cause save conflicts.")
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
        guard let primary = appState.preferredInstallation(for: libraryGame) else {
            return "\(libraryGame.game.platformSystem.displayName) · Not Installed"
        }
        switch primary.buildVariant {
        case .macOS:
            switch primary.installOwner {
            case .steam: return "macOS · Steam"
            case .lar: return "macOS · Lar Games"
            case .user: return "macOS · Standalone"
            }
        case .windows:
            switch primary.installOwner {
            case .steam: return "Windows · Steam"
            case .lar: return "Windows · Lar Games"
            case .user: return "Windows · Local"
            }
        case .rom:
            return "\(libraryGame.game.platformSystem.displayName) · ROM"
        }
    }

    private var heroFactsLine: String {
        var facts: [String] = []
        if libraryGame.combinedPlaytimeSeconds > 0 {
            facts.append("\(AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds)) played")
        }
        if let lastPlayed = libraryGame.lastPlayedAt {
            facts.append("Last played \(lastPlayed.formatted(date: .abbreviated, time: .omitted))")
        }
        if facts.isEmpty {
            facts.append("Unplayed")
        }
        return facts.joined(separator: "  ·  ")
    }

    private var sourceMetricValue: String {
        switch libraryGame.game.source {
        case .steam:
            return "Steam"
        case .rom:
            return "ROM"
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
                        .init(color: .black.opacity(0.46), location: 0.0),
                        .init(color: .black.opacity(0.14), location: 0.22),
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
            if appState.activeLaunchPreparation?.game.id == libraryGame.id {
                return "Preparing…"
            }
            if isPreparingLaunch {
                return "Starting…"
            }
            if let active = activeSession {
                if active.status == .launching {
                    return active.uiDismissedLaunchBanner ? "Waiting for Steam" : "Launching…"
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
                Text("Waiting for Steam to start the game · Saves stay protected until it closes")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Button("Unlock Saves…") {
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
                        ? "Playing via \(runnerDisplayName(session.runnerID)) · Saves protected"
                        : "Launching via \(runnerDisplayName(session.runnerID))…"
                )
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                Spacer()
                if session.status == .launching {
                    Button("Hide") {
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
        runnerID.displayName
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
                            Text("May Vary")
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
                let hasSaveLocations = appState.hasSaveLocationsByGameID[libraryGame.id]
                let vaultValue: String = {
                    guard let s = vaultSummary, s.count > 0 else {
                        if !libraryGame.isInstalled { return "Not Installed" }
                        if hasSaveLocations == false { return "No Save Location" }
                        return "No Snapshots"
                    }
                    return s.count == 1 ? "1 Snapshot" : "\(s.count) Snapshots"
                }()
                let vaultCaption: String = {
                    if let latest = vaultSummary?.latestAt {
                        return "Latest \(latest.formatted(date: .abbreviated, time: .shortened))"
                    }
                    if !libraryGame.isInstalled { return "Install to track saves" }
                    if hasSaveLocations == false { return "Add a save location in Game Options" }
                    return "Automatic snapshots on exit"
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

    // MARK: - Runtime & Display Section (Exact Runtime Transparency)

    private var runtimeAndDisplaySection: some View {
        let rt = appState.runtimeDetails(for: libraryGame)
        let activeDisplay = appState.effectiveDisplayPolicy(for: libraryGame)
        let hasPerGameDisplayOverride = libraryGame.override?.displayPolicy != nil
        let activeRuntimeProgress = rt.autoInstallRuntimeID.flatMap { appState.activeRuntimeInstalls[$0] }
        let activeCoreKey = rt.coreFilename.map { "retroarch-core:\($0)" }
        let activeCoreProgress = activeCoreKey.flatMap { appState.activeRuntimeInstalls[$0] }
        let isInstallingRT = activeRuntimeProgress != nil
        let isInstallingCore = activeCoreProgress != nil
        let updateInfo = rt.autoInstallRuntimeID.flatMap { appState.runtimeUpdatesByID[$0] }
        let availableUpdateVersion: String? = {
            guard let info = updateInfo,
                  case let .updateAvailable(ver, .some, _, _) = info.state
            else { return nil }
            return ver
        }()
        let successTint: Color = colorScheme == .dark
            ? Color(red: 0.42, green: 0.88, blue: 0.56)
            : Color(red: 0.06, green: 0.44, blue: 0.18)
        let warnTint: Color = colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0)

        return VStack(alignment: .leading, spacing: 12) {
            Text("Runtime & Display")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12))
                            .frame(width: 42, height: 42)
                        Image(systemName: rt.runnerID == .nativeMacOS ? "desktopcomputer" : (rt.runnerID == .windowsProton ? "bolt.shield.fill" : "cpu"))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            let runtimeHeading: String = {
                                guard let ver = rt.version, !ver.isEmpty else { return rt.runtimeName }
                                if rt.runnerID == .nativeMacOS && ver.hasPrefix("macOS") {
                                    return "Native \(ver)"
                                }
                                return "\(rt.runtimeName) \(ver)"
                            }()
                            Text(runtimeHeading)
                                .font(.subheadline.weight(.semibold))

                            if rt.status.isReady && rt.isCoreInstalled {
                                Text("Ready")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(successTint)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.green.opacity(colorScheme == .dark ? 0.18 : 0.11)))
                            } else if rt.status.isReady && !rt.isCoreInstalled {
                                Text("Core Missing")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(warnTint)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.11)))
                            } else {
                                let badgeLabel: String = {
                                    switch rt.status {
                                    case .invalidSignature: return "Verification Failed"
                                    case .unsupportedHost: return "Unsupported on This Mac"
                                    default: return "Not Installed"
                                    }
                                }()
                                Text(badgeLabel)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(warnTint)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.11)))
                            }

                            if rt.status.isReady {
                                Text(rt.locationLabel)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                            }
                        }

                        if let coreName = rt.coreDisplayName {
                            Text("Core: \(coreName)\(rt.isCoreInstalled ? "" : " · Not Installed")")
                                .font(.caption)
                                .foregroundStyle(rt.isCoreInstalled ? .secondary : warnTint)
                        }

                        if let path = rt.locationPath {
                            Text(path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 8) {
                        if !rt.status.isReady, let installID = rt.autoInstallRuntimeID, !isInstallingRT {
                            Button {
                                Task {
                                    launchNote = await appState.installOrUpdateRuntime(id: installID)
                                }
                            } label: {
                                Label("Install Runtime", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LarTheme.brandFill)
                            .controlSize(.small)
                        } else if rt.status.isReady && !rt.isCoreInstalled && !isInstallingCore {
                            Button {
                                Task {
                                    launchNote = await appState.ensureRetroArchCoreInstalled(for: libraryGame.game.platformSystem)
                                }
                            } label: {
                                Label("Install Core", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(LarTheme.brandFill)
                            .controlSize(.small)
                        } else if let ver = availableUpdateVersion, let installID = rt.autoInstallRuntimeID, !isInstallingRT {
                            Button("Update to \(ver)") {
                                Task {
                                    launchNote = await appState.installOrUpdateRuntime(id: installID)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Menu {
                            Button {
                                let updated = GameOverride(
                                    id: libraryGame.override?.id ?? UUID().uuidString.lowercased(),
                                    gameID: libraryGame.id,
                                    preferredBuild: libraryGame.override?.preferredBuild,
                                    runnerID: libraryGame.override?.runnerID,
                                    displayPolicy: nil,
                                    launchArgs: libraryGame.override?.launchArgs ?? [],
                                    envVars: libraryGame.override?.envVars ?? [:],
                                    customSavePaths: libraryGame.override?.customSavePaths ?? []
                                )
                                Task { await appState.saveOverride(updated, installationID: nil, customExecutablePath: nil, winePrefixPath: nil) }
                            } label: {
                                if !hasPerGameDisplayOverride {
                                    Label("Use Default (\(appState.globalDisplayPolicy.title))", systemImage: "checkmark")
                                } else {
                                    Text("Use Default (\(appState.globalDisplayPolicy.title))")
                                }
                            }
                            Divider()
                            ForEach(DisplayPolicy.allCases) { policy in
                                Button {
                                    let updated = GameOverride(
                                        id: libraryGame.override?.id ?? UUID().uuidString.lowercased(),
                                        gameID: libraryGame.id,
                                        preferredBuild: libraryGame.override?.preferredBuild,
                                        runnerID: libraryGame.override?.runnerID,
                                        displayPolicy: policy,
                                        launchArgs: libraryGame.override?.launchArgs ?? [],
                                        envVars: libraryGame.override?.envVars ?? [:],
                                        customSavePaths: libraryGame.override?.customSavePaths ?? []
                                    )
                                    Task { await appState.saveOverride(updated, installationID: nil, customExecutablePath: nil, winePrefixPath: nil) }
                                } label: {
                                    if hasPerGameDisplayOverride && activeDisplay == policy {
                                        Label(policy.title, systemImage: "checkmark")
                                    } else {
                                        Text(policy.title)
                                    }
                                }
                            }
                        } label: {
                            Label(activeDisplay.title, systemImage: "macwindow")
                        }
                        .controlSize(.small)
                    }
                }

                let isShowingLaunchSheetForThisGame = appState.activeLaunchPreparation?.game.id == libraryGame.id
                if !isShowingLaunchSheetForThisGame {
                    if let activeRuntimeProgress, let rtID = rt.autoInstallRuntimeID {
                        RuntimeProgressInlineView(
                            progress: activeRuntimeProgress,
                            compact: true,
                            onCancel: {
                                appState.cancelRuntimeInstall(id: rtID)
                            }
                        )
                    } else if let activeCoreProgress, let key = activeCoreKey {
                        RuntimeProgressInlineView(
                            progress: activeCoreProgress,
                            compact: true,
                            onCancel: {
                                appState.cancelRuntimeInstall(id: key)
                            }
                        )
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    // MARK: - Achievements Section (In Game Details)

    private var achievementsDetailSection: some View {
        let records = appState.gameAchievementsByGameID[libraryGame.id] ?? []
        let summary = appState.achievementSummariesByGameID[libraryGame.id]
        let isSyncing = appState.syncingSingleGameIDs.contains(libraryGame.id)
        let supportsAchievements = (libraryGame.game.source == .steam && libraryGame.game.steamAppID != nil)
            || (libraryGame.game.source == .rom && RetroAchievementsHasher.supports(system: libraryGame.game.platformSystem))

        return Group {
            if supportsAchievements || !records.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 10) {
                        Text("Achievements")
                            .font(.title3.weight(.semibold))

                        if let summary, summary.totalCount > 0 {
                            let pct = Int((summary.completionFraction * 100).rounded())
                            Text("\(summary.unlockedCount) / \(summary.totalCount) · \(pct)%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(accentColor.opacity(colorScheme == .dark ? 0.20 : 0.11)))
                        }

                        Spacer()

                        if !records.isEmpty {
                            Picker("Filter", selection: $achievementFilter) {
                                Text("All").tag(0)
                                Text("Unlocked").tag(1)
                                Text("Locked").tag(2)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 210)
                        }

                        let providerConnected: Bool = {
                            if libraryGame.game.source == .steam { return appState.isSteamConnected }
                            return appState.raSession != nil
                        }()

                        if providerConnected {
                            Button {
                                Task { await appState.loadGameDetailsData(for: libraryGame, forceSyncAchievements: true) }
                            } label: {
                                Label(isSyncing ? "Syncing…" : "Sync", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isSyncing)
                        }
                    }

                    if let syncError = appState.gameAchievementErrorByGameID[libraryGame.id] {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(syncError)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry") {
                                Task { await appState.loadGameDetailsData(for: libraryGame, forceSyncAchievements: true) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.08))
                        )
                    }

                    if let summary, summary.totalCount > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.08))
                                Capsule()
                                    .fill(accentColor)
                                    .frame(width: max(6, geo.size.width * CGFloat(summary.completionFraction)))
                            }
                        }
                        .frame(height: 6)
                    }

                    let filteredRecords: [AchievementRecord] = {
                        switch achievementFilter {
                        case 1: return records.filter(\.isUnlocked)
                        case 2: return records.filter { !$0.isUnlocked }
                        default: return records
                        }
                    }()

                    if records.isEmpty {
                        let needsSignIn: Bool = {
                            if libraryGame.game.source == .steam { return !appState.isSteamConnected }
                            return appState.raSession == nil
                        }()
                        HStack(spacing: 12) {
                            Image(systemName: "trophy")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(needsSignIn ? "Connect an account to track achievements" : (isSyncing ? "Checking achievements…" : "No achievements found for this game"))
                                    .font(.subheadline.weight(.medium))
                                Text(needsSignIn
                                     ? (libraryGame.game.source == .steam
                                        ? "Sign in with a Steam QR code to sync your achievements."
                                        : "Sign in to RetroAchievements to unlock and track achievements.")
                                     : "Click Sync to refresh achievements after playing.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if needsSignIn && libraryGame.game.source == .steam {
                                Button("Sign In with Steam QR…") {
                                    appState.showingSteamSignInSheet = true
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(LarTheme.brandFill)
                                .controlSize(.small)
                            } else if needsSignIn && libraryGame.game.source == .rom {
                                Button("Sign In to RetroAchievements…") {
                                    showingRASignIn = true
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(LarTheme.brandFill)
                                .controlSize(.small)
                            }
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.50 : 0.80))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    } else if filteredRecords.isEmpty {
                        Text("No achievements match the selected filter.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredRecords.prefix(24).enumerated()), id: \.element.id) { idx, ach in
                                gameAchievementRow(ach)
                                if idx < min(filteredRecords.count, 24) - 1 {
                                    Divider().padding(.leading, 52)
                                }
                            }
                            if filteredRecords.count > 24 {
                                Divider()
                                HStack {
                                    Text("Showing 24 of \(filteredRecords.count) achievements.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    private func gameAchievementRow(_ ach: AchievementRecord) -> some View {
        let goldTint: Color = colorScheme == .dark
            ? Color(red: 0.98, green: 0.78, blue: 0.28)
            : Color(red: 0.60, green: 0.37, blue: 0.0)
        let badgeTint: Color = ach.isHardcoreUnlocked ? goldTint : (ach.isUnlocked ? accentColor : .secondary.opacity(0.45))

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(badgeTint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                    .frame(width: 32, height: 32)
                Image(systemName: ach.isHardcoreUnlocked ? "flame.fill" : (ach.isUnlocked ? "trophy.fill" : "lock.fill"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(badgeTint)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ach.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ach.isUnlocked ? .primary : .secondary)
                    if ach.isHardcoreUnlocked {
                        Text("Hardcore")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(goldTint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(goldTint.opacity(colorScheme == .dark ? 0.20 : 0.12)))
                    }
                    if ach.points > 0 {
                        Text("\(ach.points) pts")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if let desc = ach.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            if let date = ach.hardcoreUnlockedAt ?? ach.unlockedAt, date.timeIntervalSince1970 > 1000 {
                Text(date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if ach.isUnlocked {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(badgeTint)
            } else {
                Text("Locked")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Playtime & Session History Section (In Game Details)

    private var playtimeHistorySection: some View {
        let sessions = (appState.gameSessionsByGameID[libraryGame.id] ?? []).filter {
            $0.status == .running || $0.status == .completed || $0.durationSeconds > 0
        }
        let steamSeconds = libraryGame.game.steamPlaytimeSeconds ?? 0
        let larSeconds = libraryGame.totalPlaytimeSeconds

        return VStack(alignment: .leading, spacing: 12) {
            Text("Playtime & Activity")
                .font(.title3.weight(.semibold))

            HStack(spacing: 14) {
                playtimeStatBox(
                    title: "TOTAL PLAYTIME",
                    value: AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds),
                    caption: steamSeconds > 0 && larSeconds > 0
                        ? "\(AppState.formatPlaytime(seconds: larSeconds)) in Lar Games · \(AppState.formatPlaytime(seconds: steamSeconds)) on Steam"
                        : (steamSeconds > 0 ? "Synced from Steam" : (larSeconds > 0 ? "Tracked by Lar Games" : "Launch to start tracking"))
                )
                playtimeStatBox(
                    title: "SESSIONS",
                    value: "\(sessions.count)",
                    caption: sessions.first.map { "Latest \($0.startedAt.formatted(date: .abbreviated, time: .shortened))" } ?? "No recorded sessions yet"
                )
                playtimeStatBox(
                    title: "LAST PLAYED",
                    value: libraryGame.lastPlayedAt?.formatted(date: .abbreviated, time: .omitted) ?? "Never",
                    caption: libraryGame.lastPlayedAt.map { $0.formatted(date: .omitted, time: .shortened) } ?? "No play history yet"
                )
            }

            if !sessions.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(sessions.prefix(6).enumerated()), id: \.element.id) { idx, session in
                        HStack(spacing: 12) {
                            Image(systemName: session.status == .running ? "play.circle.fill" : "clock")
                                .foregroundStyle(session.status == .running ? accentColor : .secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(session.startedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline.weight(.medium))
                                Text(runnerDisplayName(session.runnerID))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(session.status == .running ? "Playing now" : AppState.formatSessionDuration(seconds: session.durationSeconds))
                                .font(.callout.weight(.semibold).monospacedDigit())
                                .foregroundStyle(session.status == .running ? accentColor : .primary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        if idx < min(sessions.count, 6) - 1 {
                            Divider().padding(.leading, 48)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
            }
        }
    }

    private func playtimeStatBox(title: String, value: String, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.50 : 0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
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
        case .macOS:
            switch inst.installOwner {
            case .steam: return "macOS (Steam)"
            case .lar: return "macOS (Lar Games)"
            case .user: return "macOS App"
            }
        case .windows:
            switch inst.installOwner {
            case .steam: return "Windows (Steam)"
            case .lar: return "Windows (Lar Games)"
            case .user: return "Windows (Local)"
            }
        case .rom:
            return "\(libraryGame.game.platformSystem.displayName) ROM"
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

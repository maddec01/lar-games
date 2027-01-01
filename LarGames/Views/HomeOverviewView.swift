import AppKit
import LarGamesCore
import SwiftUI

/// Lar Video / Lar Music–inspired Home view presenting horizontal shelves for Continue Playing,
/// Your Systems, Favorites, and Recently Added / Ready to Play — with Lar Video's punched-slot
/// achievement progress bars right on game covers.
struct HomeOverviewView: View {
    @Bindable var appState: AppState
    let onOpenDetail: (LibraryGame) -> Void
    let onOpenSystem: (PlatformSystem) -> Void
    let onOpenAllSystems: () -> Void
    let onOpenSteamLibrary: () -> Void
    var onChangeArtwork: ((LibraryGame) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var continuePlayingGames: [LibraryGame] {
        appState.visibleLibraryGames
            .filter { $0.combinedPlaytimeSeconds > 0 }
            .sorted { lhs, rhs in
                let lDate = lhs.lastPlayedAt ?? .distantPast
                let rDate = rhs.lastPlayedAt ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                return lhs.combinedPlaytimeSeconds > rhs.combinedPlaytimeSeconds
            }
            .prefix(12)
            .map { $0 }
    }

    private var favoriteGames: [LibraryGame] {
        appState.visibleLibraryGames
            .filter { $0.game.isFavorite }
            .sorted { $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending }
            .prefix(12)
            .map { $0 }
    }

    private var installedHighlightGames: [LibraryGame] {
        appState.visibleLibraryGames
            .filter(\.isInstalled)
            .sorted { lhs, rhs in
                if lhs.game.updatedAt != rhs.game.updatedAt {
                    return lhs.game.updatedAt > rhs.game.updatedAt
                }
                return lhs.game.title.localizedCaseInsensitiveCompare(rhs.game.title) == .orderedAscending
            }
            .prefix(14)
            .map { $0 }
    }

    private var searchQuery: String {
        appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchResults: [LibraryGame] {
        guard !searchQuery.isEmpty else { return [] }
        return appState.visibleLibraryGames
            .filter {
                $0.game.title.localizedCaseInsensitiveContains(searchQuery)
                    || $0.game.platformSystem.displayName.localizedCaseInsensitiveContains(searchQuery)
            }
            .sorted { lhs, rhs in
                if lhs.isInstalled != rhs.isInstalled { return lhs.isInstalled }
                return lhs.game.title.localizedCaseInsensitiveCompare(rhs.game.title) == .orderedAscending
            }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !appState.activeRuntimeInstalls.isEmpty {
                    backgroundInstallsStrip
                } else if let artworkMsg = appState.backgroundArtworkProgressText {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(artworkMsg)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .padding(.horizontal, 28)
                }

                if !searchQuery.isEmpty {
                    if searchResults.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 32))
                                .foregroundStyle(.secondary.opacity(0.6))
                            Text("No games matching “\(searchQuery)”")
                                .font(.headline)
                            Button("Clear Search") {
                                appState.searchText = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        carouselSection(
                            title: "Search Results (\(searchResults.count))",
                            actionTitle: "View in All Games",
                            action: { appState.selectedSection = .allGames },
                            games: Array(searchResults.prefix(24))
                        )
                    }
                } else if appState.visibleLibraryGames.isEmpty {
                    welcomeEmptyHero
                } else {
                    if !appState.isSteamConnected {
                        quickConnectStrip
                    }

                    if !continuePlayingGames.isEmpty {
                        carouselSection(
                            title: "Continue Playing",
                            actionTitle: "See All",
                            action: { appState.selectedSection = .recentlyPlayed },
                            games: continuePlayingGames
                        )
                    }

                    if !appState.discoveredPlatforms.isEmpty {
                        systemsStripSection
                    }

                    if !favoriteGames.isEmpty {
                        carouselSection(
                            title: "Favorites",
                            actionTitle: "See All",
                            action: { appState.selectedSection = .favorites },
                            games: favoriteGames
                        )
                    }

                    if !installedHighlightGames.isEmpty {
                        carouselSection(
                            title: "Ready to Play",
                            actionTitle: "See All",
                            action: { appState.selectedSection = .allGames },
                            games: installedHighlightGames
                        )
                    }
                }
            }
            .padding(.top, 18)
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var backgroundInstallsStrip: some View {
        let sorted = appState.activeRuntimeInstalls
            .map { (key: $0.key, progress: $0.value) }
            .sorted { $0.key < $1.key }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(sorted.count == 1 ? "Setting Up Runtime" : "Setting Up Runtimes (\(sorted.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("View Runtimes") {
                    appState.selectedSection = .runtimes
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            ForEach(sorted, id: \.key) { item in
                RuntimeProgressInlineView(
                    progress: item.progress,
                    compact: true,
                    onCancel: {
                        appState.cancelRuntimeInstall(id: item.key)
                    }
                )
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(accent.opacity(0.28), lineWidth: 1)
        )
        .padding(.horizontal, 28)
    }

    private var quickConnectStrip: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.24 : 0.13))
                    .frame(width: 44, height: 44)
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Connect Your Steam Library")
                    .font(.headline)
                Text("Sign in with a Steam QR code to browse and install your games, track playtime, and sync achievements.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            Button("Sign In with Steam QR…") {
                appState.showingSteamSignInSheet = true
            }
            .buttonStyle(.borderedProminent)
            .tint(LarTheme.brandFill)

            Button("Setup Assistant…") {
                appState.showingSetupAssistant = true
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .padding(.horizontal, 28)
    }

    private var welcomeEmptyHero: some View {
        VStack(spacing: 18) {
            LarMarkView(size: 54)
            VStack(spacing: 6) {
                Text("Welcome to Lar Games")
                    .font(.largeTitle.weight(.bold))
                Text("All your Mac, Windows, and console games in one native launcher.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 500)
            }
            HStack(spacing: 12) {
                Button {
                    appState.showingSetupAssistant = true
                } label: {
                    Label("Start Setup", systemImage: "wand.and.stars")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .controlSize(.large)

                Button {
                    appState.showingSteamSignInSheet = true
                } label: {
                    Label("Sign In with Steam QR…", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
        .padding(.horizontal, 28)
    }

    private func carouselSection(
        title: String,
        actionTitle: String,
        action: @escaping () -> Void,
        games: [LibraryGame]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(accent)
            }
            .padding(.horizontal, 28)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(games) { item in
                        carouselCard(for: item)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 4)
            }
        }
    }

    private func carouselCard(for item: LibraryGame) -> some View {
        let cardHeight: CGFloat = 216
        let aspect: CGFloat = {
            if appState.gridAspectMode == .uniformPoster {
                return 2.0 / 3.0
            }
            if let cover = item.artwork[.cover], let w = cover.width, let h = cover.height, w > 0, h > 0 {
                return CGFloat(min(max(Double(w) / Double(h), 0.58), 1.48))
            }
            return CGFloat(min(max(item.game.platformSystem.nativeBoxAspectRatio, 0.58), 1.45))
        }()
        let cardWidth = floor(cardHeight * aspect)
        let achSummary = appState.achievementSummariesByGameID[item.id]
        let achProgress: Double? = {
            guard let achSummary, achSummary.totalCount > 0, achSummary.unlockedCount > 0 else { return nil }
            return achSummary.completionFraction
        }()

        return VStack(alignment: .leading, spacing: 7) {
            GameCoverArtworkView(
                libraryGame: item,
                width: cardWidth,
                height: cardHeight,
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
                onChangeArtwork: onChangeArtwork.map { handler in { handler(item) } },
                onRescrapeArtwork: {
                    Task { _ = await appState.scrapeArtwork(for: item) }
                }
            )

            VStack(alignment: .leading, spacing: 2.5) {
                Text(verbatim: item.game.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .larSingleLine()

                HStack(spacing: 4) {
                    PlatformGlyphView(system: item.game.platformSystem, size: 11)
                        .foregroundStyle(.secondary)
                    Text(verbatim: item.game.platformSystem.displayName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .larSingleLine()
                    if item.combinedPlaytimeSeconds > 0 {
                        Text(verbatim: "· \(AppState.formatPlaytime(seconds: item.combinedPlaytimeSeconds))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .frame(width: cardWidth, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            appState.selectedGameID = item.id
            onOpenDetail(item)
        }
    }

    private var systemsStripSection: some View {
        let platforms = appState.discoveredPlatforms.sorted { lhs, rhs in
            let lIsPC = (lhs.system == .macOS || lhs.system == .windows)
            let rIsPC = (rhs.system == .macOS || rhs.system == .windows)
            if lIsPC != rIsPC { return lIsPC }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.system.displayName < rhs.system.displayName
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Button(action: onOpenAllSystems) {
                    HStack(spacing: 4) {
                        Text("Your Systems")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(.primary)
                        Image(systemName: "chevron.right")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button("See All", action: onOpenAllSystems)
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(accent)
            }
            .padding(.horizontal, 28)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(platforms, id: \.system) { entry in
                        let palette = CollectorPalette.swatch(for: entry.system.rawValue)
                        Button {
                            onOpenSystem(entry.system)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [palette.top, palette.bottom],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 40, height: 40)
                                    PlatformGlyphView(system: entry.system, size: 22, color: .white.opacity(0.92))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.system.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(entry.count) game\(entry.count == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .frame(width: 210, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 2)
            }
        }
    }
}

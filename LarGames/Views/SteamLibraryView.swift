import AppKit
import LarGamesCore
import SwiftUI

enum SteamLibraryFilter: String, CaseIterable, Identifiable {
    case all = "All Owned"
    case installed = "Installed"
    case notInstalled = "Not Installed"
    case macOS = "macOS"
    case windows = "Windows"

    var id: String { rawValue }
}

/// Dedicated Steam Library browser allowing the user to sign in effortlessly via QR code,
/// browse their entire owned Steam catalog (installed & uninstalled), see playtimes & achievement progress,
/// and install macOS or Windows builds directly.
struct SteamLibraryView: View {
    @Bindable var appState: AppState
    let onOpenDetail: (LibraryGame) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var filter: SteamLibraryFilter = .all
    @State private var sortMode: LibrarySortMode = .playtime
    @State private var syncFeedback: String?

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var steamGames: [LibraryGame] {
        var list = appState.visibleSteamLibraryGames
        switch filter {
        case .all:
            break
        case .installed:
            list = list.filter(\.isInstalled)
        case .notInstalled:
            list = list.filter { !$0.isInstalled }
        case .macOS:
            list = list.filter {
                $0.game.supportedBuilds.contains(.macOS)
                    || $0.installations.contains { $0.buildVariant == .macOS }
                    || $0.game.platformSystem == .macOS
            }
        case .windows:
            list = list.filter {
                $0.game.supportedBuilds.contains(.windows)
                    || $0.installations.contains { $0.buildVariant == .windows }
                    || ($0.isInstalled && $0.game.platformSystem == .windows)
            }
        }

        let q = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter { $0.game.title.localizedCaseInsensitiveContains(q) }
        }

        switch sortMode {
        case .title:
            list.sort { $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending }
        case .playtime:
            list.sort {
                if $0.combinedPlaytimeSeconds != $1.combinedPlaytimeSeconds {
                    return $0.combinedPlaytimeSeconds > $1.combinedPlaytimeSeconds
                }
                return $0.game.title.localizedCaseInsensitiveCompare($1.game.title) == .orderedAscending
            }
        case .recentlyPlayed:
            list.sort { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
        }
        return list
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerCard

                if appState.steamSessionExpired {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Steam QR session expired")
                                .font(.subheadline.weight(.semibold))
                            Text("Sign in again with the Steam Mobile App to refresh your owned library and achievements.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Sign In with Steam QR…") {
                            appState.showingSteamSignInSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.orange.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    )
                }

                if let syncFeedback {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(accent)
                        Text(syncFeedback)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Dismiss") { self.syncFeedback = nil }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }

                filterBar

                let unknownPlatformTitles = appState.visibleSteamLibraryGames.filter {
                    !$0.isInstalled && $0.game.supportedBuilds.isEmpty
                }
                let unavailableCount = unknownPlatformTitles.filter { item in
                    item.game.steamAppID.map { appState.steamPlatformUnavailableAppIDs.contains($0) } ?? false
                }.count
                let unprobedCount = unknownPlatformTitles.count - unavailableCount
                if (filter == .macOS || filter == .windows) && (unprobedCount > 0 || unavailableCount > 0) {
                    HStack(spacing: 8) {
                        if appState.isProbingSteamPlatforms {
                            ProgressView().controlSize(.mini)
                            Text("Checking platform compatibility for uninstalled Steam titles (\(unprobedCount) remaining)…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if unprobedCount > 0 {
                            Image(systemName: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Platform compatibility hasn't been checked yet for \(unprobedCount) uninstalled \(unprobedCount == 1 ? "title" : "titles").")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Check More") {
                                appState.probeSteamPlatformSupportIfNeeded(maxCount: 40)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        } else if unavailableCount > 0 {
                            Image(systemName: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("Platform compatibility info is unavailable from Steam for \(unavailableCount) uninstalled \(unavailableCount == 1 ? "title" : "titles").")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                let displayed = steamGames
                if displayed.isEmpty {
                    emptyState
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 152, maximum: 184), spacing: 18, alignment: .top)],
                        spacing: 22
                    ) {
                        ForEach(displayed) { game in
                            steamGameCard(game)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            appState.probeSteamPlatformSupportIfNeeded(maxCount: 25)
        }
        .onChange(of: filter) { _, newFilter in
            if newFilter == .macOS || newFilter == .windows {
                appState.probeSteamPlatformSupportIfNeeded(maxCount: 40)
            }
        }
    }

    private var headerCard: some View {
        let allVisibleSteam = appState.visibleSteamLibraryGames
        let totalOwned = allVisibleSteam.count
        let installedCount = allVisibleSteam.filter(\.isInstalled).count

        return HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.24 : 0.14))
                    .frame(width: 54, height: 54)
                Image(systemName: "cloud.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(appState.isSteamConnected
                         ? (appState.steamAccountName ?? "Steam Account")
                         : "Browse & Install Your Steam Library")
                        .font(.title3.weight(.bold))

                    if appState.isSteamConnected {
                        Text("Connected")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(colorScheme == .dark ? Color(red: 0.42, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.44, blue: 0.18))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(Color.green.opacity(colorScheme == .dark ? 0.18 : 0.11)))
                    }
                }

                Text(appState.isSteamConnected
                     ? "\(installedCount) installed · \(totalOwned) owned titles synced"
                     : "Scan a QR code in the Steam Mobile App to browse all your owned macOS and Windows games and install them directly.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            if appState.isSteamConnected {
                Button {
                    Task {
                        syncFeedback = await appState.syncOwnedSteamGames()
                    }
                } label: {
                    Label(appState.isSyncingSteamOwned ? "Syncing…" : "Sync Library", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .disabled(appState.isSyncingSteamOwned)
            } else {
                Button {
                    appState.showingSteamSignInSheet = true
                } label: {
                    Label("Sign In with Steam QR…", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var filterBar: some View {
        HStack(spacing: 12) {
            Picker("Filter", selection: $filter) {
                ForEach(SteamLibraryFilter.allCases) { mode in
                    let label = (mode == .all && !appState.isSteamConnected) ? "All Steam" : mode.rawValue
                    Text(label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)

            Spacer()

            Picker("Sort", selection: $sortMode) {
                ForEach(LibrarySortMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .frame(width: 170)
        }
    }

    private func steamGameCard(_ game: LibraryGame) -> some View {
        let achSummary = appState.achievementSummariesByGameID[game.id]
        let achProgress: Double? = {
            guard let achSummary, achSummary.totalCount > 0, achSummary.unlockedCount > 0 else { return nil }
            return achSummary.completionFraction
        }()

        return VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                SteamRemoteCoverView(
                    libraryGame: game,
                    achievementProgress: achProgress,
                    cacheRoot: appState.paths.artworkCacheDirectory,
                    onOpenDetail: { onOpenDetail(game) }
                )

                if !game.isInstalled {
                    Button {
                        Task { _ = await appState.presentInstallSheet(for: game) }
                    } label: {
                        Label("Install", systemImage: "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(LarTheme.brandFill))
                            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .padding(.bottom, achProgress != nil ? 12 : 0)
                }
            }

            VStack(alignment: .leading, spacing: 2.5) {
                Text(verbatim: game.game.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .larSingleLine()

                HStack(spacing: 5) {
                    Text(game.isInstalled ? "Installed" : "In Library")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(game.isInstalled ? accent : .secondary)

                    if game.combinedPlaytimeSeconds > 0 {
                        Text("· \(AppState.formatPlaytime(seconds: game.combinedPlaytimeSeconds))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onOpenDetail(game) }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "cloud")
                .font(.system(size: 36))
                .foregroundStyle(.secondary.opacity(0.6))
            Text(appState.isSteamConnected ? "No Matching Steam Titles" : "No Steam Games Found Yet")
                .font(.headline)
            Text(appState.isSteamConnected
                 ? "Try switching the filter or click Sync Library to refresh your owned Steam catalog."
                 : "Sign in with the Steam Mobile App QR code above to browse and install games from your Steam library.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }
}

/// Loads local cover art or lazily previews Steam's official CDN 600×900 poster for owned uninstalled titles.
private struct SteamRemoteCoverView: View {
    let libraryGame: LibraryGame
    let achievementProgress: Double?
    let cacheRoot: URL
    let onOpenDetail: () -> Void

    @State private var remoteImage: NSImage?
    @State private var isHovered = false

    private var hasLocalArt: Bool {
        LocalImageCache.resolveLocalPath(for: libraryGame.artwork[.cover], cacheRoot: cacheRoot) != nil
    }

    var body: some View {
        Group {
            if hasLocalArt || remoteImage == nil {
                GameCoverArtworkView(
                    libraryGame: libraryGame,
                    width: 158,
                    height: 237,
                    isSelected: false,
                    achievementProgress: achievementProgress,
                    cacheRoot: cacheRoot,
                    onOpenDetail: onOpenDetail
                )
            } else if let remoteImage {
                Color.clear
                    .frame(width: 158, height: 237)
                    .overlay {
                        Image(nsImage: remoteImage)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    }
                    .larArtworkProgress(achievementProgress, isHovered: isHovered)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.85)
                    )
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 2.5)
                    .scaleEffect(isHovered ? 1.018 : 1.0)
                    .animation(.easeOut(duration: 0.15), value: isHovered)
                    .onHover { isHovered = $0 }
            }
        }
        .task(id: libraryGame.game.steamAppID) {
            guard !hasLocalArt, let appID = libraryGame.game.steamAppID else { return }
            let cacheKey = "steam-cdn-cover|\(appID)"
            if let cached = LocalImageCache.shared.cachedImage(forKey: cacheKey) {
                remoteImage = cached
                return
            }
            let client = SteamRemoteCoverClient.shared
            for suffix in ["library_600x900_2x.jpg", "library_capsule.jpg", "header.jpg"] {
                guard let url = URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)/\(suffix)") else {
                    continue
                }
                if let resp = try? await client.send(URLRequest(url: url), maxBytes: 4 * 1024 * 1024),
                   (200..<300).contains(resp.statusCode),
                   let ct = resp.headers.first(where: { $0.key.lowercased() == "content-type" })?.value.lowercased(),
                   ct.hasPrefix("image/"),
                   let img = await LocalImageCache.shared.decodeDownsampledThumbnail(from: resp.data, cacheKey: cacheKey, maxPixelSize: 480) {
                    guard !Task.isCancelled else { return }
                    remoteImage = img
                    return
                }
            }
        }
    }
}

private enum SteamRemoteCoverClient {
    static let shared = URLSessionArtworkHTTPClient()
}

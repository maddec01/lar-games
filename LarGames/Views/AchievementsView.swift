import LarGamesCore
import SwiftUI

enum AchievementFeedFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unlocked = "Unlocked"
    case hardcore = "Hardcore"
    case steam = "Steam"
    case retroAchievements = "RetroAchievements"

    var id: String { rawValue }
}

enum AchievementOverviewTab: String, CaseIterable, Identifiable {
    case byGame = "By Game"
    case recentUnlocks = "Achievement Feed"

    var id: String { rawValue }
}

enum AchievementGameFilter: String, CaseIterable, Identifiable {
    case all = "All Games"
    case inProgress = "In Progress"
    case perfected = "Perfected (100%)"
    case steam = "Steam"
    case retroAchievements = "RetroAchievements"

    var id: String { rawValue }
}

/// Native macOS Unified Achievements Hub with a per-game completion overview (cover art + progress bars +
/// perfected badges) AND a chronological Recent Unlocks feed across Steam & RetroAchievements.
struct AchievementsView: View {
    @Bindable var appState: AppState
    var onOpenDetail: ((LibraryGame) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    @State private var overviewTab: AchievementOverviewTab = .byGame
    @State private var gameFilter: AchievementGameFilter = .all
    @State private var filter: AchievementFeedFilter = .all
    @State private var searchText: String = ""
    @State private var showingRASignInSheet = false

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var goldTint: Color {
        colorScheme == .dark
            ? Color(red: 0.98, green: 0.78, blue: 0.28)
            : Color(red: 0.60, green: 0.37, blue: 0.0)
    }

    private var successTint: Color {
        colorScheme == .dark
            ? Color(red: 0.42, green: 0.88, blue: 0.56)
            : Color(red: 0.06, green: 0.44, blue: 0.18)
    }

    private var filteredFeed: [UnifiedAchievementFeedItem] {
        var items = appState.achievementFeed
        switch filter {
        case .all: break
        case .unlocked: items = items.filter { $0.achievement.isUnlocked }
        case .hardcore: items = items.filter { $0.achievement.isHardcoreUnlocked }
        case .steam: items = items.filter { $0.achievement.provider == .steam }
        case .retroAchievements: items = items.filter { $0.achievement.provider == .retroAchievements }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            items = items.filter {
                $0.achievement.title.localizedCaseInsensitiveContains(q)
                    || ($0.achievement.description?.localizedCaseInsensitiveContains(q) ?? false)
                    || $0.gameTitle.localizedCaseInsensitiveContains(q)
            }
        }
        return items
    }

    private struct GameAchievementCardData: Identifiable {
        let game: LibraryGame
        let summary: AchievementSummary
        var id: String { game.id }
        var isPerfected: Bool { summary.totalCount > 0 && summary.unlockedCount >= summary.totalCount }
    }

    private var trackedGamesWithAchievements: [GameAchievementCardData] {
        appState.visibleLibraryGames.compactMap { game -> GameAchievementCardData? in
            guard let summary = appState.achievementSummariesByGameID[game.id],
                  summary.totalCount > 0 else { return nil }
            return GameAchievementCardData(game: game, summary: summary)
        }
        .sorted { lhs, rhs in
            if lhs.summary.completionFraction != rhs.summary.completionFraction {
                return lhs.summary.completionFraction > rhs.summary.completionFraction
            }
            if lhs.summary.unlockedCount != rhs.summary.unlockedCount {
                return lhs.summary.unlockedCount > rhs.summary.unlockedCount
            }
            return lhs.game.game.title.localizedCaseInsensitiveCompare(rhs.game.game.title) == .orderedAscending
        }
    }

    private var filteredTrackedGames: [GameAchievementCardData] {
        var list = trackedGamesWithAchievements
        switch gameFilter {
        case .all: break
        case .inProgress:
            list = list.filter { $0.summary.unlockedCount > 0 && !$0.isPerfected }
        case .perfected:
            list = list.filter(\.isPerfected)
        case .steam:
            list = list.filter { $0.game.game.source == .steam }
        case .retroAchievements:
            list = list.filter { $0.game.game.source == .rom }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter {
                $0.game.game.title.localizedCaseInsensitiveContains(q)
                    || $0.game.game.platformSystem.displayName.localizedCaseInsensitiveContains(q)
            }
        }
        return list
    }

    private var perfectedGamesCount: Int {
        trackedGamesWithAchievements.filter(\.isPerfected).count
    }

    private var canSyncAnyService: Bool {
        let steamReady = appState.isSteamConnected
        let raReady = appState.raSession != nil
        return steamReady || raReady
    }

    private var connectedCount: Int {
        var count = 0
        if appState.isSteamConnected { count += 1 }
        if appState.raSession != nil { count += 1 }
        return count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerRow
                summaryStrip
                connectionsSection

                if let status = appState.achievementStatusMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(accent)
                        Text(status)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Dismiss") {
                            appState.achievementStatusMessage = nil
                        }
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

                overviewContentSection
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $showingRASignInSheet) {
            RetroAchievementsSignInSheet(appState: appState) {
                showingRASignInSheet = false
            }
        }
        .task {
            await appState.refreshAchievementsFromDB()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Achievements")
                    .font(.largeTitle.weight(.bold))
                Text("Track completion progress and recent unlocks across Steam and RetroAchievements.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await appState.syncAllAchievements() }
            } label: {
                Label(
                    appState.isSyncingAchievements ? "Syncing…" : "Sync Achievements",
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(LarTheme.brandFill)
            .disabled(appState.isSyncingAchievements || !canSyncAnyService)
        }
    }

    private var summaryStrip: some View {
        let kpis = appState.achievementKPIs
        let overallPct = kpis.totalTracked > 0
            ? Int((Double(kpis.unlockedCount) / Double(kpis.totalTracked) * 100.0).rounded())
            : 0
        return HStack(spacing: 14) {
            kpiCard(
                label: "UNLOCKED",
                value: "\(kpis.unlockedCount)",
                caption: kpis.totalTracked == 0
                    ? "No synced achievements"
                    : "of \(kpis.totalTracked) (\(overallPct)% overall)",
                icon: "trophy.fill",
                tint: accent
            )
            kpiCard(
                label: "PERFECTED GAMES",
                value: "\(perfectedGamesCount)",
                caption: trackedGamesWithAchievements.isEmpty
                    ? "Complete 100% of a game"
                    : "of \(trackedGamesWithAchievements.count) tracked \(trackedGamesWithAchievements.count == 1 ? "game" : "games")",
                icon: "crown.fill",
                tint: goldTint
            )
            kpiCard(
                label: "HARDCORE",
                value: "\(kpis.hardcoreCount)",
                caption: "RetroAchievements hardcore",
                icon: "flame.fill",
                tint: goldTint
            )
            kpiCard(
                label: "RETRO POINTS",
                value: "\(kpis.earnedPoints)",
                caption: "\(connectedCount) / 2 accounts connected",
                icon: "star.fill",
                tint: successTint
            )
        }
    }

    private func kpiCard(label: String, value: String, caption: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var connectionsSection: some View {
        HStack(alignment: .top, spacing: 14) {
            // RetroAchievements Card
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("RetroAchievements", systemImage: "gamecontroller.fill")
                        .font(.headline)
                    Spacer()
                    if appState.raSession != nil {
                        statusPill("Connected", tint: successTint)
                    } else {
                        statusPill("Not Connected", tint: .secondary)
                    }
                }

                if let ra = appState.raSession {
                    Text(
                        ra.hasToken
                            ? "Signed in as **\(ra.username)**. Achievements unlock automatically while playing in RetroArch."
                            : "Connected with an API key for **\(ra.username)**. Sign in with your account to earn achievements while playing in RetroArch."
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 12) {
                        Toggle("Hardcore Mode", isOn: $appState.retroAchievementsHardcore)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button("Manage…") {
                            showingRASignInSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("Sign Out", role: .destructive) {
                            appState.signOutRetroAchievements()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    Text("Sign in with your RetroAchievements account to track and earn classic console achievements. Your sign-in token is stored encrypted locally on this Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Sign In to RetroAchievements…") {
                            showingRASignInSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            // Steam Achievements Card
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Steam Achievements", systemImage: "cloud.fill")
                        .font(.headline)
                    Spacer()
                    if appState.steamSessionExpired {
                        statusPill("Session Expired", tint: goldTint)
                    } else if appState.isSteamConnected {
                        statusPill("Connected", tint: successTint)
                    } else {
                        statusPill("Not Connected", tint: .secondary)
                    }
                }

                if appState.steamSessionExpired {
                    Text("Your Steam session expired. Scan a new QR code with the Steam Mobile App to resume syncing achievements.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Sign Out", role: .destructive) {
                            appState.signOutSteam()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Button("Sign In with Steam QR…") {
                            appState.showingSteamSignInSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    }
                } else if appState.isSteamConnected {
                    Text("Signed in as **\(appState.steamAccountName ?? appState.steamID64)**. Syncing your Steam library, playtime, and achievements.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Sign Out", role: .destructive) {
                            appState.signOutSteam()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    Text("Scan a QR code with the Steam Mobile App to sync your Steam library, playtime, and achievements.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Sign In with Steam QR…") {
                            appState.showingSteamSignInSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var overviewContentSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Picker("View", selection: $overviewTab) {
                    ForEach(AchievementOverviewTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)

                if overviewTab == .byGame {
                    Picker("Game Filter", selection: $gameFilter) {
                        ForEach(AchievementGameFilter.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                } else {
                    Picker("Filter", selection: $filter) {
                        ForEach(AchievementFeedFilter.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField(overviewTab == .byGame ? "Filter games" : "Filter achievements or games", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 220)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                )
            }

            if overviewTab == .byGame {
                gamesOverviewGrid
            } else {
                feedListContent
            }
        }
    }

    @ViewBuilder
    private var gamesOverviewGrid: some View {
        let items = filteredTrackedGames
        if items.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "trophy")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)
                Text(trackedGamesWithAchievements.isEmpty ? "No Achievements Synced Yet" : "No Matching Games")
                    .font(.headline)
                Text(trackedGamesWithAchievements.isEmpty
                     ? "Connect Steam or RetroAchievements above, then click Sync Achievements to see your per-game progress."
                     : "Try switching the filter or clearing your search.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 14)],
                spacing: 14
            ) {
                ForEach(items) { item in
                    gameAchievementProgressCard(item)
                }
            }
        }
    }

    private func gameAchievementProgressCard(_ item: GameAchievementCardData) -> some View {
        let summary = item.summary
        let pct = Int((summary.completionFraction * 100).rounded())
        let isSteam = item.game.game.source == .steam

        return Button {
            onOpenDetail?(item.game)
        } label: {
            HStack(spacing: 14) {
                GameCoverArtworkView(
                    libraryGame: item.game,
                    width: 58,
                    height: 84,
                    isSelected: false,
                    achievementProgress: summary.totalCount > 0 ? summary.completionFraction : nil,
                    cacheRoot: appState.paths.artworkCacheDirectory
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(item.game.game.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if item.isPerfected {
                            Label("100%", systemImage: "crown.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(goldTint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(goldTint.opacity(colorScheme == .dark ? 0.22 : 0.14)))
                        }
                    }

                    HStack(spacing: 6) {
                        Text(isSteam ? "Steam" : "RetroAchievements")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(isSteam ? accent : successTint)
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(item.game.game.platformSystem.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("\(summary.unlockedCount) / \(summary.totalCount) unlocked")
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(pct)%")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(item.isPerfected ? goldTint : accent)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.10))
                                Capsule()
                                    .fill(item.isPerfected ? goldTint : accent)
                                    .frame(width: max(summary.unlockedCount > 0 ? 4 : 0, geo.size.width * CGFloat(summary.completionFraction)))
                            }
                        }
                        .frame(height: 5)
                    }

                    if summary.hardcoreCount > 0 {
                        Text("\(summary.hardcoreCount) Hardcore")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(goldTint)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(item.isPerfected ? goldTint.opacity(0.35) : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var feedListContent: some View {
        VStack(alignment: .leading, spacing: 14) {

            if filteredFeed.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "trophy")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(appState.achievementFeed.isEmpty ? "No Achievements Synced Yet" : "No Matching Achievements")
                        .font(.headline)
                    Text(
                        appState.achievementFeed.isEmpty
                            ? "Connect Steam or RetroAchievements above, then click Sync Achievements."
                            : "Try clearing the active filter or search term."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.35 : 0.6))
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(filteredFeed.enumerated()), id: \.element.id) { idx, item in
                        achievementRow(item)
                        if idx < filteredFeed.count - 1 {
                            Divider()
                                .padding(.leading, 56)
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

    private func achievementRow(_ item: UnifiedAchievementFeedItem) -> some View {
        let ach = item.achievement
        let badgeTint: Color = ach.isHardcoreUnlocked
            ? goldTint
            : (ach.isUnlocked ? accent : .secondary.opacity(0.45))

        return HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(badgeTint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                    .frame(width: 38, height: 38)
                Image(systemName: ach.isHardcoreUnlocked ? "flame.fill" : (ach.isUnlocked ? "trophy.fill" : "lock.fill"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(badgeTint)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(ach.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ach.isUnlocked ? .primary : .secondary)
                    if ach.isHardcoreUnlocked {
                        statusPill("Hardcore", tint: goldTint)
                    } else if ach.isUnlocked {
                        statusPill(ach.provider == .retroAchievements ? "Softcore" : "Unlocked", tint: successTint)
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

                HStack(spacing: 6) {
                    PlatformGlyphView(system: item.platformSystem, size: 11)
                        .foregroundStyle(.secondary)
                    Text(item.gameTitle)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(ach.provider.displayName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                if let hcDate = ach.hardcoreUnlockedAt {
                    let hcLabel = hcDate.timeIntervalSince1970 > 1000
                        ? hcDate.formatted(date: .abbreviated, time: .shortened)
                        : "Hardcore"
                    Label(hcLabel, systemImage: "flame.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(goldTint)
                }
                if let scDate = ach.unlockedAt {
                    if scDate.timeIntervalSince1970 > 1000 {
                        let prefix = (ach.provider == .retroAchievements && ach.hardcoreUnlockedAt != nil) ? "Softcore · " : ""
                        Text("\(prefix)\(scDate.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if ach.hardcoreUnlockedAt == nil {
                        Text("Unlocked")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                if !ach.isUnlocked {
                    Text("Locked")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func statusPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.12)))
    }
}

/// One-time RetroAchievements sign-in sheet. Exchanges username + password once for `cheevos_token`
/// via HTTPS POST and immediately discards the raw password (never persisted anywhere).
struct RetroAchievementsSignInSheet: View {
    @Bindable var appState: AppState
    let onDismiss: () -> Void

    @State private var username: String = ""
    @State private var password: String = ""
    @State private var webAPIKey: String = ""
    @State private var showingAdvancedKey = false
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sign In to RetroAchievements")
                    .font(.title3.weight(.semibold))
                Text("Sign in with your RetroAchievements account. Your password is used once to sign in and isn't saved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Username")
                        .font(.subheadline.weight(.medium))
                    TextField("RetroAchievements username", text: $username)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled(true)
                        .textContentType(.username)
                    if username.contains("@") {
                        Text("Use your RetroAchievements username, not your email address.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Password")
                        .font(.subheadline.weight(.medium))
                    SecureField("Password", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(.password)
                        .onSubmit {
                            if !isSubmitting && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty {
                                submit()
                            }
                        }
                }

                DisclosureGroup("Advanced: Web API Key (Optional)", isExpanded: $showingAdvancedKey) {
                    VStack(alignment: .leading, spacing: 6) {
                        SecureField("From retroachievements.org/controlpanel.php", text: $webAPIKey)
                            .textFieldStyle(.roundedBorder)
                        Text("Adds exact unlock times. Your sign-in already syncs achievements automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

                if let errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .padding(20)

            Spacer(minLength: 0)
            Divider()

            HStack {
                if appState.raSession != nil && showingAdvancedKey {
                    Button("Save API Key Only") {
                        saveAPIKeyOnly()
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSubmitting || webAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Spacer()
                Button("Cancel") {
                    password = ""
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(isSubmitting ? "Signing In…" : "Sign In") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting || username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 480, height: showingAdvancedKey ? 430 : 350)
        .onAppear {
            if let existing = appState.raSession?.username {
                username = existing
            }
        }
    }

    private func saveAPIKeyOnly() {
        isSubmitting = true
        errorMessage = nil
        let key = webAPIKey
        Task {
            let err = await appState.saveRetroAchievementsWebAPIKey(key)
            isSubmitting = false
            if let err {
                errorMessage = err
            } else {
                onDismiss()
            }
        }
    }

    private func submit() {
        isSubmitting = true
        errorMessage = nil
        let submittedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPass = password
        Task {
            let err = await appState.loginRetroAchievements(
                username: submittedUser,
                password: rawPass,
                webAPIKey: webAPIKey.isEmpty ? nil : webAPIKey
            )
            isSubmitting = false
            if let err {
                errorMessage = err
            } else {
                password = ""
                onDismiss()
            }
        }
    }
}

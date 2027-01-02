import LarGamesCore
import SwiftUI

/// Achievements from Steam and RetroAchievements: how far along each game is, or every unlock by day.
struct AchievementsView: View {
    @Bindable var appState: AppState
    /// Kept by the window, so coming back from a game finds the page as it was left.
    @Binding var filters: Filters
    let onOpenGame: (LibraryGame) -> Void

    @State private var showingRASignIn = false

    enum Mode: String, CaseIterable, Identifiable {
        case games = "Games"
        case activity = "Activity"
        var id: Self { self }
    }

    enum Progress: String, CaseIterable, Identifiable {
        case all = "All Games"
        case started = "In Progress"
        case complete = "Completed"
        var id: Self { self }
    }

    enum Unlocks: String, CaseIterable, Identifiable {
        case unlocked = "Unlocked"
        case hardcore = "Hardcore"
        var id: Self { self }
    }

    struct Filters {
        var mode = Mode.games
        var provider: AchievementProvider?
        var progress = Progress.all
        var unlocks = Unlocks.unlocked
        var searchText = ""
    }

    private struct TrackedGame: Identifiable {
        let game: LibraryGame
        let summary: AchievementSummary
        var id: String { game.id }
        var isComplete: Bool { summary.unlockedCount >= summary.totalCount }
        var provider: AchievementProvider { game.game.source == .steam ? .steam : .retroAchievements }
    }

    private struct Day: Identifiable {
        let title: String
        var items: [UnifiedAchievementFeedItem]
        var id: String { title }
    }

    private var mode: Mode { filters.mode }
    private var query: String { filters.searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let tracked = trackedGames
        LarPage {
            let isEmpty = tracked.isEmpty && appState.achievementFeed.isEmpty
            VStack(spacing: LarSpacing.control) {
                notices
                if !isEmpty { stats(tracked) }
            }
            if isEmpty {
                ContentUnavailableView(
                    "No Achievements Yet", systemImage: "trophy",
                    description: Text("Sign in to Steam or RetroAchievements, then sync to follow every game here.")
                )
                .frame(maxWidth: .infinity, minHeight: 320)
            } else {
                switch mode {
                case .games: gameGrid(tracked)
                case .activity: activity
                }
            }
        }
        .searchable(text: $filters.searchText, placement: .toolbar, prompt: mode == .games ? "Games" : "Achievements and Games")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $filters.mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                filterMenu
                accountsMenu
                Button("Sync Achievements", systemImage: "arrow.triangle.2.circlepath") {
                    Task { await appState.syncAllAchievements() }
                }
                .disabled(appState.isSyncingAchievements || !(appState.isSteamConnected || appState.raSession != nil))
                .help("Sync Achievements")
            }
            CouchModeToolbarItem(appState: appState)
        }
        .sheet(isPresented: $showingRASignIn) {
            RetroAchievementsSignInSheet(appState: appState) { showingRASignIn = false }
        }
        .task { await appState.refreshAchievementsFromDB() }
    }

    // MARK: - Toolbar

    private var filterMenu: some View {
        let isFiltering = filters.provider != nil || (mode == .games ? filters.progress != .all : filters.unlocks != .unlocked)
        return Menu("Filter", systemImage: "line.3.horizontal.decrease") {
            if mode == .games {
                Picker("Progress", selection: $filters.progress) {
                    ForEach(Progress.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            } else {
                Picker("Achievements", selection: $filters.unlocks) {
                    ForEach(Unlocks.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
            }
            Picker("From", selection: $filters.provider) {
                Text("All Accounts").tag(AchievementProvider?.none)
                Text("Steam").tag(AchievementProvider?.some(.steam))
                Text("RetroAchievements").tag(AchievementProvider?.some(.retroAchievements))
            }
            .pickerStyle(.inline)
        }
        .symbolVariant(isFiltering ? .circle.fill : .none)
        .help("Filter")
    }

    private var accountsMenu: some View {
        Menu("Accounts", systemImage: "person.crop.circle") {
            Section(appState.isSteamConnected ? "Steam: \(appState.steamAccountName ?? appState.steamID64)" : "Steam") {
                if appState.isSteamConnected || appState.steamSessionExpired {
                    Button("Sign Out of Steam") { appState.signOutSteam() }
                }
                if !appState.isSteamConnected {
                    Button("Sign In to Steam…") { appState.showingSteamSignInSheet = true }
                }
            }
            Section(appState.raSession.map { "RetroAchievements: \($0.username)" } ?? "RetroAchievements") {
                if appState.raSession != nil {
                    Toggle("Hardcore Mode", isOn: $appState.retroAchievementsHardcore)
                    Button("Manage Account…") { showingRASignIn = true }
                    Button("Sign Out of RetroAchievements") { appState.signOutRetroAchievements() }
                } else {
                    Button("Sign In to RetroAchievements…") { showingRASignIn = true }
                }
            }
        }
        .help("Accounts")
    }

    // MARK: - Notices

    @ViewBuilder
    private var notices: some View {
        if appState.isSyncingAchievements { LarNotice(.progress, "Syncing achievements…") }
        if let status = appState.achievementStatusMessage {
            LarNotice(.info, status) { Button("Dismiss") { appState.achievementStatusMessage = nil } }
        }
        if appState.steamSessionExpired {
            LarNotice(.warning, "Your Steam session expired", message: "Sign in again to keep syncing achievements.") {
                Button("Sign In…") { appState.showingSteamSignInSheet = true }
            }
        } else if !appState.isSteamConnected {
            LarNotice(
                .info, "Add your Steam achievements",
                message: "Scan a code with the Steam app on your phone to sync your library, playtime and achievements."
            ) {
                Button("Sign In…") { appState.showingSteamSignInSheet = true }
            }
        }
        if let session = appState.raSession {
            if !session.hasToken {
                LarNotice(
                    .info, "RetroAchievements can only be read",
                    message: "Sign in with your password to earn them while you play in RetroArch."
                ) {
                    Button("Sign In…") { showingRASignIn = true }
                }
            }
        } else {
            LarNotice(
                .info, "Earn achievements in classic games",
                message: "Sign in to RetroAchievements to unlock them as you play in RetroArch."
            ) {
                Button("Sign In…") { showingRASignIn = true }
            }
        }
    }

    // MARK: - Figures

    private func stats(_ tracked: [TrackedGame]) -> some View {
        let figures = appState.achievementKPIs
        let fraction = figures.totalTracked > 0 ? Double(figures.unlockedCount) / Double(figures.totalTracked) : 0
        return LarStatRow {
            LarStat(
                title: "Unlocked", value: figures.unlockedCount.formatted(),
                caption: "of \(figures.totalTracked.formatted()) · \(fraction.formatted(.percent.precision(.fractionLength(0))))"
            )
            LarStat(
                title: "Completed Games", value: "\(tracked.count(where: \.isComplete))",
                caption: tracked.count == 1 ? "of 1 game" : "of \(tracked.count) games"
            )
            LarStat(title: "Hardcore", value: figures.hardcoreCount.formatted(), caption: "RetroAchievements")
            LarStat(title: "Points", value: figures.earnedPoints.formatted(), caption: "RetroAchievements")
        }
    }

    // MARK: - Games

    private var trackedGames: [TrackedGame] {
        appState.library.all.compactMap { game in
            guard let summary = appState.achievementSummariesByGameID[game.id], summary.totalCount > 0 else { return nil }
            return TrackedGame(game: game, summary: summary)
        }
    }

    @ViewBuilder
    private func gameGrid(_ tracked: [TrackedGame]) -> some View {
        let shown = tracked.filter { item in
            (filters.provider == nil || item.provider == filters.provider)
                && (query.isEmpty || item.game.game.title.localizedCaseInsensitiveContains(query)
                    || item.game.game.platformSystem.displayName.localizedCaseInsensitiveContains(query))
                && (filters.progress == .all || (filters.progress == .complete ? item.isComplete : item.summary.unlockedCount > 0 && !item.isComplete))
        }
        // The library is already by title, which the sort keeps between games as far along.
        .enumerated()
        .sorted {
            ($1.element.summary.completionFraction, $0.offset) < ($0.element.summary.completionFraction, $1.offset)
        }
        .map(\.element)
        if shown.isEmpty {
            noMatches
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 300), spacing: LarSpacing.standard)], spacing: LarSpacing.standard
            ) {
                ForEach(shown) { item in
                    Button { onOpenGame(item.game) } label: { card(item) }
                        .buttonStyle(LarCardButtonStyle())
                }
            }
        }
    }

    private func card(_ item: TrackedGame) -> some View {
        let summary = item.summary
        return HStack(spacing: LarSpacing.control) {
            GameCoverView(
                game: item.game, width: 54, height: 78, cacheRoot: appState.paths.artworkCacheDirectory,
                allowsRemoteSteamCover: item.game.game.source == .steam
            )
            VStack(alignment: .leading, spacing: LarSpacing.related) {
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text(verbatim: item.game.game.title).font(.callout.weight(.semibold)).larSingleLine()
                    Text(item.game.game.platformSystem.displayName).font(.caption).foregroundStyle(.secondary)
                }
                LarProgressBar(
                    value: summary.completionFraction, tint: item.isComplete ? LarColor.gold : LarColor.accent
                )
                HStack(spacing: LarSpacing.related) {
                    Text("\(summary.unlockedCount) of \(summary.totalCount)")
                    Spacer(minLength: 0)
                    if item.isComplete {
                        Label("Completed", systemImage: "crown.fill").foregroundStyle(LarColor.gold)
                    } else if summary.hardcoreCount > 0 {
                        Text("\(summary.hardcoreCount) Hardcore").foregroundStyle(LarColor.gold)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        }
    }

    // MARK: - Activity

    private var days: [Day] {
        var days: [Day] = []
        for item in appState.achievementFeed {
            let achievement = item.achievement
            let matches = switch filters.unlocks {
            case .unlocked: achievement.isUnlocked
            case .hardcore: achievement.isHardcoreUnlocked
            }
            guard matches, filters.provider == nil || achievement.provider == filters.provider else { continue }
            guard query.isEmpty || [
                achievement.title, achievement.description ?? "", item.gameTitle, item.platformSystem.displayName,
            ]
                .contains(where: { $0.localizedCaseInsensitiveContains(query) })
            else { continue }
            let title = if let date = achievement.latestUnlockDate, date.timeIntervalSince1970 > 1000 {
                date.larDayTitle
            } else {
                "Earlier"
            }
            if days.last?.title == title {
                days[days.count - 1].items.append(item)
            } else if let index = days.firstIndex(where: { $0.title == title }) {
                days[index].items.append(item)
            } else {
                days.append(Day(title: title, items: [item]))
            }
        }
        return days
    }

    @ViewBuilder
    private var activity: some View {
        let days = days
        if days.isEmpty {
            noMatches
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days) { day in
                    Section {
                        ForEach(day.items) { item in
                            AchievementRow(
                                appState: appState, achievement: item.achievement, gameTitle: item.gameTitle
                            )
                            .padding(.vertical, LarSpacing.standard)
                            Divider().padding(.leading, 52)
                        }
                    } header: {
                        Text(verbatim: day.title)
                            .font(.title3.weight(.bold))
                            .padding(.top, LarSpacing.spacious)
                            .padding(.bottom, LarSpacing.compact)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .padding(.top, -LarSpacing.spacious)
        }
    }

    private var noMatches: some View {
        ContentUnavailableView {
            Label("No Matches", systemImage: "trophy")
        } description: {
            Text("Nothing fits this filter or search.")
        } actions: {
            Button("Clear Filters") {
                filters.provider = nil
                filters.progress = .all
                filters.unlocks = .unlocked
                filters.searchText = ""
            }
        }
        .frame(maxWidth: .infinity, minHeight: 260)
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

    private var canSubmit: Bool {
        !isSubmitting && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    var body: some View {
        LarSheet(
            "Sign In to RetroAchievements",
            subtitle: "Your password is used once to sign in and isn’t saved."
        ) {
            LarIconTile(systemImage: "trophy.fill", size: 44)
        } content: {
            Form {
                Section {
                    TextField("Username", text: $username)
                        .autocorrectionDisabled(true)
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .onSubmit { if canSubmit { submit() } }
                } footer: {
                    if username.contains("@") {
                        Text("Use your RetroAchievements username, not your email address.")
                            .foregroundStyle(LarColor.warning)
                    }
                }
                Section {
                    DisclosureGroup("Web API Key", isExpanded: $showingAdvancedKey) {
                        SecureField("Key", text: $webAPIKey)
                        Text("Optional. Adds exact unlock times. Find it at retroachievements.org/controlpanel.php.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let errorMessage { LarNotice(.critical, errorMessage) }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        } footer: {
            if appState.raSession != nil && showingAdvancedKey {
                Button("Save Key Only") { saveAPIKeyOnly() }
                    .disabled(isSubmitting || webAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Spacer()
            Button("Cancel") {
                password = ""
                onDismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button(isSubmitting ? "Signing In…" : "Sign In") { submit() }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
        }
        .frame(width: 480, height: showingAdvancedKey || errorMessage != nil ? 470 : 360)
        .onAppear {
            if let existing = appState.raSession?.username { username = existing }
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

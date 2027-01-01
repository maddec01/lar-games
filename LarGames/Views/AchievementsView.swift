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

/// Native macOS Unified Achievements view merging Steam Achievements and RetroAchievements
/// (with separate Softcore and Hardcore timestamps and one-time RA password-to-token sign-in).
struct AchievementsView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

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

    private var canSyncAnyService: Bool {
        let steamReady = appState.hasSteamWebAPIKey && !appState.steamID64.isEmpty
        let raReady = appState.raSession?.hasWebAPIKey == true
        return steamReady || raReady
    }

    private var connectedCount: Int {
        var count = 0
        if appState.hasSteamWebAPIKey && !appState.steamID64.isEmpty { count += 1 }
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

                feedSection
            }
            .padding(28)
            .frame(maxWidth: 1080, alignment: .leading)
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
                Text("Unified Achievements")
                    .font(.largeTitle.weight(.bold))
                Text("Steam Achievements and RetroAchievements (Softcore & Hardcore) in one chronological feed.")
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
        return HStack(spacing: 14) {
            kpiCard(
                label: "UNLOCKED",
                value: "\(kpis.unlockedCount)",
                caption: kpis.totalTracked == 0
                    ? "No synced achievements"
                    : "of \(kpis.totalTracked) tracked",
                icon: "trophy.fill",
                tint: accent
            )
            kpiCard(
                label: "HARDCORE",
                value: "\(kpis.hardcoreCount)",
                caption: "Hardcore unlocks",
                icon: "flame.fill",
                tint: goldTint
            )
            kpiCard(
                label: "RETRO POINTS",
                value: "\(kpis.earnedPoints)",
                caption: "Earned across ROMs",
                icon: "star.fill",
                tint: successTint
            )
            kpiCard(
                label: "ACCOUNTS",
                value: "\(connectedCount) / 2",
                caption: connectedCount == 2 ? "Steam & RA connected" : "Keychain-protected",
                icon: "person.badge.key.fill",
                tint: .secondary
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
                    if let ra = appState.raSession {
                        statusPill(ra.hasToken ? "Token Saved" : "API Key Only", tint: successTint)
                    } else {
                        statusPill("Not Connected", tint: .secondary)
                    }
                }

                if let ra = appState.raSession {
                    Text("Signed in as **\(ra.username)**. Session tokens are handed to RetroArch strictly in ephemeral 0600 per-session configs — never written to your user `retroarch.cfg`.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 12) {
                        Toggle("Hardcore Mode", isOn: $appState.retroAchievementsHardcore)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button("Configure…") {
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
                    Text("Sign in once to exchange your password for a Keychain-stored `cheevos_token`. Your password is never persisted to disk, SQLite, or Keychain.")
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
                    if appState.hasSteamWebAPIKey && !appState.steamID64.isEmpty {
                        statusPill("Connected", tint: successTint)
                    } else {
                        statusPill("Setup in Settings", tint: .secondary)
                    }
                }

                if appState.hasSteamWebAPIKey && !appState.steamID64.isEmpty {
                    Text("Syncing SteamID64 `\(appState.steamID64)` read-only via the official Steam Web API (`GetSchemaForGame` & `GetPlayerAchievements`). Zero Steam config mutations.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Add your Steam Web API key and SteamID64 under **Settings → Library** to include Steam Achievements alongside your retro collection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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

    private var feedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Picker("Filter", selection: $filter) {
                    ForEach(AchievementFeedFilter.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 480)

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter achievements or games", text: $searchText)
                        .textFieldStyle(.plain)
                        .frame(width: 210)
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

            if filteredFeed.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "trophy")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text(appState.achievementFeed.isEmpty ? "No Achievements Synced Yet" : "No Matching Achievements")
                        .font(.headline)
                    Text(
                        appState.achievementFeed.isEmpty
                            ? "Connect Steam or RetroAchievements above and click Sync Achievements to populate your unified feed."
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
                    Label(hcDate.formatted(date: .abbreviated, time: .shortened), systemImage: "flame.fill")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(goldTint)
                }
                if let scDate = ach.unlockedAt {
                    let prefix = (ach.provider == .retroAchievements && ach.hardcoreUnlockedAt != nil) ? "Softcore · " : ""
                    Text("\(prefix)\(scDate.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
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
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sign In to RetroAchievements")
                    .font(.title3.weight(.semibold))
                Text("Your password is sent once over HTTPS POST to obtain a `cheevos_token` and is immediately discarded — never stored in Keychain, SQLite, or RetroArch configs.")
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
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Password (one-time token exchange)")
                        .font(.subheadline.weight(.medium))
                    SecureField("Password (never saved)", text: $password)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Web API Key (optional, enables achievement feed sync)")
                        .font(.subheadline.weight(.medium))
                    SecureField("From retroachievements.org/controlpanel.php", text: $webAPIKey)
                        .textFieldStyle(.roundedBorder)
                }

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
                if appState.raSession != nil {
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

                Button(isSubmitting ? "Signing In…" : "Exchange Token & Save") {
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
        .frame(width: 510, height: 400)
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
        let rawPass = password
        password = ""
        Task {
            let err = await appState.loginRetroAchievements(
                username: username,
                password: rawPass,
                webAPIKey: webAPIKey.isEmpty ? nil : webAPIKey
            )
            isSubmitting = false
            if let err {
                errorMessage = err
            } else {
                onDismiss()
            }
        }
    }
}

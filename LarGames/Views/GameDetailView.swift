import LarGamesCore
import SwiftUI

/// A game's page: its art with the main actions, how it stands at a glance, then its achievements and sessions beside
/// how it runs, where it's installed and its saves. Dark in every appearance, as Lar Video's title pages are, so the
/// art carries it.
struct GameDetailView: View {
    @Bindable var appState: AppState
    let libraryGame: LibraryGame
    var confirmations = 0

    /// The app's own, for what the page presents.
    @Environment(\.colorScheme) private var appColorScheme
    @State private var isWide = true
    @State private var showingOptions = false
    @State private var showingRASignIn = false
    @State private var confirmingUnlock = false
    @State private var achievementFilter = AchievementFilter.all
    @State private var showsAllAchievements = false
    @State private var showsAllSessions = false

    private enum AchievementFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case unlocked = "Unlocked"
        case locked = "Locked"
        var id: Self { self }
    }

    private var cacheRoot: URL { appState.paths.artworkCacheDirectory }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: LarSpacing.page) {
                    notices
                    stats
                    if isWide {
                        HStack(alignment: .top, spacing: LarSpacing.page) {
                            mainColumn.frame(maxWidth: .infinity, alignment: .topLeading)
                            sideColumn.frame(width: 340)
                        }
                    } else {
                        mainColumn
                        sideColumn
                    }
                }
                .padding(.horizontal, LarSpacing.page)
                .padding(.top, LarSpacing.spacious)
                .padding(.bottom, LarSpacing.page)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background {
            Color(white: 0.07)
                .overlay { GameAmbience(game: libraryGame, cacheRoot: cacheRoot).opacity(0.22) }
                .backgroundExtensionEffect()
                .ignoresSafeArea()
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 860 } action: { isWide = $0 }
        .environment(\.colorScheme, .dark)
        .toolbarColorScheme(.dark, for: .windowToolbar)
        .toolbar {
            // Without the window's title, the items would otherwise follow Back.
            ToolbarSpacer(.flexible)
            CouchModeToolbarItem(appState: appState)
        }
        .task { await appState.loadGameDetailsData(for: libraryGame) }
        .onChange(of: confirmations) { performMainAction() }
        .sheet(isPresented: $showingRASignIn) {
            RetroAchievementsSignInSheet(appState: appState) {
                showingRASignIn = false
                syncAchievements()
            }
            .environment(\.colorScheme, appColorScheme)
        }
        .sheet(isPresented: $showingOptions) {
            GameOverridesSheet(
                libraryGame: libraryGame,
                defaultDisplayPolicy: appState.defaultDisplayPolicy(for: libraryGame),
                onSave: { updated, installation, executable, prefix in
                    await appState.saveOverride(
                        updated, installationID: installation, customExecutablePath: executable, winePrefixPath: prefix
                    )
                },
                onReset: { await appState.clearOverride(gameID: libraryGame.id, installationID: $0) }
            )
            .environment(\.colorScheme, appColorScheme)
        }
        .confirmationDialog("Unlock Saves?", isPresented: $confirmingUnlock) {
            Button("Unlock Saves", role: .destructive) {
                Task {
                    await appState.cancelLaunch(libraryGame.id, confirmAbort: true)
                    note = nil
                }
            }
            Button("Keep Locked", role: .cancel) {}
        } message: {
            Text("Only unlock saves if \(libraryGame.game.title) failed to start. Unlocking while the game is running could cause save conflicts.")
        }
    }

    private func performMainAction() {
        Task {
            switch await appState.performMainAction(for: libraryGame) {
            case .done: note = nil
            case let .note(text): note = text
            case .confirmUnlock: confirmingUnlock = true
            }
        }
    }

    private func syncAchievements() {
        Task { await appState.loadGameDetailsData(for: libraryGame, forceSyncAchievements: true) }
    }

    private var note: String? {
        get { appState.launchNotesByGameID[libraryGame.id] }
        nonmutating set { appState.launchNotesByGameID[libraryGame.id] = newValue }
    }

    // MARK: - Hero

    private var hero: some View {
        let state = appState.playState(for: libraryGame)
        return HStack(alignment: .bottom, spacing: LarSpacing.spacious) {
            if libraryGame.artwork[.hero] == nil {
                let height: CGFloat = 220
                GameCoverView(
                    game: libraryGame, width: floor(height * libraryGame.coverAspect(mode: .nativeBoxShape)),
                    height: height, cacheRoot: cacheRoot
                )
            }
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                GameTitleArt(game: libraryGame, cacheRoot: cacheRoot)
                GameFactsLine(appState: appState, game: libraryGame)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                HStack(spacing: LarSpacing.standard) {
                    Button(state.title, systemImage: state.systemImage, action: performMainAction)
                        .buttonStyle(LarPrimaryActionStyle(tint: state.tint))
                        .disabled(!state.isActionable)
                    Group {
                        Button(
                            libraryGame.game.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                            systemImage: libraryGame.game.isFavorite ? "star.fill" : "star"
                        ) {
                            Task { await appState.toggleFavorite(gameID: libraryGame.id) }
                        }
                        .foregroundStyle(libraryGame.game.isFavorite ? LarColor.gold : .white)
                        .help(libraryGame.game.isFavorite ? "Remove from Favorites" : "Add to Favorites")
                        Button("Game Options", systemImage: "slider.horizontal.3") { showingOptions = true }
                            .help("Game Options")
                        Menu {
                            GameMenuItems(appState: appState, game: libraryGame, includesOpen: false)
                        } label: {
                            Label("More", systemImage: "ellipsis")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .help("More")
                    }
                    .buttonStyle(LarGlassCircleStyle())
                }
                .padding(.top, LarSpacing.compact)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, LarSpacing.page)
        .frame(maxWidth: .infinity, minHeight: libraryGame.artwork[.hero] == nil ? 300 : 420, alignment: .bottomLeading)
        .background {
            GameBackdrop(game: libraryGame, cacheRoot: cacheRoot)
                .overlay {
                    LinearGradient(
                        colors: [.black.opacity(0.6), .clear], startPoint: .bottomLeading, endPoint: .center
                    )
                }
                .mask {
                    LinearGradient(
                        stops: [.init(color: .black, location: 0.45), .init(color: .clear, location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .backgroundExtensionEffect()
        }
    }

    // MARK: - Notices

    @ViewBuilder
    private var notices: some View {
        if let session = appState.activeSession(for: libraryGame.id) {
            switch (session.status, session.uiDismissedLaunchBanner) {
            case (.launching, true):
                LarNotice(
                    .warning, "Waiting for Steam to start the game", message: "Saves stay protected until it closes."
                ) {
                    Button("Unlock Saves…") { confirmingUnlock = true }
                }
            case (.launching, false):
                LarNotice(.progress, "Launching with \(session.runnerID.displayName)…") {
                    Button("Hide") { Task { await appState.cancelLaunch(libraryGame.id, confirmAbort: false) } }
                }
            default:
                LarNotice(
                    .success, "Playing with \(session.runnerID.displayName)",
                    message: "Saves are protected until you quit."
                )
            }
        } else if appState.installingGameID == libraryGame.id {
            LarNotice(.progress, appState.installProgressByGameID[libraryGame.id] ?? "Installing…") {
                Button("Show Details…") { appState.showRunningInstall() }
                Button("Cancel") { appState.cancelActiveInstall() }
            }
        } else if let note {
            LarNotice(.info, note) { Button("Dismiss") { self.note = nil } }
        } else if let outcome = appState.installStatusBannerByGameID[libraryGame.id] {
            LarNotice(.info, outcome) {
                Button("Dismiss") { appState.dismissInstallStatusBanner(for: libraryGame.id) }
            }
        }
    }

    // MARK: - At a glance

    private var stats: some View {
        let achievements = appState.achievementSummariesByGameID[libraryGame.id].flatMap { $0.totalCount > 0 ? $0 : nil }
        let saves = appState.saveSnapshotCountsByGameID[libraryGame.id]
        return LarStatRow {
            LarStat(
                title: "Playtime", value: AppState.formatPlaytime(seconds: libraryGame.combinedPlaytimeSeconds),
                caption: playtimeCaption
            )
            LarStat(
                title: "Last Played", value: libraryGame.lastPlayedAt?.larDayTitle ?? "Never",
                caption: libraryGame.lastPlayedAt?.formatted(date: .omitted, time: .shortened)
            )
            if let achievements {
                LarStat(
                    title: "Achievements", value: "\(achievements.unlockedCount) of \(achievements.totalCount)",
                    caption: achievements.totalPoints > 0
                        ? "\(achievements.earnedPoints) of \(achievements.totalPoints) points"
                        : achievements.completionFraction.formatted(.percent.precision(.fractionLength(0)))
                )
            }
            LarStat(
                title: "Save Snapshots", value: "\(saves?.count ?? 0)",
                caption: saves?.latestAt.map { "Latest \($0.larRelativeDay)" } ?? "None yet"
            )
        }
    }

    private var playtimeCaption: String? {
        let steam = libraryGame.game.steamPlaytimeSeconds ?? 0
        let local = libraryGame.totalPlaytimeSeconds
        if steam > 0, local > 0 { return "\(AppState.formatPlaytime(seconds: local)) in Lar Games" }
        return steam > 0 ? "From Steam" : nil
    }

    // MARK: - Main column

    private var mainColumn: some View {
        VStack(alignment: .leading, spacing: LarSpacing.page) {
            achievements
            sessions
        }
    }

    @ViewBuilder
    private var achievements: some View {
        let records = appState.gameAchievementsByGameID[libraryGame.id] ?? []
        let isSyncing = appState.syncingSingleGameIDs.contains(libraryGame.id)
        if appState.supportsAchievements(libraryGame) || !records.isEmpty {
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                LarSectionHeader("Achievements") {
                    if !records.isEmpty {
                        Picker("Show", selection: $achievementFilter) {
                            ForEach(AchievementFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    if appState.isAchievementAccountConnected(for: libraryGame) {
                        Button("Sync Achievements", systemImage: "arrow.triangle.2.circlepath", action: syncAchievements)
                            .labelStyle(.iconOnly)
                            .disabled(isSyncing)
                            .help("Sync Achievements")
                    }
                }
                if let error = appState.gameAchievementErrorByGameID[libraryGame.id] {
                    LarNotice(.warning, "Achievements couldn’t sync", message: error) {
                        Button("Try Again", action: syncAchievements)
                    }
                }
                if records.isEmpty {
                    noAchievements(isSyncing: isSyncing)
                } else {
                    achievementList(records)
                }
            }
        }
    }

    @ViewBuilder
    private func achievementList(_ records: [AchievementRecord]) -> some View {
        let shown = records.filter { record in
            switch achievementFilter {
            case .all: true
            case .unlocked: record.isUnlocked
            case .locked: !record.isUnlocked
            }
        }
        if let summary = appState.achievementSummariesByGameID[libraryGame.id] {
            LarProgressBar(value: summary.completionFraction)
        }
        if shown.isEmpty {
            Text(achievementFilter == .unlocked ? "Nothing unlocked yet." : "Every achievement is unlocked.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            LarRowGroup(dividerInset: 68, isLazy: showsAllAchievements) {
                ForEach(showsAllAchievements ? shown : Array(shown.prefix(8))) { record in
                    AchievementRow(appState: appState, achievement: record)
                }
            }
            if shown.count > 8 {
                showAllButton(count: shown.count, isExpanded: $showsAllAchievements)
            }
        }
    }

    private func noAchievements(isSyncing: Bool) -> some View {
        let isSteam = libraryGame.game.source == .steam
        return Group {
            if !appState.isAchievementAccountConnected(for: libraryGame) {
                LarNotice(
                    .info, "Track this game’s achievements",
                    message: isSteam ? "Sign in to Steam to sync them." : "Sign in to RetroAchievements to earn them."
                ) {
                    Button("Sign In…") {
                        if isSteam { appState.showingSteamSignInSheet = true } else { showingRASignIn = true }
                    }
                }
            } else if isSyncing {
                LarNotice(.progress, "Checking for achievements…")
            } else if appState.gameAchievementErrorByGameID[libraryGame.id] == nil {
                Text("No achievements found for this game.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var sessions: some View {
        let all = (appState.gameSessionsByGameID[libraryGame.id] ?? []).filter {
            $0.status == .running || $0.status == .completed || $0.durationSeconds > 0
        }
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("Sessions")
            if all.isEmpty {
                Text("Sessions you play from Lar Games appear here.").font(.callout).foregroundStyle(.secondary)
            } else {
                LarRowGroup {
                    ForEach(showsAllSessions ? all : Array(all.prefix(5))) { session in
                        HStack(spacing: LarSpacing.standard) {
                            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                                Text(session.startedAt.larDayTitle).font(.callout.weight(.medium))
                                Text("\(session.startedAt.formatted(date: .omitted, time: .shortened)) · \(session.runnerID.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if session.status == .running {
                                LarTag("Playing Now", tint: LarColor.success)
                            } else {
                                Text(AppState.formatSessionDuration(seconds: session.durationSeconds))
                                    .font(.callout.weight(.medium))
                                    .monospacedDigit()
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if all.count > 5 { showAllButton(count: all.count, isExpanded: $showsAllSessions) }
            }
        }
    }

    private func showAllButton(count: Int, isExpanded: Binding<Bool>) -> some View {
        Button(isExpanded.wrappedValue ? "Show Less" : "Show All \(count)") {
            withAnimation(LarMotion.reveal) { isExpanded.wrappedValue.toggle() }
        }
        .buttonStyle(.bordered)
    }

    // MARK: - Side column

    private var sideColumn: some View {
        VStack(alignment: .leading, spacing: LarSpacing.page) {
            runsWith
            onThisMac
            saves
        }
    }

    private var runsWith: some View {
        let runtime = appState.runtimeDetails(for: libraryGame)
        let problem = appState.runtimeProblem(runtime)
        let activeInstall = appState.runtimeInstall(for: runtime)
        let updateVersion = appState.runtimeUpdateVersion(runtime.autoInstallRuntimeID)
        let isShowingLaunchSheet = appState.activeLaunchPreparation?.game.id == libraryGame.id
        let display = appState.resolvedDisplayPolicy(for: libraryGame)
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("Runs With")
            LarRowGroup {
                HStack(spacing: LarSpacing.standard) {
                    LarIconTile(systemImage: runtime.runnerID.symbolName)
                    VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                        Text(runtime.runtimeName).font(.callout.weight(.semibold)).larSingleLine()
                        Text([runtime.version, runtime.locationLabel].compactMap(\.self).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .larSingleLine()
                            .help(runtime.locationPath ?? runtime.locationLabel)
                    }
                    Spacer(minLength: 0)
                    if let activeInstall {
                        LarTag(activeInstall.title, tint: LarColor.accent)
                    } else if problem == nil {
                        if let version = updateVersion, let id = runtime.autoInstallRuntimeID {
                            Button("Update to \(version)") {
                                Task { note = await appState.installOrUpdateRuntime(id: id, suppressGlobalError: true) }
                            }
                            .controlSize(.small)
                            .disabled(appState.isChangingRuntimeLocation)
                        } else {
                            LarTag("Ready", tint: LarColor.success)
                        }
                    } else if let install = problem?.install {
                        Button(problem?.installTitle ?? "Install") {
                            Task { note = await install() }
                        }
                        .controlSize(.small)
                        .disabled(appState.isChangingRuntimeLocation)
                    } else {
                        Button("Open Runtimes") { appState.open(.runtimes) }
                            .controlSize(.small)
                    }
                }
                if let activeInstall, !isShowingLaunchSheet {
                    RuntimeProgressView(progress: activeInstall.progress) {
                        appState.cancelRuntimeInstall(id: activeInstall.id)
                    }
                } else if activeInstall == nil, let problem {
                    Label(problem.title, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(LarColor.warning)
                }
                if let core = runtime.coreDisplayName { LarFactRow("Core", core) }
                let emulatorOptions = appState.emulatorOptions(for: libraryGame.game.platformSystem)
                if libraryGame.game.platformSystem.isEmulated && emulatorOptions.count > 1 {
                    LarFactRow("Emulator") { emulatorChoiceMenu(options: emulatorOptions) }
                }
                VStack(alignment: .leading, spacing: LarSpacing.related) {
                    LarFactRow("Display") { displayModeMenu }
                    if let message = display.note {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !customLaunchOptionLines.isEmpty {
                    VStack(alignment: .leading, spacing: LarSpacing.related) {
                        LarFactRow("Custom Options") {
                            Button("Edit…") { showingOptions = true }
                                .controlSize(.small)
                        }
                        Text(customLaunchOptionLines.joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var customLaunchOptionLines: [String] {
        guard let override = libraryGame.override else { return [] }
        var lines: [String] = []
        if !override.launchArgs.isEmpty {
            lines.append(override.launchArgs.joined(separator: " "))
        }
        for key in override.envVars.keys.sorted() {
            if let value = override.envVars[key] {
                lines.append("\(key)=\(value)")
            }
        }
        return lines
    }

    private func emulatorChoiceMenu(options: [ConsoleEmulatorOption]) -> some View {
        let systemDefault = appState.resolvedRunnerID(for: libraryGame.game.platformSystem)
        return Picker("Emulator", selection: Binding {
            libraryGame.override?.runnerID
        } set: { chosen in
            Task { _ = await appState.setRunnerOverride(chosen, for: libraryGame) }
        }) {
            Text("Default (\(systemDefault.displayName))").tag(RunnerID?.none)
            Divider()
            ForEach(options) { option in
                let tags: [String] = [
                    option.isRecommended ? "Recommended" : nil,
                    appState.isEmulatorInstalled(option.suggestion.runnerID) ? "Installed" : nil,
                ].compactMap(\.self)
                let suffix = tags.isEmpty ? "" : " (\(tags.joined(separator: ", ")))"
                Text("\(option.suggestion.displayName)\(suffix)").tag(RunnerID?.some(option.suggestion.runnerID))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
    }

    private var displayModeMenu: some View {
        Picker("Display Mode", selection: Binding {
            libraryGame.override?.displayPolicy
        } set: { policy in
            Task { _ = await appState.setDisplayPolicy(policy, for: libraryGame) }
        }) {
            Text("Default (\(appState.defaultDisplayPolicy(for: libraryGame).title))").tag(DisplayPolicy?.none)
            Divider()
            ForEach(DisplayPolicy.allCases) { Text($0.title).tag(DisplayPolicy?.some($0)) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
    }

    private var onThisMac: some View {
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("On This Mac")
            if libraryGame.installations.isEmpty {
                Text("Not installed.").font(.callout).foregroundStyle(.secondary)
            } else {
                let preferred = appState.preferredInstallation(for: libraryGame)?.id
                LarRowGroup {
                    ForEach(libraryGame.installations) { installation in
                        HStack(spacing: LarSpacing.standard) {
                            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                                HStack(spacing: LarSpacing.related) {
                                    Text(libraryGame.sourceLabel(installation: installation))
                                        .font(.callout.weight(.medium))
                                    if libraryGame.installations.count > 1, installation.id == preferred {
                                        LarTag("Preferred", tint: LarColor.accent)
                                    }
                                }
                                Text(verbatim: (installation.installPath as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(installation.installPath)
                            }
                            Spacer(minLength: 0)
                            Button("Show in Finder", systemImage: "folder") {
                                NSWorkspace.shared.selectFile(
                                    installation.customExecutablePath ?? installation.executablePath
                                        ?? installation.installPath,
                                    inFileViewerRootedAtPath: ""
                                )
                            }
                            .labelStyle(.iconOnly)
                            .help("Show in Finder")
                        }
                    }
                }
            }
        }
    }

    private var saves: some View {
        let hasLocation = appState.hasSaveLocationsByGameID[libraryGame.id]
        let snapshots = appState.saveSnapshotCountsByGameID[libraryGame.id]
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionLink("Saves") { appState.open(.saveVault) }
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                Text(
                    !libraryGame.isInstalled
                        ? "Saves are kept once the game is installed."
                        : hasLocation == false
                            ? "Lar Games doesn’t know where this game saves. Add the folder in Game Options."
                            : snapshots.flatMap { snapshots in
                                snapshots.latestAt.map {
                                    "\(snapshots.count == 1 ? "1 snapshot" : "\(snapshots.count) snapshots"), latest \($0.larRelativeDay). Another is kept each time you finish playing."
                                }
                            } ?? "A snapshot is kept each time you finish playing."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                if libraryGame.isInstalled {
                    if hasLocation == false {
                        Button("Game Options…") { showingOptions = true }
                    } else {
                        Button("Back Up Now") {
                            Task {
                                await appState.createManualSaveSnapshot(for: libraryGame)
                                note = appState.saveVaultStatusMessage
                            }
                        }
                        .disabled(
                            appState.isPerformingSaveVaultOp || appState.activeSession(for: libraryGame.id) != nil
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .larCard()
        }
    }
}

extension RunnerID {
    var symbolName: String {
        switch self {
        case .nativeMacOS: "desktopcomputer"
        case .windowsProton: "pc"
        default: "gamecontroller.fill"
        }
    }
}

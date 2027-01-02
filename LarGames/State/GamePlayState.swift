import LarGamesCore
import SwiftUI

/// What a game's main action does now, shared by Game Details and Couch Mode.
enum GamePlayState: Equatable {
    case notInstalled
    case ready
    case installing(fraction: Double?)
    case preparing
    case launching
    /// A launch handed to Steam that hasn't shown a game yet, whose notice was hidden; the saves stay locked.
    case awaitingLaunch
    case running

    var title: String {
        switch self {
        case .notInstalled: "Install"
        case .ready: "Play"
        case let .installing(fraction):
            fraction.map { "Installing \(Int(($0 * 100).rounded()))%" } ?? "Installing…"
        case .preparing: "Starting…"
        case .launching: "Launching…"
        case .awaitingLaunch: "Unlock Saves…"
        case .running: "Stop"
        }
    }

    var systemImage: String {
        switch self {
        case .notInstalled, .installing: "arrow.down.circle.fill"
        case .ready: "play.fill"
        case .preparing, .launching: "hourglass"
        case .awaitingLaunch: "lock.open.fill"
        case .running: "stop.fill"
        }
    }

    var tint: Color {
        self == .running ? Color(red: 0.72, green: 0.14, blue: 0.16) : LarTheme.brandFill
    }

    /// What pressing it does in a word, for a controller's hints; nil while there is nothing to do.
    var hint: String? {
        switch self {
        case .notInstalled: "Install"
        case .ready: "Play"
        case .awaitingLaunch: "Unlock Saves"
        case .running: "Stop"
        case .installing: "Details"
        case .preparing, .launching: nil
        }
    }

    var isActionable: Bool {
        switch self {
        case .preparing: false
        case .installing, .notInstalled, .ready, .launching, .awaitingLaunch, .running: true
        }
    }
}

/// What came of a game's main action.
enum GameActionOutcome: Equatable {
    case done
    case note(String)
    /// Unlocking saves of a launch that may still be running needs the user's word.
    case confirmUnlock
}

extension AppState {
    func playState(for game: LibraryGame) -> GamePlayState {
        if installingGameID == game.id {
            return .installing(fraction: installProgressFractionByGameID[game.id].map { min(max($0, 0), 1) })
        }
        if let session = activeSession(for: game.id) {
            guard session.status == .launching else { return .running }
            return session.uiDismissedLaunchBanner ? .awaitingLaunch : .launching
        }
        if launchingGameIDs.contains(game.id) || activeLaunchPreparation?.game.id == game.id { return .preparing }
        return game.isInstalled ? .ready : .notInstalled
    }

    func performMainAction(for game: LibraryGame) async -> GameActionOutcome {
        switch playState(for: game) {
        case .installing:
            showRunningInstall()
            return .done
        case .preparing:
            return .done
        case .launching:
            await cancelLaunch(game.id, confirmAbort: false)
            return .done
        case .awaitingLaunch:
            return .confirmUnlock
        case .running:
            await stopGame(game.id)
            return .done
        case .ready, .notInstalled:
            return await launchGame(game).map(GameActionOutcome.note) ?? .done
        }
    }

    /// Plays a game from a card. Anything that needs a word with the user opens the game, whose page shows it.
    func play(_ game: LibraryGame) async {
        selectedGameID = game.id
        switch await performMainAction(for: game) {
        case .done: break
        case .confirmUnlock: open(game)
        case let .note(note):
            launchNotesByGameID[game.id] = note
            open(game)
        }
    }

    /// Sets a game's own display mode, or with nil returns it to the default, keeping its other options.
    func setDisplayPolicy(_ policy: DisplayPolicy?, for game: LibraryGame) async -> String? {
        let existing = game.override
        return await saveOverride(
            GameOverride(
                id: existing?.id ?? UUID().uuidString.lowercased(),
                syncID: existing?.syncID ?? UUID().uuidString.lowercased(),
                gameID: game.id,
                preferredBuild: existing?.preferredBuild,
                runnerID: existing?.runnerID,
                displayPolicy: policy,
                launchArgs: existing?.launchArgs ?? [],
                envVars: existing?.envVars ?? [:],
                customSavePaths: existing?.customSavePaths ?? []
            ),
            installationID: nil, customExecutablePath: nil, winePrefixPath: nil
        )
    }

    /// How much of a game's achievements are unlocked, once any is.
    func achievementProgress(for game: LibraryGame) -> Double? {
        guard let summary = achievementSummariesByGameID[game.id], summary.unlockedCount > 0 else { return nil }
        return summary.completionFraction
    }

    func supportsAchievements(_ game: LibraryGame) -> Bool {
        switch game.game.source {
        case .steam: game.game.steamAppID != nil
        case .rom: RetroAchievementsHasher.supports(system: game.game.platformSystem)
        case .standalone: false
        }
    }

    /// Who is signed in, for the sidebar and Settings.
    var accountName: String? {
        isSteamConnected ? (steamAccountName ?? "Steam") : raSession?.username
    }

    /// Whether the account a game's achievements come from is signed in.
    func isAchievementAccountConnected(for game: LibraryGame) -> Bool {
        game.game.source == .steam ? isSteamConnected : raSession != nil
    }

    /// The sidebar's pages in order, which the controller's shoulder buttons step through.
    var sidebarSections: [SidebarSection] {
        [
            .home, .allGames, .recentlyPlayed, .favorites, .steamLibrary, .achievements, .saveVault, .runtimes,
            .systems,
        ] + library.platforms.map { .platform($0.system) }
    }

    var pendingRuntimeUpdateCount: Int {
        runtimeUpdatesByID.values.count(where: \.state.hasUpdate)
    }

    /// Opens a sidebar page, leaving any game that was open. A filter stays with the page it was set on, as the next
    /// one may not offer it.
    func open(_ section: SidebarSection, filter: LibraryFilterMode = .all) {
        openGameID = nil
        if section != selectedSection || filter != .all { filterMode = filter }
        // Another page starts at its top, without the last one's selection. Save Vault starts at that game instead.
        if section != selectedSection, section != .saveVault { selectedGameID = nil }
        selectedSection = section
        if section == .search { isSearchFocusRequested = true }
    }

    /// Returns to the sheet of the install under way, which may be waiting for a code to be scanned.
    func showRunningInstall() {
        if installingGameID != nil { activeInstallSheet = runningInstall }
    }

    func open(_ game: LibraryGame) {
        selectedGameID = game.id
        openGameID = game.id
    }
}

extension LibraryGame {
    /// Where the game's preferred copy comes from, such as "macOS · Steam".
    func sourceLabel(installation: GameInstallation?) -> String {
        let platform = game.platformSystem.displayName
        guard let installation else { return game.source == .steam ? "Steam" : platform }
        switch (installation.buildVariant, installation.installOwner) {
        case (.rom, _): return platform
        case (.macOS, .steam): return "macOS · Steam"
        case (.macOS, .lar): return "macOS · Lar Games"
        case (.macOS, .user): return "macOS App"
        case (.windows, .steam): return "Windows · Steam"
        case (.windows, .lar): return "Windows · Lar Games"
        case (.windows, .user): return "Windows"
        }
    }
}

/// What keeps a runtime from playing a game, and how to fix it from here.
struct RuntimeProblem {
    let title: String
    var installTitle = "Install"
    /// Nil where installing doesn't help, as on a Mac that can't run it.
    var install: (@MainActor () async -> String?)?
}

/// A runtime or core being installed or updated, with the key that cancels it.
struct RuntimeInstall: Identifiable {
    let id: String
    let progress: RuntimeInstallProgress

    /// Such as "Installing 45%".
    var title: String {
        let verb = progress.operation.activeVerb
        return progress.fraction.map { "\(verb) \(Int(($0 * 100).rounded()))%" } ?? "\(verb)…"
    }
}

extension RuntimeInstallProgress {
    var fraction: Double? { fractionCompleted.map { min(max($0, 0), 1) } }
}

extension LaunchPreparationPhase {
    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}

extension GameLaunchPreparation {
    /// Whether any runtime/core installation step is required before launching.
    var hasInstallSteps: Bool {
        steps.contains {
            switch $0.kind {
            case .runtime, .retroArchCore: return true
            case .launch: return false
            }
        }
    }

    /// What its main button does now, for the sheet and a controller's hints; nil while there is nothing to confirm.
    var confirmTitle: String? {
        switch phase {
        case .awaitingConfirmation: hasInstallSteps ? "Install and Play" : "Play"
        case .failed, .cancelled: "Try Again"
        case .completed: "Done"
        case .preparing, .launching: nil
        }
    }

    /// What leaving it does; nil once the game is being started, which can't be taken back.
    var cancelTitle: String? {
        switch phase {
        case .awaitingConfirmation, .preparing: "Cancel"
        case .failed, .cancelled: "Close"
        case .launching, .completed: nil
        }
    }
}

extension AppState {
    /// What the preparation sheet shows. Once the game itself is starting, the launch screen takes over.
    var visibleLaunchPreparation: GameLaunchPreparation? {
        guard presentationSettings.seamlessLaunch else { return activeLaunchPreparation }
        return switch activeLaunchPreparation?.phase {
        case .launching, .completed: nil
        default: activeLaunchPreparation
        }
    }

    /// Presses the main button of the sheet that gets a game ready.
    func confirmLaunchPreparation() {
        switch activeLaunchPreparation?.phase {
        case .awaitingConfirmation: confirmAndStartLaunchPreparation()
        case .failed, .cancelled: retryLaunchPreparation()
        case .completed: cancelLaunchPreparation()
        case .preparing, .launching, nil: break
        }
    }

    /// Runtimes and cores being installed, in a steady order.
    var runtimeInstalls: [RuntimeInstall] {
        activeRuntimeInstalls.sorted { $0.key < $1.key }.map { RuntimeInstall(id: $0.key, progress: $0.value) }
    }

    /// The install of any of these, the first that has one.
    func runtimeInstall(_ ids: String?...) -> RuntimeInstall? {
        ids.lazy.compactMap { id in
            id.flatMap { id in self.activeRuntimeInstalls[id].map { RuntimeInstall(id: id, progress: $0) } }
        }.first
    }

    /// What is being installed for a game, its runtime before its core.
    func runtimeInstall(for runtime: GameRuntimeDetails) -> RuntimeInstall? {
        runtimeInstall(runtime.autoInstallRuntimeID, runtime.coreFilename.map { "retroarch-core:\($0)" })
    }

    /// The version a runtime can be updated to from here.
    func runtimeUpdateVersion(_ id: String?) -> String? {
        guard let id, case let .updateAvailable(version, .some, _, _) = runtimeUpdatesByID[id]?.state else { return nil }
        return version
    }

    /// Storage location stays locked while games are running/launching or downloads/migrations are active.
    var canChangeStorageLocation: Bool {
        !isChangingRuntimeLocation
            && activeRuntimeInstalls.isEmpty
            && activeLaunchPreparation == nil
            && activeSessionsByGameID.isEmpty
            && launchingGameIDs.isEmpty
            && installingGameID == nil
            && !isPerformingSaveVaultOp
    }

    var canChangeRuntimeLocation: Bool {
        canChangeStorageLocation
    }
}

extension AppState {
    func runtimeProblem(_ runtime: GameRuntimeDetails) -> RuntimeProblem? {
        switch runtime.status {
        case .ready:
            guard !runtime.isCoreInstalled, let core = runtime.coreFilename else { return nil }
            return RuntimeProblem(title: "Core Missing", installTitle: "Install Core") { [weak self] in
                guard let self, let system = Self.system(forCore: core) else { return nil }
                return await ensureRetroArchCoreInstalled(for: system, suppressGlobalError: true)
            }
        case .invalidSignature:
            return RuntimeProblem(title: "Verification Failed")
        case .unsupportedHost:
            return RuntimeProblem(title: "Unsupported on This Mac")
        case .missing:
            guard let id = runtime.autoInstallRuntimeID else {
                return RuntimeProblem(title: "\(runtime.runtimeName) Missing")
            }
            return RuntimeProblem(title: "\(runtime.runtimeName) Missing") { [weak self] in
                await self?.installOrUpdateRuntime(id: id, suppressGlobalError: true)
            }
        }
    }

    private static func system(forCore core: String) -> PlatformSystem? {
        PlatformSystem.allCases.first { RetroArchRunner.coreFilename(for: $0) == core }
    }
}

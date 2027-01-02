import AppKit
import LarGamesCore
import SwiftUI

/// Every system in the library with how it stands and what it still needs, then the others the app can play.
struct SystemsOverviewView: View {
    @Bindable var appState: AppState
    @State private var note: String?

    var body: some View {
        let games = appState.library.all
        let owned = Set(appState.library.platforms.map(\.system))
        let others = PlatformSystem.allCases.filter { $0 != .other && !owned.contains($0) }
        LarPage {
            LarStatRow {
                LarStat(
                    title: "Systems", value: "\(owned.count)", caption: "of \(PlatformSystem.allCases.count - 1) supported"
                )
                LarStat(title: "Games", value: "\(games.count)", caption: "\(games.count(where: \.isInstalled)) installed")
                LarStat(
                    title: "Playtime",
                    value: AppState.formatPlaytime(seconds: games.reduce(0) { $0 + $1.combinedPlaytimeSeconds }),
                    caption: "Across all systems"
                )
            }
            if let note {
                LarNotice(.info, note) { Button("Dismiss") { self.note = nil } }
            }
            if !owned.isEmpty {
                VStack(alignment: .leading, spacing: LarSpacing.standard) {
                    LarSectionHeader("Your Systems")
                    grid(minimum: 290) {
                        ForEach(appState.library.platforms) { platform in
                            SystemCard(appState: appState, system: platform.system, note: $note)
                        }
                    }
                }
            }
            if !others.isEmpty {
                VStack(alignment: .leading, spacing: LarSpacing.standard) {
                    LarSectionHeader(
                        owned.isEmpty ? "Supported Systems" : "More Systems",
                        subtitle: "Add a folder of games to start playing on one."
                    ) {
                        Button("Setup Assistant…") { appState.showingSetupAssistant = true }
                    }
                    grid(minimum: 220) {
                        ForEach(others, id: \.self) { system in
                            Button { add(system) } label: {
                                HStack(spacing: LarSpacing.standard) {
                                    LarPlatformTile(system: system, size: 32)
                                    Text(system.displayName).font(.callout.weight(.medium)).larSingleLine()
                                    Spacer(minLength: 0)
                                    Image(systemName: "plus").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(LarCardButtonStyle())
                            .help(system.isEmulated ? "Add a Folder of \(system.displayName) Games…" : "Open Steam")
                        }
                    }
                }
            }
        }
        .toolbar { CouchModeToolbarItem(appState: appState) }
    }

    private func grid(minimum: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: minimum), spacing: LarSpacing.standard, alignment: .top)],
            spacing: LarSpacing.standard, content: content
        )
    }

    private func add(_ system: PlatformSystem) {
        guard system.isEmulated else {
            appState.open(.steamLibrary)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the folder that holds your \(system.displayName) games."
        panel.prompt = "Add Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await appState.addFolder(url: url, kind: .roms, systemHint: system)
            if appState.autoInstallMissingRuntimes {
                await appState.autoInstallMissingDependenciesInBackground(for: [system], includeWindowsSteam: false)
            }
        }
    }
}

/// A system in the library, which opens its games: how many there are, how far along, and what its runtime needs.
private struct SystemCard: View {
    @Bindable var appState: AppState
    let system: PlatformSystem
    @Binding var note: String?

    private enum Readiness {
        case ready
        case installing
        case needs(String, action: String?)
    }

    private var runnerID: RunnerID {
        switch system {
        case .macOS: .nativeMacOS
        case .windows: .windowsProton
        case .psp: .ppsspp
        case .gameCube, .wii: .dolphin
        case .nintendoSwitch: .switchMetal
        default: .retroArch
        }
    }

    private var activeInstall: RuntimeInstall? {
        let core = RetroArchRunner.coreFilename(for: system)
        return appState.runtimeInstall(runnerID.rawValue, core.map { "retroarch-core:\($0)" })
    }

    private var readiness: Readiness {
        let core = RetroArchRunner.coreFilename(for: system)
        if activeInstall != nil {
            return .installing
        }
        switch appState.runtimeSummaries.first(where: { $0.runnerID == runnerID })?.status {
        case .ready:
            if runnerID == .retroArch, let core, !appState.installedRetroArchCores.contains(core) {
                return .needs("Core Missing", action: "Install Core")
            }
            return .ready
        case .unsupportedHost: return .needs("Unsupported on This Mac", action: nil)
        case .invalidSignature: return .needs("Verification Failed", action: "Open Runtimes")
        case .missing, nil:
            switch runnerID {
            case .nativeMacOS: return .ready
            case .windowsProton: return .needs("Runtime Missing", action: "Install Runtime")
            default: return .needs("Emulator Missing", action: "Install Emulator")
            }
        }
    }

    var body: some View {
        let games = appState.library.games(on: system)
        let achievements = games.reduce(into: (unlocked: 0, total: 0)) { sum, game in
            guard let summary = appState.achievementSummariesByGameID[game.id] else { return }
            sum.unlocked += summary.unlockedCount
            sum.total += summary.totalCount
        }
        let playtime = games.reduce(0) { $0 + $1.combinedPlaytimeSeconds }
        let count = games.count == 1 ? "1 game" : "\(games.count) games"
        // The card is a button behind its text, so the one that fixes its runtime can stand in it.
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            Group {
                HStack(spacing: LarSpacing.standard) {
                    LarPlatformTile(system: system, size: 44)
                    VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                        Text(system.displayName).font(.headline).larSingleLine()
                        Text("\(count) · \(games.count(where: \.isInstalled)) installed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: LarSpacing.control) {
                    Label(AppState.formatPlaytime(seconds: playtime), systemImage: "clock")
                    if achievements.total > 0 {
                        Label("\(achievements.unlocked) of \(achievements.total)", systemImage: "trophy")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if let activeInstall {
                RuntimeProgressView(progress: activeInstall.progress) {
                    appState.cancelRuntimeInstall(id: activeInstall.id)
                }
            } else {
                HStack(spacing: LarSpacing.related) {
                    status.fixedSize().allowsHitTesting(false)
                    Spacer(minLength: 0)
                    if case let .needs(_, action?) = readiness {
                        Button(action, action: fix)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(appState.isChangingRuntimeLocation)
                    }
                }
                .frame(height: 24)
            }
        }
        .padding(LarSpacing.control)
        .background {
            Button { appState.open(.platform(system)) } label: {
                Color.clear
            }
            .buttonStyle(LarCardButtonStyle(padding: 0))
            .accessibilityLabel("\(system.displayName), \(count)")
        }
    }

    @ViewBuilder
    private var status: some View {
        switch readiness {
        case .ready: LarTag("Ready to Play", systemImage: "checkmark", tint: LarColor.success)
        case .installing: LarTag(activeInstall?.title ?? "Installing…", systemImage: "arrow.down", tint: LarColor.accent)
        case let .needs(title, _): LarTag(title, systemImage: "exclamationmark", tint: LarColor.warning)
        }
    }

    private func fix() {
        switch appState.runtimeSummaries.first(where: { $0.runnerID == runnerID })?.status {
        case .ready: Task { note = await appState.ensureRetroArchCoreInstalled(for: system) }
        case .invalidSignature: appState.open(.runtimes)
        default: Task { note = await appState.installOrUpdateRuntime(id: runnerID.rawValue) }
        }
    }
}

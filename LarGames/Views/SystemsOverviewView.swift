import AppKit
import LarGamesCore
import SwiftUI

/// Every system in the library with how it stands and which Apple Silicon emulator is chosen, then the other consoles
/// the app supports.
struct SystemsOverviewView: View {
    @Bindable var appState: AppState
    @State private var note: String?
    @State private var choosingEmulatorForSystem: PlatformSystem?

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
                            SystemCard(
                                appState: appState,
                                system: platform.system,
                                note: $note,
                                onChooseEmulator: { choosingEmulatorForSystem = platform.system }
                            )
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
        .sheet(item: $choosingEmulatorForSystem) { system in
            ConsoleEmulatorPickerSheet(appState: appState, system: system) { feedback in
                if let feedback { note = feedback }
            }
        }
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
        }
    }
}

/// A system in the library, which opens its games: how many there are, how far along, and which emulator it uses.
private struct SystemCard: View {
    @Bindable var appState: AppState
    let system: PlatformSystem
    @Binding var note: String?
    let onChooseEmulator: () -> Void

    private enum Readiness {
        case ready
        case installing
        case needs(String, action: String?)
    }

    private var runnerID: RunnerID {
        appState.resolvedRunnerID(for: system)
    }

    private var activeInstall: RuntimeInstall? {
        let core = (runnerID == .retroArch) ? RetroArchRunner.coreFilename(for: system) : nil
        return appState.runtimeInstall(runnerID.rawValue, core.map { "retroarch-core:\($0)" })
    }

    private var readiness: Readiness {
        let core = (runnerID == .retroArch) ? RetroArchRunner.coreFilename(for: system) : nil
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
            default: return .needs("Choose Emulator", action: "Choose Emulator…")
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
        let hasMultipleEmulators = system.isEmulated && appState.emulatorOptions(for: system).count > 1

        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            Group {
                HStack(spacing: LarSpacing.standard) {
                    LarPlatformTile(system: system, size: 44)
                    VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                        Text(system.displayName).font(.headline).larSingleLine()
                        Text(
                            system.isEmulated
                                ? "\(count) · \(runnerID.displayName)"
                                : "\(count) · \(games.count(where: \.isInstalled)) installed"
                        )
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
                    } else if hasMultipleEmulators {
                        Button("Emulators…", action: onChooseEmulator)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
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
        if system.isEmulated {
            switch appState.runtimeSummaries.first(where: { $0.runnerID == runnerID })?.status {
            case .ready:
                Task { note = await appState.ensureRetroArchCoreInstalled(for: system) }
            case .invalidSignature:
                appState.open(.runtimes)
            default:
                onChooseEmulator()
            }
            return
        }
        switch appState.runtimeSummaries.first(where: { $0.runnerID == runnerID })?.status {
        case .invalidSignature: appState.open(.runtimes)
        default: Task { note = await appState.installOrUpdateRuntime(id: runnerID.rawValue) }
        }
    }
}

/// Sheet letting the user compare, pick, and install an Apple Silicon native emulator for a console.
private struct ConsoleEmulatorPickerSheet: View {
    @Bindable var appState: AppState
    let system: PlatformSystem
    let onFeedback: (String?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let options = appState.emulatorOptions(for: system)
        let activeRunner = appState.resolvedRunnerID(for: system)
        LarSheet(
            "\(system.displayName) Emulators",
            subtitle: "Choose an Apple Silicon native emulator. Lar Games downloads and verifies your choice in-app."
        ) {
            LarPlatformTile(system: system, size: 44)
        } content: {
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                LarRowGroup(dividerInset: 52) {
                    ForEach(options) { option in
                        let rid = option.suggestion.runnerID
                        let isSelected = activeRunner == rid
                        let isInstalled = appState.isEmulatorInstalled(rid)
                        let activeProgress = appState.activeRuntimeInstalls[rid.rawValue]
                        let isExternalOnly: Bool = {
                            if case .externalReleasesPage = option.suggestion.upstreamSource { return true }
                            return false
                        }()

                        HStack(alignment: .top, spacing: LarSpacing.standard) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? LarColor.accent : .secondary)
                                .frame(width: 24, height: 24)
                            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                                HStack(spacing: LarSpacing.related) {
                                    Text(option.suggestion.displayName).font(.callout.weight(.semibold))
                                    if option.isRecommended { LarTag("Recommended", tint: LarColor.accent) }
                                    if isInstalled { LarTag("Installed", tint: LarColor.success) }
                                    LarTag(option.suggestion.scopeSummary)
                                }
                                Text(option.note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let activeProgress {
                                    RuntimeProgressView(progress: activeProgress) {
                                        appState.cancelRuntimeInstall(id: rid.rawValue)
                                    }
                                    .padding(.top, LarSpacing.compact)
                                }
                            }
                            Spacer(minLength: LarSpacing.standard)
                            if activeProgress == nil {
                                if isInstalled {
                                    if !isSelected {
                                        Button("Use") {
                                            appState.setPreferredEmulator(rid, for: system)
                                            onFeedback("\(option.suggestion.displayName) set as default for \(system.displayName).")
                                        }
                                        .controlSize(.small)
                                    }
                                } else if isExternalOnly {
                                    Button("Official Releases…") {
                                        appState.setPreferredEmulator(rid, for: system)
                                        NSWorkspace.shared.open(option.suggestion.releasesPageURL)
                                    }
                                    .controlSize(.small)
                                } else {
                                    Button("Install") {
                                        appState.setPreferredEmulator(rid, for: system)
                                        Task {
                                            let msg = await appState.installOrUpdateRuntime(id: rid.rawValue)
                                            onFeedback(msg)
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(LarTheme.brandFill)
                                    .controlSize(.small)
                                    .disabled(appState.isChangingRuntimeLocation)
                                }
                            }
                        }
                    }
                }
                Text("All emulators are optional third-party Apple Silicon native apps and are never installed without your choice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, LarSpacing.spacious)
            .padding(.bottom, LarSpacing.spacious)
        } footer: {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 600)
        .fixedSize(horizontal: false, vertical: true)
    }
}

import AppKit
import LarGamesCore
import SwiftUI

/// Dedicated Systems Overview hub showing every platform in the user's collection (or all supported
/// systems) with hardware silhouettes, game counts, playtime, achievement progress, live runtime
/// readiness, automatic background install buttons, and MacGlantine guidance for Switch 1 & 2.
struct SystemsOverviewView: View {
    @Bindable var appState: AppState
    let onSelectSystem: (PlatformSystem) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showAllSupportedSystems = false
    @State private var statusBanner: String?

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var successTint: Color {
        colorScheme == .dark
            ? Color(red: 0.42, green: 0.88, blue: 0.56)
            : Color(red: 0.06, green: 0.44, blue: 0.18)
    }

    private var warningTint: Color {
        colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0)
    }

    private struct SystemMetrics: Identifiable {
        let system: PlatformSystem
        let games: [LibraryGame]
        let installedCount: Int
        let totalPlaytimeSeconds: Int
        let unlockedAchievements: Int
        let totalAchievements: Int
        let runnerID: RunnerID
        let runtimeStatus: RuntimeStatus

        var id: PlatformSystem { system }
    }

    private var allSystemsMetrics: [SystemMetrics] {
        let grouped = Dictionary(grouping: appState.visibleLibraryGames) { $0.game.platformSystem }
        let baseOrdered: [PlatformSystem] = showAllSupportedSystems
            ? PlatformSystem.allCases.filter { $0 != .other }
            : PlatformSystem.allCases.filter { $0 != .other && !(grouped[$0] ?? []).isEmpty }

        let q = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let orderedSystems = q.isEmpty
            ? baseOrdered
            : baseOrdered.filter { sys in
                sys.displayName.localizedCaseInsensitiveContains(q)
                    || (grouped[sys] ?? []).contains { $0.game.title.localizedCaseInsensitiveContains(q) }
            }

        return orderedSystems.map { sys in
            let list = grouped[sys] ?? []
            let installed = list.filter(\.isInstalled).count
            let playtime = list.reduce(0) { $0 + $1.combinedPlaytimeSeconds }
            var unlocked = 0
            var total = 0
            for g in list {
                if let s = appState.achievementSummariesByGameID[g.id] {
                    unlocked += s.unlockedCount
                    total += s.totalCount
                }
            }
            let runner = Self.runnerID(for: sys)
            let rtStatus = appState.runtimeSummaries.first(where: { $0.runnerID == runner })?.status
                ?? .missing(guidance: "")
            return SystemMetrics(
                system: sys,
                games: list,
                installedCount: installed,
                totalPlaytimeSeconds: playtime,
                unlockedAchievements: unlocked,
                totalAchievements: total,
                runnerID: runner,
                runtimeStatus: rtStatus
            )
        }
    }

    private static func runnerID(for system: PlatformSystem) -> RunnerID {
        switch system {
        case .macOS: return .nativeMacOS
        case .windows: return .windowsProton
        case .psp: return .ppsspp
        case .gameCube, .wii: return .dolphin
        case .nintendoSwitch: return .switchMetal
        default: return .retroArch
        }
    }

    var body: some View {
        let metrics = allSystemsMetrics
        let activeCount = appState.discoveredPlatforms.count
        let visibleGames = appState.visibleLibraryGames
        let totalPlaytime = visibleGames.reduce(0) { $0 + $1.combinedPlaytimeSeconds }
        let readyRuntimes = appState.runtimeSummaries.filter(\.status.isReady).count

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow

                // KPI Overview Strip
                HStack(spacing: 14) {
                    overviewKPI(
                        label: "ACTIVE SYSTEMS",
                        value: "\(activeCount)",
                        caption: "of \(PlatformSystem.allCases.count - 1) supported",
                        icon: "square.grid.3x3.square"
                    )
                    overviewKPI(
                        label: "TOTAL GAMES",
                        value: "\(visibleGames.count)",
                        caption: "\(visibleGames.filter(\.isInstalled).count) installed locally",
                        icon: "gamecontroller.fill"
                    )
                    overviewKPI(
                        label: "TOTAL PLAYTIME",
                        value: totalPlaytime > 0 ? AppState.formatPlaytime(seconds: totalPlaytime) : "0h",
                        caption: "Across all systems",
                        icon: "clock.fill"
                    )
                    overviewKPI(
                        label: "RUNTIMES READY",
                        value: "\(readyRuntimes) / \(max(1, appState.runtimeSummaries.count))",
                        caption: appState.autoInstallMissingRuntimes ? "Auto-install enabled" : "Manual install",
                        icon: "checkmark.shield.fill"
                    )
                }

                if let statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(accent)
                        Text(statusBanner)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Dismiss") { self.statusBanner = nil }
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

                if metrics.isEmpty {
                    emptySystemsState
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 270, maximum: 360), spacing: 16, alignment: .top)],
                        spacing: 16
                    ) {
                        ForEach(metrics) { item in
                            systemCard(item)
                        }
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Systems")
                    .font(.largeTitle.weight(.bold))
                Text("Your Mac, Windows, console, and handheld libraries at a glance.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Scope", selection: $showAllSupportedSystems) {
                Text("My Systems").tag(false)
                Text("All Supported").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 220)

            Button {
                appState.showingSetupAssistant = true
            } label: {
                Label("Setup Assistant…", systemImage: "wand.and.stars")
            }
            .buttonStyle(.bordered)
        }
    }

    private func overviewKPI(label: String, value: String, caption: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title2.weight(.bold).monospacedDigit())
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func systemCard(_ item: SystemMetrics) -> some View {
        let palette = CollectorPalette.swatch(for: item.system.rawValue)
        let coreKey = RetroArchRunner.coreFilename(for: item.system).map { "retroarch-core:\($0)" }
        let isInstalling = appState.activeRuntimeInstalls[item.runnerID.rawValue] != nil
            || (coreKey.map { appState.activeRuntimeInstalls[$0] != nil } ?? false)
        let hasAchievements = item.totalAchievements > 0

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [palette.top.opacity(0.90), palette.bottom.opacity(0.95)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)
                    PlatformGlyphView(system: item.system, size: 26, color: .white.opacity(0.92))
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.system.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(item.games.isEmpty
                         ? "No games added yet"
                         : "\(item.games.count) game\(item.games.count == 1 ? "" : "s") · \(item.installedCount) installed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 4)

                runtimePill(for: item, isInstalling: isInstalling)
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PLAYTIME")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                    Text(item.totalPlaytimeSeconds > 0 ? AppState.formatPlaytime(seconds: item.totalPlaytimeSeconds) : "—")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                }

                if hasAchievements {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ACHIEVEMENTS")
                            .font(.system(size: 9.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.secondary)
                        let pct = Int((Double(item.unlockedAchievements) / Double(item.totalAchievements) * 100).rounded())
                        Text("\(item.unlockedAchievements)/\(item.totalAchievements) (\(pct)%)")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }

                Spacer()
            }

            if hasAchievements {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(accent)
                            .frame(width: max(4, geo.size.width * CGFloat(Double(item.unlockedAchievements) / Double(item.totalAchievements))))
                    }
                }
                .frame(height: 4)
            }

            HStack(spacing: 8) {
                if !item.games.isEmpty {
                    Button("Open Library") {
                        onSelectSystem(item.system)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .controlSize(.small)
                } else if item.system.isEmulated {
                    Button("Add ROMs…") {
                        pickROMFolder(for: item.system)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if item.system == .windows || item.system == .macOS {
                    Button("Open Steam Library") {
                        appState.selectedSection = .steamLibrary
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                if !isInstalling {
                    let missingCore = isRetroArchCoreMissing(for: item)
                    if !item.runtimeStatus.isReady {
                        if item.system == .nintendoSwitch {
                            Button("Download MacGlantine…") {
                                NSWorkspace.shared.open(RuntimeUpdateService.macGlantineReleasesURL)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else if item.runnerID == .windowsProton {
                            if case .unsupportedHost = item.runtimeStatus {
                                EmptyView()
                            } else {
                                Button("Download Protium…") {
                                    NSWorkspace.shared.open(RuntimeUpdateService.protiumReleasesURL)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        } else if item.runnerID != .nativeMacOS {
                            Button("Install Runtime") {
                                Task {
                                    statusBanner = await appState.installOrUpdateRuntime(id: item.runnerID.rawValue)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    } else if missingCore {
                        Button("Install Core") {
                            Task {
                                statusBanner = await appState.ensureRetroArchCoreInstalled(for: item.system)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(16)
        .background(cardBackground)
        .overlay(cardBorder)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            if !item.games.isEmpty {
                onSelectSystem(item.system)
            }
        }
    }

    private func isRetroArchCoreMissing(for item: SystemMetrics) -> Bool {
        guard item.runnerID == .retroArch,
              item.runtimeStatus.isReady,
              let requiredCore = RetroArchRunner.coreFilename(for: item.system) else {
            return false
        }
        return !appState.installedRetroArchCores.contains(requiredCore)
    }

    @ViewBuilder
    private func runtimePill(for item: SystemMetrics, isInstalling: Bool) -> some View {
        if isInstalling {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Installing")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.20 : 0.12)))
        } else if item.runtimeStatus.isReady && isRetroArchCoreMissing(for: item) {
            Text("Core Missing")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(warningTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(warningTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
        } else if item.runtimeStatus.isReady {
            Text("Ready")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(successTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(successTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
        } else if case .unsupportedHost = item.runtimeStatus {
            Text("Unsupported on This Mac")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(warningTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(warningTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
        } else if case .invalidSignature = item.runtimeStatus {
            Text("Verification Failed")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(warningTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(warningTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
        } else if item.system == .nintendoSwitch {
            Text("Install Separately")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(warningTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(warningTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
        } else {
            Text("Setup Needed")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(warningTint)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(warningTint.opacity(colorScheme == .dark ? 0.18 : 0.11)))
        }
    }

    private var emptySystemsState: some View {
        let isSearching = !appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(spacing: 14) {
            Image(systemName: isSearching ? "magnifyingglass" : "square.grid.3x3.square")
                .font(.system(size: 40))
                .foregroundStyle(.secondary.opacity(0.6))
            Text(isSearching ? "No Matching Systems" : "No Systems Yet")
                .font(.title3.weight(.semibold))
            Text(
                isSearching
                    ? "Try a different search or clear your search term."
                    : "Open the Setup Assistant to choose the platforms you play and add your libraries."
            )
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 10) {
                if isSearching {
                    Button("Clear Search") {
                        appState.searchText = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                } else {
                    Button("Open Setup Assistant…") {
                        appState.showingSetupAssistant = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)

                    Button("Show All Supported Systems") {
                        showAllSupportedSystems = true
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
    }

    private func pickROMFolder(for system: PlatformSystem) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add \(system.displayName) Folder"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await appState.addFolder(url: url, kind: .roms, systemHint: system)
                if appState.autoInstallMissingRuntimes {
                    await appState.autoInstallMissingDependenciesInBackground(for: [system], includeWindowsSteam: false)
                }
            }
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }
}

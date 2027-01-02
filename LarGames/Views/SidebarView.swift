import LarGamesCore
import SwiftUI

/// The window's sidebar, as Lar Music and Lar Video have it: what the library holds, then what looks after it, with
/// the account and Settings at its foot.
struct SidebarView: View {
    @Bindable var appState: AppState
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @FocusState.Binding var focus: WindowFocus?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("works.lar.games.sidebarShowsSystems") private var showsSystems = true

    private var selection: Binding<SidebarSection?> {
        Binding {
            appState.selectedSection
        } set: { section in
            if let section { appState.open(section) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            List(selection: selection) {
                Section {
                    row(.search)
                    row(.home)
                }
                Section {
                    row(.allGames)
                    row(.recentlyPlayed)
                    row(.favorites)
                    row(.steamLibrary)
                    row(.achievements)
                } header: {
                    Text("Library").larSidebarHeader()
                }
                Section {
                    row(.saveVault)
                    row(.runtimes, count: appState.pendingRuntimeUpdateCount)
                } header: {
                    Text("Manage").larSidebarHeader()
                }
                // Last, as it's as long as the library has systems.
                Section(isExpanded: $showsSystems) {
                    row(.systems)
                    ForEach(appState.library.platforms) { platform in
                        row(.platform(platform.system), count: platform.count)
                    }
                } header: {
                    Text("Systems").larSidebarHeader()
                }
            }
            .larSidebarList()
            .focused($focus, equals: .sidebar)

            SidebarActivity(appState: appState)
            SidebarAccountRow(appState: appState)
        }
        .environment(\.colorScheme, appState.openGameID == nil ? colorScheme : .dark)
        .larSidebarPane(isCollapsed: columnVisibility == .detailOnly, isDark: appState.openGameID != nil)
        .toolbar {
            if columnVisibility != .detailOnly, !appState.isCouchModeActive {
                ToolbarSpacer(.flexible)
                ToolbarItem { LarSidebarToggle(visibility: $columnVisibility) }
                    .sharedBackgroundVisibility(.hidden)
            }
        }
        // The pane has its own toggle while open; collapsed, the system's sits beside the traffic lights.
        .toolbar(removing: columnVisibility == .detailOnly && !appState.isCouchModeActive ? nil : .sidebarToggle)
        .navigationSplitViewColumnWidth(
            min: LarMetrics.sidebarMinimumWidth, ideal: LarMetrics.sidebarIdealWidth, max: LarMetrics.sidebarMaximumWidth
        )
    }

    private func row(_ section: SidebarSection, count: Int = 0) -> some View {
        let isSelected = section == appState.selectedSection
        return HStack(spacing: LarSpacing.related) {
            Label {
                Text(section.title)
            } icon: {
                if case let .platform(system) = section {
                    PlatformGlyphView(system: system, size: 16)
                } else {
                    Image(systemName: section.systemImage)
                }
            }
            Spacer(minLength: 0)
            if count > 0 {
                Text(count, format: .number).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
        .larSidebarRow(isSelected: isSelected)
        .tag(section)
        // Clicking the selected page returns to it from a game, as its selection doesn't change.
        .simultaneousGesture(TapGesture().onEnded { if isSelected { appState.open(section) } })
    }
}

/// What the app is doing in the background, above the account.
private struct SidebarActivity: View {
    @Bindable var appState: AppState
    @State private var showingRuntimeInstalls = false

    private struct Activity {
        let title: String
        var fraction: Double?
        /// Shows more of it, where there is more to show.
        var open: (() -> Void)?
    }

    private var runtimeInstallsSummary: (title: String, fraction: Double?)? {
        let installs = appState.runtimeInstalls
        guard !installs.isEmpty else { return nil }
        if installs.count == 1, let only = installs.first {
            let pct = only.progress.fraction.map { " · \(Int(($0 * 100).rounded()))%" } ?? ""
            return ("\(only.progress.displayName)\(pct)", only.progress.fraction)
        }
        let fractions = installs.compactMap(\.progress.fraction)
        let avg = fractions.isEmpty ? nil : fractions.reduce(0, +) / Double(fractions.count)
        let pct = avg.map { " · \(Int(($0 * 100).rounded()))%" } ?? ""
        return ("\(installs.count) Downloads\(pct)", avg)
    }

    private var otherActivity: Activity? {
        if let id = appState.installingGameID, let game = appState.game(id: id) {
            return Activity(
                title: "Installing \(game.game.title)", fraction: appState.installProgressFractionByGameID[id],
                open: appState.showRunningInstall
            )
        }
        if appState.isScanning { return Activity(title: "Scanning library") }
        if let text = appState.backgroundArtworkProgressText { return Activity(title: text) }
        if appState.isSyncingAchievements {
            return Activity(title: "Syncing achievements") { appState.open(.achievements) }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            if let summary = runtimeInstallsSummary {
                Button {
                    showingRuntimeInstalls.toggle()
                } label: {
                    row(Activity(title: summary.title, fraction: summary.fraction))
                }
                .buttonStyle(.plain)
                .help("Show active runtime downloads")
                .popover(isPresented: $showingRuntimeInstalls, arrowEdge: .trailing) {
                    RuntimeInstallsPopover(appState: appState) {
                        showingRuntimeInstalls = false
                        appState.open(.runtimes)
                    }
                }
            }
            if let activity = otherActivity {
                if let open = activity.open {
                    Button(action: open) { row(activity) }.buttonStyle(.plain)
                } else {
                    row(activity).accessibilityElement(children: .combine)
                }
            }
        }
        .onChange(of: appState.activeRuntimeInstalls.isEmpty) { _, isEmpty in
            if isEmpty { showingRuntimeInstalls = false }
        }
    }

    private func row(_ activity: Activity) -> some View {
        VStack(alignment: .leading, spacing: LarSpacing.related) {
            Text(activity.title).font(.caption).monospacedDigit().foregroundStyle(.secondary).larSingleLine()
            if let fraction = activity.fraction {
                LarProgressBar(value: fraction, height: 4)
            } else {
                ProgressView().progressViewStyle(.linear).controlSize(.small)
            }
        }
        .padding(.horizontal, LarSpacing.control)
        .padding(.vertical, LarSpacing.related)
        .contentShape(.rect)
    }
}

/// The signed-in account at the sidebar's foot, opening Settings.
private struct SidebarAccountRow: View {
    @Bindable var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let name = appState.accountName
        Button {
            openWindow(id: "settings")
        } label: {
            HStack(spacing: LarSpacing.standard) {
                LarAccountAvatar(name: name)
                Text(verbatim: name ?? "Settings").font(.headline).larSingleLine()
                Spacer(minLength: 0)
                Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
            .padding(.horizontal, LarSpacing.control)
            .padding(.vertical, LarSpacing.standard)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Account and Settings")
        .accessibilityValue(name ?? "Not signed in")
        .help("Account and Settings (⌘,)")
    }
}

/// The account's initial on the brand's color.
struct LarAccountAvatar: View {
    let name: String?
    var size: CGFloat = 28

    var body: some View {
        Group {
            if let initial = name?.first {
                Text(String(initial).uppercased()).font(.callout.weight(.semibold))
            } else {
                Image(systemName: "person.fill").font(.callout)
            }
        }
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(LarTheme.brandFill.gradient, in: .circle)
        .accessibilityHidden(true)
    }
}

import LarGamesCore
import SwiftUI

struct MainWindowView: View {
    @Bindable var appState: AppState
    @Bindable var gamepad: GamepadNavigator

    @State private var detailGameID: String?

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailContent
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: $appState.searchText, placement: .toolbar, prompt: "Search games or systems")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !gamepad.connectedControllerNames.isEmpty {
                    Label(gamepad.connectedControllerNames.first ?? "Controller", systemImage: "gamecontroller.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button {
                    appState.gridAspectMode = appState.gridAspectMode == .uniformPoster ? .nativeBoxShape : .uniformPoster
                } label: {
                    Image(systemName: appState.gridAspectMode == .uniformPoster ? "rectangle.grid.2x2" : "rectangle.3.group")
                }
                .help("Toggle Uniform 2:3 Posters / Native Box Shapes")

                Button {
                    Task { await appState.scanLibrary() }
                } label: {
                    if appState.isScanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(appState.isScanning)
                .help("Rescan Library")
            }
        }
        .task {
            gamepad.onCommand = { command in
                handleGamepadCommand(command)
            }
            await appState.bootstrap()
        }
    }

    private var sidebar: some View {
        List(selection: Binding(
            get: { appState.selectedSection },
            set: { newValue in
                if let newValue {
                    appState.selectedSection = newValue
                    detailGameID = nil
                }
            }
        )) {
            Section {
                LarLockupView(fontSize: 17)
                    .padding(.vertical, 6)
            }
            .listRowSeparator(.hidden)

            Section("Library") {
                sidebarRow(.allGames, count: appState.games.count)
                sidebarRow(.recentlyPlayed, count: appState.games.filter { $0.lastPlayedAt != nil }.count)
                sidebarRow(.favorites, count: appState.games.filter { $0.game.isFavorite }.count)
            }

            if !appState.discoveredPlatforms.isEmpty {
                Section("Platforms") {
                    ForEach(appState.discoveredPlatforms, id: \.system) { entry in
                        sidebarRow(.platform(entry.system), count: entry.count)
                    }
                }
            }

            Section("System") {
                sidebarRow(.achievements, count: nil)
                sidebarRow(.saveVault, count: nil)
                sidebarRow(.runtimes, count: nil)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 280)
    }

    private func sidebarRow(_ section: SidebarSection, count: Int?) -> some View {
        HStack {
            Label(section.title, systemImage: section.systemImage)
            Spacer()
            if let count, count > 0 {
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(section)
    }

    @ViewBuilder
    private var detailContent: some View {
        if let detailGameID, let game = appState.games.first(where: { $0.id == detailGameID }) {
            GameDetailView(appState: appState, libraryGame: game) {
                self.detailGameID = nil
            }
        } else {
            switch appState.selectedSection {
            case .allGames, .recentlyPlayed, .favorites, .platform:
                LibraryGridView(appState: appState) { selected in
                    detailGameID = selected.id
                }
            case .achievements:
                ContentUnavailableView(
                    "Unified Achievements",
                    systemImage: "trophy",
                    description: Text("Steam Achievements and RetroAchievements (including Hardcore mode) connect here in PR 5.")
                )
            case .saveVault:
                ContentUnavailableView(
                    "Unified Save Vault",
                    systemImage: "externaldrive.badge.checkmark",
                    description: Text("Automatic hash-diff snapshots and safe journaled restore connect here in PR 5.")
                )
            case .runtimes:
                ContentUnavailableView(
                    "Runtimes & Updates",
                    systemImage: "shippingbox",
                    description: Text("Managed ARM64 Proton/FEX, RetroArch cores, PPSSPP, Dolphin, and dependency update checks connect here in PR 4.")
                )
            }
        }
    }

    private func handleGamepadCommand(_ command: GamepadCommand) {
        let visible = appState.filteredGames
        switch command {
        case .moveRight, .moveDown:
            guard detailGameID == nil, !visible.isEmpty else { return }
            if let current = appState.selectedGameID,
               let idx = visible.firstIndex(where: { $0.id == current }) {
                appState.selectedGameID = visible[(idx + 1) % visible.count].id
            } else {
                appState.selectedGameID = visible.first?.id
            }
        case .moveLeft, .moveUp:
            guard detailGameID == nil, !visible.isEmpty else { return }
            if let current = appState.selectedGameID,
               let idx = visible.firstIndex(where: { $0.id == current }) {
                appState.selectedGameID = visible[(idx - 1 + visible.count) % visible.count].id
            } else {
                appState.selectedGameID = visible.last?.id
            }
        case .confirm:
            if detailGameID == nil, let selected = appState.selectedGame {
                detailGameID = selected.id
            }
        case .back:
            detailGameID = nil
        case .nextSection:
            cycleSection(delta: 1)
        case .previousSection:
            cycleSection(delta: -1)
        case .toggleCouchMode:
            appState.isCouchModeActive.toggle()
        }
    }

    private func cycleSection(delta: Int) {
        var sections: [SidebarSection] = [.allGames, .recentlyPlayed, .favorites]
        sections.append(contentsOf: appState.discoveredPlatforms.map { .platform($0.system) })
        sections.append(contentsOf: [.achievements, .saveVault, .runtimes])
        guard let idx = sections.firstIndex(of: appState.selectedSection) else { return }
        let next = (idx + delta + sections.count) % sections.count
        appState.selectedSection = sections[next]
        detailGameID = nil
    }
}

import LarGamesCore
import SwiftUI

@main
struct LarGamesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()
    @State private var gamepad = GamepadNavigator()

    var body: some Scene {
        Window("Lar Games", id: "main") {
            MainWindowView(appState: appState, gamepad: gamepad)
                .frame(minWidth: 880, minHeight: 580)
                .onAppear {
                    appDelegate.onBeforeTerminate = { [appState] in
                        await appState.flushSessionTimestampsForTermination()
                    }
                }
        }
        .defaultSize(width: 1240, height: 800)
        .commands { LarGamesCommands(appState: appState, appDelegate: appDelegate) }

        // A window of its own, as the system's Settings scene keeps its sidebar narrow and flush.
        Window("Settings", id: "settings") {
            SettingsView(appState: appState, appDelegate: appDelegate)
        }
        .defaultSize(width: 780, height: 560)
        .restorationBehavior(.disabled)
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
    }
}

private struct LarGamesCommands: Commands {
    let appState: AppState
    let appDelegate: AppDelegate
    @FocusedValue(\.isMainWindow) private var isMainWindow

    /// The pages are the main window's, and under Couch Mode they're out of sight.
    private var canNavigate: Bool { isMainWindow == true && !appState.isCouchModeActive }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) { SettingsCommand() }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                appDelegate.checkForUpdates()
            }
        }
        CommandGroup(before: .toolbar) {
            Button("Rescan Library", systemImage: "arrow.clockwise") {
                Task { await appState.scanLibrary() }
            }
            .keyboardShortcut("r")
            .disabled(appState.isScanning)
            Button(appState.isCouchModeActive ? "Exit Couch Mode" : "Enter Couch Mode", systemImage: "tv") {
                withAnimation(LarMotion.panel) { appState.isCouchModeActive.toggle() }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(isMainWindow != true)
            Divider()
        }
        CommandGroup(before: .textEditing) {
            Button("Find…", systemImage: "magnifyingglass") {
                appState.open(.search)
            }
            .keyboardShortcut("f")
            .disabled(!canNavigate)
        }
        CommandMenu("Navigate") {
            let sections: [SidebarSection] = [
                .home, .allGames, .recentlyPlayed, .favorites, .steamLibrary, .achievements, .saveVault, .runtimes,
                .systems,
            ]
            ForEach(Array(sections.enumerated()), id: \.element) { index, section in
                Button(section.title, systemImage: section.systemImage) { appState.open(section) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            .disabled(!canNavigate)
            Divider()
            Button("Back", systemImage: "chevron.backward") { appState.openGameID = nil }
                .keyboardShortcut("[")
                .disabled(!canNavigate || appState.openGameID == nil)
        }
        CommandGroup(replacing: .help) {
            SetupAssistantCommand(appState: appState)
        }
    }
}

private struct SetupAssistantCommand: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Setup Assistant…") {
            openWindow(id: "main")
            appState.showingSetupAssistant = true
        }
    }
}

private struct SettingsCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Settings…", systemImage: "gear") { openWindow(id: "settings") }
            .keyboardShortcut(",")
    }
}

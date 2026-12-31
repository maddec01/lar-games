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
                .frame(minWidth: 880, minHeight: 560)
                .onAppear {
                    appDelegate.onBeforeTerminate = { [appState] in
                        await appState.flushSessionTimestampsForTermination()
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    appDelegate.checkForUpdates()
                }
            }
            CommandGroup(after: .toolbar) {
                Button("Rescan Library") {
                    Task { await appState.scanLibrary() }
                }
                .keyboardShortcut("r", modifiers: .command)

                Button(appState.isCouchModeActive ? "Exit Couch Mode" : "Enter Couch Mode") {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        appState.isCouchModeActive.toggle()
                    }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(appState: appState, appDelegate: appDelegate)
        }
    }
}

import LarGamesCore
import SwiftUI

@main
struct LarGamesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()
    @State private var gamepad = GamepadNavigator()

    var body: some Scene {
        WindowGroup("Lar Games") {
            MainWindowView(appState: appState, gamepad: gamepad)
                .frame(minWidth: 880, minHeight: 560)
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
            }
        }

        Settings {
            SettingsView(appState: appState, appDelegate: appDelegate)
        }
    }
}

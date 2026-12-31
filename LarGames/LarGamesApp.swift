import LarGamesCore
import SwiftUI

@main
struct LarGamesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Lar Games") {
            FoundationPlaceholderView()
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    appDelegate.checkForUpdates()
                }
            }
        }
    }
}

private struct FoundationPlaceholderView: View {
    private let capabilities = HostCapabilities.current

    var body: some View {
        VStack(spacing: 16) {
            LarLockupView(fontSize: 32)
            Text("All your games, native on Mac.")
                .font(.title3)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Label(
                    capabilities.supportsNativeAndEmulators ? "Native & Emulators Ready" : "Requires Apple silicon macOS 15+",
                    systemImage: capabilities.supportsNativeAndEmulators ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(capabilities.supportsNativeAndEmulators ? .green : .orange)
                Label(
                    capabilities.supportsWindowsARM64Runtime ? "ARM64 Windows Runtime Ready" : "Windows Runtime requires macOS 27+",
                    systemImage: capabilities.supportsWindowsARM64Runtime ? "checkmark.circle.fill" : "info.circle"
                )
                .foregroundStyle(capabilities.supportsWindowsARM64Runtime ? .green : .secondary)
            }
            .font(.callout)
            .padding(.top, 4)
        }
        .frame(minWidth: 720, minHeight: 480)
        .padding(32)
    }
}

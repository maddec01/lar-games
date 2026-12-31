import LarGamesCore
import SwiftUI

struct InstallSheetContext: Identifiable {
    let id = UUID()
    let game: LibraryGame
    let availableBuilds: [BuildVariant]
    let defaultBuild: BuildVariant
    let isOfflineOrUnknown: Bool
}

/// Native macOS Steam installation sheet supporting:
/// - Explicit macOS vs. Windows build selection (including when offline/unknown)
/// - Full monospaced scrolling terminal / ASCII QR code view for interactive `DepotDownloader -qr` sign-in
/// - Real task cancellation terminating any active `DepotDownloader` child process
struct InstallProgressSheet: View {
    @Bindable var appState: AppState
    let context: InstallSheetContext
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedBuild: BuildVariant

    init(
        appState: AppState,
        context: InstallSheetContext,
        onDismiss: @escaping () -> Void
    ) {
        self.appState = appState
        self.context = context
        self.onDismiss = onDismiss
        _selectedBuild = State(initialValue: context.defaultBuild)
    }

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var isInstalling: Bool {
        appState.installingGameID == context.game.id
    }

    private var logLines: [String] {
        appState.installTerminalLines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Install \(context.game.game.title)")
                    .font(.title3.weight(.semibold))
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                if !isInstalling && logLines.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Build Variant")
                            .font(.subheadline.weight(.semibold))
                        Picker("Build Variant", selection: $selectedBuild) {
                            Text("macOS Native (via Steam)").tag(BuildVariant.macOS)
                            Text("Windows ARM64 Depot (DepotDownloader)").tag(BuildVariant.windows)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        if selectedBuild == .windows && !appState.depotDownloaderStatus.isReady {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0))
                                    .padding(.top, 2)
                                Text("DepotDownloader is not installed yet. Install it via Homebrew (`brew install depotdownloader`), then click Refresh Status in Runtimes & Updates to enable direct Windows Steam downloads.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.orange.opacity(colorScheme == .dark ? 0.14 : 0.09))
                            )
                        } else if selectedBuild == .windows {
                            Text("DepotDownloader uses QR / Steam Guard login inside an isolated 0700 session directory and never passes passwords in command arguments.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Opens Steam's official installer (`steam://install/\(context.game.game.steamAppID ?? 0)`) without modifying Steam configuration.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let statusText = appState.installProgressByGameID[context.game.id] {
                    HStack(spacing: 8) {
                        if isInstalling {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(accent)
                        }
                        Text(statusText)
                            .font(.callout.weight(.medium))
                            .lineLimit(2)
                        Spacer()
                    }
                }

                if !logLines.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Installer Output & QR Sign-In")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ScrollViewReader { proxy in
                            ScrollView([.vertical, .horizontal]) {
                                Text(logLines.joined(separator: "\n"))
                                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                                    .lineSpacing(0)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .id("bottom")
                            }
                            .frame(minHeight: 260, maxHeight: 340)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                            .onChange(of: logLines.count) { _, _ in
                                proxy.scrollTo("bottom", anchor: .bottom)
                            }
                        }
                    }
                }
            }
            .padding(20)

            Spacer(minLength: 0)
            Divider()

            HStack {
                if isInstalling {
                    Button("Cancel Install", role: .destructive) {
                        appState.cancelActiveInstall()
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                Button(isInstalling ? "Close" : "Cancel") {
                    if isInstalling {
                        appState.cancelActiveInstall()
                    }
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                if !isInstalling {
                    Button(selectedBuild == .macOS ? "Install via Steam" : "Start Download") {
                        appState.startInstall(for: context.game, buildVariant: selectedBuild)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selectedBuild == .windows && !appState.depotDownloaderStatus.isReady)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 620, height: logLines.isEmpty ? 340 : 540)
    }

    private var headerSubtitle: String {
        if context.isOfflineOrUnknown {
            return "Could not query Valve Store platform metadata. Choose whether to install the macOS or Windows build."
        }
        let buildsText = context.availableBuilds.map { $0 == .macOS ? "macOS" : "Windows" }.joined(separator: " & ")
        return buildsText.isEmpty
            ? "Choose the build variant to install for this Steam title."
            : "Available builds: \(buildsText)."
    }
}

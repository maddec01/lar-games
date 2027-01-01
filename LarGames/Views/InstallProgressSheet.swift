import AppKit
import CoreGraphics
import LarGamesCore
import SwiftUI

struct InstallSheetContext: Identifiable {
    let id = UUID()
    let game: LibraryGame
    let availableBuilds: [BuildVariant]
    let defaultBuild: BuildVariant
    let isOfflineOrUnknown: Bool
}

/// Renders a parsed `DepotQRParser.QRMatrix` into a crisp, pixel-perfect, dark-on-white `NSImage`
/// with a 4-module white quiet zone so ANY QR version (21×21 through 37×37+) is 100% scannable
/// by iPhone Camera and Apple Vision in both Light and Dark mode.
enum QRMatrixImageRenderer {
    static func render(matrix: DepotQRParser.QRMatrix, pixelsPerModule: Int = 8, quietZoneModules: Int = 4) -> NSImage? {
        let totalW = (matrix.width + quietZoneModules * 2) * pixelsPerModule
        let totalH = (matrix.height + quietZoneModules * 2) * pixelsPerModule
        guard totalW > 0, totalH > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: totalW,
            height: totalH,
            bitsPerComponent: 8,
            bytesPerRow: totalW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Pure white background & quiet zone (required for reliable scanning even in Dark mode!).
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

        // Pure black modules (`CGContext` origin is bottom-left, so flip Y).
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        for row in 0..<matrix.height {
            let flippedRow = (matrix.height - 1 - row) + quietZoneModules
            let y = flippedRow * pixelsPerModule
            let line = matrix.modules[row]
            for col in 0..<min(matrix.width, line.count) where line[col] {
                let x = (col + quietZoneModules) * pixelsPerModule
                ctx.fill(CGRect(x: x, y: y, width: pixelsPerModule, height: pixelsPerModule))
            }
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: totalW, height: totalH))
    }
}

/// Native macOS Steam installation sheet supporting:
/// - Explicit macOS vs. Windows build selection (including when offline/unknown)
/// - Crisp rendered dark-on-white QR code image extracted from `DepotDownloader -qr` output (never clipped!)
/// - Scrollable monospaced status log and real `Cancel Install` task cancellation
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

    private var didSucceed: Bool {
        if case .succeeded = appState.activeInstallPhase { return true }
        return false
    }

    private var didFail: Bool {
        if case .failed = appState.activeInstallPhase { return true }
        return false
    }

    private var logLines: [String] {
        appState.installTerminalLines
    }

    private var statusMessage: String? {
        if isInstalling {
            return appState.installProgressByGameID[context.game.id]
        }
        switch appState.activeInstallPhase {
        case let .succeeded(msg), let .failed(msg):
            return msg
        case .cancelled:
            return "Installation cancelled."
        case .idle, .running:
            return nil
        }
    }

    private var renderedQRImage: NSImage? {
        // Show the QR sign-in card ONLY while actively installing AND still awaiting QR confirmation
        // (never after cancel, failure, success, or once post-auth depot downloading has begun).
        guard isInstalling,
              DepotQRParser.isAwaitingQRSignIn(lines: logLines),
              let matrix = DepotQRParser.extractQRMatrix(from: logLines) else {
            return nil
        }
        return QRMatrixImageRenderer.render(matrix: matrix)
    }

    private var nonQRLogLines: [String] {
        logLines.compactMap { rawLine in
            let cleaned = DepotQRParser.strippingANSI(rawLine)
            let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            return DepotQRParser.isQRLine(cleaned) ? nil : cleaned
        }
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
                if !isInstalling && !didSucceed {
                    let knownBuilds = context.availableBuilds.isEmpty ? context.game.game.supportedBuilds : context.availableBuilds
                    let macAvailable = knownBuilds.isEmpty || knownBuilds.contains(.macOS)
                    let windowsAvailable = knownBuilds.isEmpty || knownBuilds.contains(.windows)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Build Variant")
                            .font(.subheadline.weight(.semibold))
                        if macAvailable && windowsAvailable {
                            Picker("Build Variant", selection: $selectedBuild) {
                                Text("macOS Native (via Steam)").tag(BuildVariant.macOS)
                                Text("Windows ARM64 Depot (DepotDownloader)").tag(BuildVariant.windows)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: macAvailable ? "desktopcomputer" : "bolt.shield")
                                    .foregroundStyle(accent)
                                Text(macAvailable
                                     ? "macOS Native build only (via Steam)"
                                     : "Windows ARM64 Depot only (no native macOS build available on Steam)")
                                    .font(.callout.weight(.medium))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.05))
                            )
                        }

                        if selectedBuild == .windows && !appState.depotDownloaderStatus.isReady {
                            let isInstallingDepot = appState.activeRuntimeInstalls["depotdownloader-arm64"] != nil
                            HStack(alignment: .center, spacing: 10) {
                                if isInstallingDepot {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .foregroundStyle(accent)
                                }
                                Text(isInstallingDepot
                                     ? (appState.activeRuntimeInstalls["depotdownloader-arm64"]?.message ?? "Installing DepotDownloader…")
                                     : "DepotDownloader is needed for Windows Steam downloads. Lar Games can install it automatically in one click.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if !isInstallingDepot {
                                    Button("Install Now") {
                                        Task { _ = await appState.installOrUpdateRuntime(id: "depotdownloader-arm64") }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(LarTheme.brandFill)
                                    .controlSize(.small)
                                }
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.09))
                            )
                        } else if selectedBuild == .windows {
                            Text("DepotDownloader uses QR / Steam Guard sign-in inside an isolated 0700 session directory and never passes passwords in command arguments.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Opens Steam's official installer (`steam://install/\(context.game.game.steamAppID ?? 0)`) without modifying Steam configuration.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let statusMessage {
                    HStack(spacing: 8) {
                        if isInstalling {
                            ProgressView()
                                .controlSize(.small)
                        } else if didSucceed {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(colorScheme == .dark ? Color(red: 0.42, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.44, blue: 0.18))
                        } else if didFail {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(colorScheme == .dark ? Color(red: 1.0, green: 0.42, blue: 0.42) : Color(red: 0.78, green: 0.12, blue: 0.12))
                        } else {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(accent)
                        }
                        Text(statusMessage)
                            .font(.callout.weight(.medium))
                            .lineLimit(2)
                        Spacer()
                    }
                }

                if let qrImage = renderedQRImage {
                    HStack(alignment: .center, spacing: 18) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(1, contentMode: .fit)
                            .frame(width: 220, height: 220)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.10), radius: 6, y: 2)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Sign In with Steam Mobile App")
                                .font(.headline)
                            Text("Open the Steam app on your phone, tap the Steam Guard QR scanner, and scan this code to authorize the Windows depot download.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Session credentials stay isolated in a 0700 app-private directory.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }

                if !nonQRLogLines.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Installer Log")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ScrollViewReader { proxy in
                            ScrollView {
                                Text(nonQRLogLines.joined(separator: "\n"))
                                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .id("bottom")
                            }
                            .frame(minHeight: renderedQRImage == nil ? 120 : 88, maxHeight: renderedQRImage == nil ? 180 : 112)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                            .onChange(of: nonQRLogLines.count) { _, _ in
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
                Spacer()
                if isInstalling {
                    // Explicit single destructive cancel action while installing (no ambiguous "Close" that silently cancels!).
                    Button("Cancel Install", role: .destructive) {
                        appState.cancelActiveInstall()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                } else if didSucceed {
                    Button("Done") {
                        onDismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Close") {
                        onDismiss()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button(selectedBuild == .macOS ? "Install via Steam" : (logLines.isEmpty ? "Start Download" : "Retry Download")) {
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
        .frame(width: 620, height: sheetHeight)
    }

    private var sheetHeight: CGFloat {
        if renderedQRImage != nil { return 568 }
        if !nonQRLogLines.isEmpty {
            return (!isInstalling && !didSucceed) ? 520 : 440
        }
        return 360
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

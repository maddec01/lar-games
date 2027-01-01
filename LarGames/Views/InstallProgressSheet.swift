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
    @State private var showTechnicalLog = false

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

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                if !isInstalling && !didSucceed {
                    let knownBuilds = context.availableBuilds.isEmpty ? context.game.game.supportedBuilds : context.availableBuilds
                    let macAvailable = knownBuilds.isEmpty || knownBuilds.contains(.macOS)
                    let windowsAvailable = knownBuilds.isEmpty || knownBuilds.contains(.windows)
                    let windowsRuntimeStatus = appState.runtimeSummaries.first(where: { $0.runnerID == .windowsProton })?.status
                    let protiumReady = windowsRuntimeStatus?.isReady ?? false

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Choose How to Install")
                            .font(.subheadline.weight(.semibold))

                        HStack(spacing: 12) {
                            if macAvailable {
                                buildOptionCard(
                                    variant: .macOS,
                                    icon: "desktopcomputer",
                                    title: "Mac Version",
                                    badge: "Native",
                                    description: "Runs natively on your Mac. Installs and plays through Steam."
                                )
                            }
                            if windowsAvailable {
                                buildOptionCard(
                                    variant: .windows,
                                    icon: "bolt.shield.fill",
                                    title: "Windows Version",
                                    badge: "Windows Runtime",
                                    description: "Downloads directly inside Lar Games and runs on Apple silicon using the Windows runtime."
                                )
                            }
                        }

                        if selectedBuild == .windows && !appState.depotDownloaderStatus.isReady {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .foregroundStyle(accent)
                                Text("Lar Games will automatically set up the Windows Steam Downloader first.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if selectedBuild == .windows && !protiumReady {
                            let windowsNotice: String = {
                                switch windowsRuntimeStatus {
                                case .unsupportedHost:
                                    return "Playing Windows games requires macOS 27 or later on Apple silicon. You can still download this game now."
                                case .invalidSignature:
                                    return "Protium failed verification. Reinstall Protium in Runtimes & Updates to play Windows games."
                                default:
                                    return "Playing Windows games requires the Windows Runtime (Protium). Lar Games can install it automatically when you launch the game."
                                }
                            }()
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundStyle(.orange)
                                Text(windowsNotice)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                if let statusMessage {
                    VStack(alignment: .leading, spacing: 8) {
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
                            if isInstalling, let frac = appState.installProgressFractionByGameID[context.game.id] {
                                Text("\(Int((min(max(frac, 0), 1) * 100).rounded()))%")
                                    .font(.callout.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(accent)
                            }
                        }
                        if isInstalling {
                            if let frac = appState.installProgressFractionByGameID[context.game.id] {
                                ProgressView(value: min(max(frac, 0), 1))
                                    .progressViewStyle(.linear)
                                    .tint(accent)
                            } else {
                                ProgressView()
                                    .progressViewStyle(.linear)
                                    .tint(accent)
                            }
                        }
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }

                if let qrImage = renderedQRImage {
                    HStack(alignment: .center, spacing: 18) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(1, contentMode: .fit)
                            .frame(width: 210, height: 210)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.10), radius: 6, y: 2)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Confirm in Steam Mobile App")
                                .font(.headline)
                            Text("Open the Steam app on your phone and scan this QR code to start downloading \(context.game.game.title) directly into Lar Games.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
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
                    DisclosureGroup("Technical Details", isExpanded: $showTechnicalLog) {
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
                            .frame(minHeight: 100, maxHeight: 140)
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
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            HStack {
                Spacer()
                if isInstalling {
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

                    Button(selectedBuild == .macOS ? "Install Mac Version" : (logLines.isEmpty ? "Install Windows Version" : "Retry Download")) {
                        appState.startInstall(for: context.game, buildVariant: selectedBuild)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 620, height: sheetHeight)
    }

    private func buildOptionCard(
        variant: BuildVariant,
        icon: String,
        title: String,
        badge: String,
        description: String
    ) -> some View {
        let isSelected = selectedBuild == variant
        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedBuild = variant
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isSelected ? accent : .secondary)
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? accent : .secondary)
                }
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? accent : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((isSelected ? accent : Color.secondary).opacity(colorScheme == .dark ? 0.20 : 0.12)))
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected
                          ? accent.opacity(colorScheme == .dark ? 0.16 : 0.09)
                          : Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? accent : Color.primary.opacity(0.09), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var sheetHeight: CGFloat {
        if renderedQRImage != nil { return showTechnicalLog ? 610 : 500 }
        if showTechnicalLog && !nonQRLogLines.isEmpty { return 480 }
        return 380
    }

    private var headerSubtitle: String {
        if context.isOfflineOrUnknown {
            return "Choose whether to install the Mac or Windows version of this game."
        }
        let buildsText = context.availableBuilds.map { $0 == .macOS ? "Mac" : "Windows" }.joined(separator: " & ")
        return buildsText.isEmpty
            ? "Choose how you want to install and play this game."
            : "Available versions: \(buildsText)."
    }
}

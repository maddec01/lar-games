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
        let qrImage = renderedQRImage
        let log = nonQRLogLines
        LarSheet("Install \(context.game.game.title)", subtitle: headerSubtitle) {
            LarPlatformTile(system: context.game.game.platformSystem, size: 44)
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: LarSpacing.control) {
                    if !isInstalling && !didSucceed { buildChoice }
                    if let statusMessage { status(statusMessage) }
                    if let qrImage { confirmation(qrImage) }
                    if !log.isEmpty { technicalDetails(log) }
                }
                .padding(.horizontal, LarSpacing.spacious)
                .padding(.bottom, LarSpacing.spacious)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            Spacer()
            if isInstalling {
                Button("Cancel Install", role: .destructive) { appState.cancelActiveInstall() }
                Button("Continue in Background", action: onDismiss).keyboardShortcut(.cancelAction)
            } else if didSucceed {
                Button("Done", action: onDismiss)
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", action: onDismiss).keyboardShortcut(.cancelAction)
                Button(selectedBuild == .macOS ? "Install Mac Version" : log.isEmpty ? "Install Windows Version" : "Try Again") {
                    appState.startInstall(for: context.game, buildVariant: selectedBuild)
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 620, height: showTechnicalLog && !log.isEmpty ? 600 : qrImage != nil ? 500 : 420)
    }

    // MARK: - Versions

    private var buildChoice: some View {
        let known = context.availableBuilds.isEmpty ? context.game.game.supportedBuilds : context.availableBuilds
        let runtime = appState.runtimeSummaries.first(where: { $0.runnerID == .windowsProton })?.status
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            HStack(alignment: .top, spacing: LarSpacing.standard) {
                if known.isEmpty || known.contains(.macOS) {
                    buildCard(.macOS, title: "Mac Version", detail: "Made for your Mac. Installs and plays through Steam.")
                }
                if known.isEmpty || known.contains(.windows) {
                    buildCard(
                        .windows, title: "Windows Version",
                        detail: "Downloads here in Lar Games and plays with the Windows runtime."
                    )
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if selectedBuild == .windows {
                if runtime?.isReady != true { LarNotice(.warning, windowsNotice(runtime)) }
                if !appState.depotDownloaderStatus.isReady {
                    LarNotice(.info, "Lar Games sets up the Windows Steam Downloader first.")
                }
            }
        }
    }

    private func windowsNotice(_ runtime: RuntimeStatus?) -> String {
        switch runtime {
        case .unsupportedHost:
            "Playing Windows games requires macOS 27 or later on Apple silicon. You can still download this game now."
        case .invalidSignature:
            "Protium failed verification. Reinstall it from Runtimes to play Windows games."
        default:
            "Playing Windows games requires the Windows Runtime (Protium). Lar Games can install it automatically when you launch the game."
        }
    }

    private func buildCard(_ build: BuildVariant, title: String, detail: String) -> some View {
        LarChoiceCard(title: title, detail: detail, isSelected: selectedBuild == build) {
            selectedBuild = build
        } preview: {
            LarPlatformTile(system: build == .macOS ? .macOS : .windows, size: 40)
        }
    }

    // MARK: - Progress

    private func status(_ message: String) -> some View {
        let fraction = appState.installProgressFractionByGameID[context.game.id].map { min(max($0, 0), 1) }
        return VStack(alignment: .leading, spacing: LarSpacing.related) {
            LarNotice(isInstalling ? .progress : didSucceed ? .success : didFail ? .critical : .info, message) {
                if isInstalling, let fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).font(.callout).monospacedDigit()
                }
            }
            if isInstalling, let fraction { LarProgressBar(value: fraction) }
        }
    }

    private func confirmation(_ image: NSImage) -> some View {
        HStack(spacing: LarSpacing.spacious) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 200, height: 200)
                .background(.white)
                .clipShape(.rect(cornerRadius: LarMetrics.controlCornerRadius, style: .continuous))
                .accessibilityLabel("Steam confirmation code")
            VStack(alignment: .leading, spacing: LarSpacing.related) {
                Text("Confirm on Your Phone").font(.headline)
                Text("Scan this code with the Steam app to start downloading \(context.game.game.title).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .larCard()
    }

    private func technicalDetails(_ log: [String]) -> some View {
        DisclosureGroup("Technical Details", isExpanded: $showTechnicalLog) {
            ScrollView {
                Text(verbatim: log.joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .frame(height: 140)
            .larCard(padding: LarSpacing.standard, cornerRadius: LarMetrics.controlCornerRadius)
            .padding(.top, LarSpacing.related)
        }
        .foregroundStyle(.secondary)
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

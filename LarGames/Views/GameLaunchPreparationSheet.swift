import AppKit
import LarGamesCore
import SwiftUI

/// Reusable, crisp native macOS progress view for runtime & core downloads, verifications, and installations.
/// Displays stage icon + pill, status message, determinate/indeterminate linear progress bar,
/// exact percentage, byte transfer metrics with live speed + ETA (`142.5 MB / 301.4 MB · 28.4 MB/s · ~6s left`),
/// and an optional Cancel button.
struct RuntimeProgressInlineView: View {
    let progress: RuntimeInstallProgress
    var compact: Bool = false
    var embedded: Bool = false
    var onCancel: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var clampedFraction: Double? {
        guard let frac = progress.fractionCompleted else { return nil }
        return min(max(frac, 0), 1)
    }

    private var stageSymbol: String {
        switch progress.stage.lowercased() {
        case "downloading": return "arrow.down.circle.fill"
        case "verifying": return "checkmark.shield.fill"
        case "installing", "extracting": return "shippingbox.fill"
        default: return "magnifyingglass"
        }
    }

    private var etaText: String? {
        guard progress.stage == "Downloading",
              let dl = progress.downloadedBytes,
              let exp = progress.expectedBytes,
              let bps = progress.bytesPerSecond,
              dl >= 262_144,
              exp > dl, bps >= 32_768 else {
            return nil
        }
        let remainingBytes = Double(exp - dl)
        let seconds = remainingBytes / Double(bps)
        guard seconds.isFinite && seconds >= 0 && seconds < 36_000 else { return nil }
        if seconds < 1 {
            return "<1s left"
        }
        let rounded = Int(seconds.rounded())
        if rounded < 60 {
            return "~\(rounded)s left"
        }
        let mins = rounded / 60
        let secs = rounded % 60
        if mins < 60 {
            return secs > 0 ? "~\(mins)m \(secs)s left" : "~\(mins)m left"
        }
        let hours = mins / 60
        let remMins = mins % 60
        return remMins > 0 ? "~\(hours)h \(remMins)m left" : "~\(hours)h left"
    }

    private var metricsText: String? {
        var parts: [String] = []
        if let dl = progress.downloadedBytes, dl > 0 {
            let dlStr = AppState.formatByteCount(dl)
            if let exp = progress.expectedBytes, exp > 0 {
                parts.append("\(dlStr) / \(AppState.formatByteCount(exp))")
            } else {
                parts.append(dlStr)
            }
        }
        if let bps = progress.bytesPerSecond, bps > 0, progress.stage == "Downloading" {
            parts.append("\(AppState.formatByteCount(bps))/s")
        }
        if let etaText {
            parts.append(etaText)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: stageSymbol)
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(progress.stage)
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.13)))

                Text(progress.message)
                    .font(compact ? Font.caption : Font.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if let frac = clampedFraction {
                    Text("\(Int((frac * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                }

                if let onCancel {
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("Cancel \(progress.displayName)")
                        .accessibilityLabel("Cancel \(progress.displayName)")
                }
            }

            if let frac = clampedFraction {
                ProgressView(value: frac)
                    .progressViewStyle(.linear)
                    .tint(accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(accent)
            }

            if let metricsText {
                Text(metricsText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }

        if embedded {
            content
        } else {
            content
                .padding(compact ? 9 : 11)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(accent.opacity(colorScheme == .dark ? 0.11 : 0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(accent.opacity(colorScheme == .dark ? 0.22 : 0.15), lineWidth: 0.75)
                )
        }
    }
}

/// Native macOS "Preparing to Play" sheet displayed whenever a user launches a game whose
/// runtime or emulator core isn't installed yet. Walks cleanly through every preparation step
/// with a connected timeline, live download progress + ETA, verification status, and automatic game launch.
struct GameLaunchPreparationSheet: View {
    @Bindable var appState: AppState
    let preparation: GameLaunchPreparation

    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var successTint: Color {
        colorScheme == .dark
            ? Color(red: 0.42, green: 0.88, blue: 0.56)
            : Color(red: 0.06, green: 0.44, blue: 0.18)
    }

    private var errorTint: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.44, blue: 0.44)
            : Color(red: 0.76, green: 0.12, blue: 0.12)
    }

    private var palette: CollectorPalette.Swatch {
        CollectorPalette.swatch(for: preparation.game.game.syncID)
    }

    private var headerTitle: String {
        switch preparation.phase {
        case .awaitingConfirmation:
            return "Set Up \(preparation.game.game.title)"
        case .preparing:
            return "Preparing \(preparation.game.game.title)"
        case .launching:
            return "Launching \(preparation.game.game.title)…"
        case .completed:
            return "Launched \(preparation.game.game.title)"
        case let .failed(stepKind, _):
            if stepKind == .launch {
                return "Couldn't Launch \(preparation.game.game.title)"
            }
            return "Couldn't Prepare \(preparation.game.game.title)"
        case .cancelled:
            return "Launch Cancelled"
        }
    }

    private var headerSubtitle: String {
        switch preparation.phase {
        case .awaitingConfirmation:
            return "Lar Games will download and verify the required components below before launching."
        case .preparing:
            return "Setting up the required runtime so your game launches smoothly."
        case .launching:
            return "Everything is verified and ready — opening your game now."
        case .completed:
            return "Your game is starting now."
        case let .failed(stepKind, _):
            if stepKind == .launch {
                return "Everything is installed, but the game couldn't start. You can retry below."
            }
            return "A required component couldn't be installed. You can retry below."
        case .cancelled:
            return "Preparation was cancelled."
        }
    }

    private var isInProgress: Bool {
        preparation.phase == .preparing || preparation.phase == .launching
    }

    /// Overall progress fraction across all checklist steps (used for the subtle top accent strip).
    private var overallFraction: Double {
        let count = Double(max(preparation.steps.count, 1))
        var completed = 0.0
        for step in preparation.steps {
            switch step.status {
            case .completed:
                completed += 1.0
            case let .active(progress):
                if let frac = progress?.fractionCompleted {
                    completed += min(max(frac, 0.05), 0.98)
                } else {
                    completed += 0.25
                }
            case .pending, .failed:
                break
            }
        }
        return min(max(completed / count, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Game Hero Header
            HStack(alignment: .center, spacing: 16) {
                let aspect = CGFloat(min(max(preparation.game.game.platformSystem.nativeBoxAspectRatio, 0.62), 1.15))
                let coverHeight: CGFloat = 88
                let coverWidth = floor(coverHeight * aspect)

                GameCoverArtworkView(
                    libraryGame: preparation.game,
                    width: coverWidth,
                    height: coverHeight,
                    isSelected: false,
                    cacheRoot: appState.paths.artworkCacheDirectory
                )
                .shadow(color: palette.glow.opacity(0.26), radius: 10, y: 4)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        PlatformGlyphView(system: preparation.game.game.platformSystem, size: 12)
                            .foregroundStyle(accent)
                        Text(preparation.game.game.platformSystem.displayName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    Text(headerTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(2)
                    Text(headerSubtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 0)
            }
            .padding(22)
            .background(
                LinearGradient(
                    colors: [
                        palette.glow.opacity(colorScheme == .dark ? 0.18 : 0.10),
                        Color.clear,
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            // Subtle top overall progress hairline (clipped cleanly without lagging height animations)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                    Rectangle()
                        .fill(overallStripColor)
                        .frame(width: max(0, geo.size.width * overallFraction))
                }
            }
            .frame(height: 2.5)
            .clipped()

            // Preparation Steps Timeline Checklist
            VStack(spacing: 0) {
                ForEach(Array(preparation.steps.enumerated()), id: \.element.id) { index, step in
                    stepRow(
                        step,
                        number: index + 1,
                        isFirst: index == 0,
                        isLast: index == preparation.steps.count - 1,
                        previousCompleted: index > 0 && preparation.steps[index - 1].status == .completed
                    )
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.90))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(22)

            Divider()

            // Footer Controls
            HStack(spacing: 12) {
                switch preparation.phase {
                case .awaitingConfirmation:
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.down.circle")
                            .foregroundStyle(accent)
                        Text("Downloads and verifies directly inside Lar Games.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        appState.cancelLaunchPreparation()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    Button("Install & Play") {
                        appState.confirmAndStartLaunchPreparation()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)

                case .preparing:
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Your game will launch automatically when ready.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        appState.cancelLaunchPreparation()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                case .launching:
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Starting game…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                case .completed:
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(successTint)
                        Text("All set — launching game!")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(successTint)
                    }
                    Spacer()
                    Button("Done") {
                        appState.activeLaunchPreparation = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)

                case .failed, .cancelled:
                    Spacer()
                    Button("Close") {
                        appState.activeLaunchPreparation = nil
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    Button("Retry") {
                        appState.retryLaunchPreparation()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 572)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(isInProgress)
    }

    private var overallStripColor: Color {
        switch preparation.phase {
        case .completed: return successTint
        case .failed: return errorTint
        default: return accent
        }
    }

    private func stepRow(
        _ step: LaunchPreparationStep,
        number: Int,
        isFirst: Bool,
        isLast: Bool,
        previousCompleted: Bool
    ) -> some View {
        let isActive: Bool = {
            if case .active = step.status { return true }
            return false
        }()
        let isFailed: Bool = {
            if case .failed = step.status { return true }
            return false
        }()
        let rowTint: Color = {
            if isActive { return accent.opacity(colorScheme == .dark ? 0.11 : 0.06) }
            if isFailed { return errorTint.opacity(colorScheme == .dark ? 0.11 : 0.06) }
            return Color.clear
        }()
        let topRailColor: Color = previousCompleted ? successTint.opacity(0.65) : Color.primary.opacity(0.12)
        let bottomRailColor: Color = (step.status == .completed) ? successTint.opacity(0.65) : Color.primary.opacity(0.12)

        return HStack(alignment: .top, spacing: 14) {
            // Connected vertical timeline node + rail
            VStack(spacing: 0) {
                Rectangle()
                    .fill(isFirst ? Color.clear : topRailColor)
                    .frame(width: 2, height: 14)

                stepBadge(for: step.status, number: number)
                    .frame(width: 26, height: 26)

                Rectangle()
                    .fill(isLast ? Color.clear : bottomRailColor)
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: 26)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(stepTitleColor(for: step.status))
                        Text(step.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 8)

                    stepTrailingStatus(for: step.status)
                }

                if case let .active(progress?) = step.status {
                    RuntimeProgressInlineView(progress: progress, compact: true, embedded: true)
                } else if case let .failed(reason) = step.status {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(errorTint)
                            .padding(.top, 1)
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(errorTint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 13)
        }
        .padding(.horizontal, 16)
        .background(rowTint)
        .overlay(alignment: .bottom) {
            if !isLast {
                Divider()
                    .padding(.leading, 56)
            }
        }
    }

    @ViewBuilder
    private func stepBadge(for status: LaunchPreparationStepStatus, number: Int) -> some View {
        switch status {
        case .pending:
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(0.08))
                Text("\(number)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .active:
            ZStack {
                Circle()
                    .fill(accent.opacity(colorScheme == .dark ? 0.24 : 0.14))
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
            }
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(successTint)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(errorTint)
        }
    }

    private func stepTitleColor(for status: LaunchPreparationStepStatus) -> Color {
        switch status {
        case .pending: return .secondary
        case .active, .completed: return .primary
        case .failed: return errorTint
        }
    }

    @ViewBuilder
    private func stepTrailingStatus(for status: LaunchPreparationStepStatus) -> some View {
        switch status {
        case .pending:
            Text(preparation.phase == .awaitingConfirmation ? "Required" : "Waiting")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
        case let .active(progress):
            if progress == nil {
                Text("Launching…")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }
        case .completed:
            Text("Done")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(successTint)
        case .failed:
            Text("Failed")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(errorTint)
        }
    }
}

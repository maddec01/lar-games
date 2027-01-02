import LarGamesCore
import SwiftUI

/// A runtime or core on its way in: what it's doing, how far along, how fast, and a way to stop it.
struct RuntimeProgressView: View {
    let progress: RuntimeInstallProgress
    /// Names it where nothing beside it does.
    var showsName = false
    var onCancel: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.compact) {
            HStack(spacing: LarSpacing.related) {
                Text(showsName ? progress.displayName : progress.message)
                    .foregroundStyle(showsName ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: LarSpacing.related)
                if let fraction = progress.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).foregroundStyle(.secondary)
                }
                if let onCancel {
                    Button("Cancel \(progress.displayName)", systemImage: "xmark.circle.fill", action: onCancel)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Cancel")
                }
            }
            if let fraction = progress.fraction {
                LarProgressBar(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear).controlSize(.small).frame(height: 6)
            }
            // Always there, so the rows below don't move as the download starts and ends.
            Text(metrics ?? (showsName ? progress.message : progress.stage)).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.caption)
        .monospacedDigit()
    }

    /// Such as "142.5 MB of 301.4 MB · 28.4 MB/s · 6s left".
    private var metrics: String? {
        guard let downloaded = progress.downloadedBytes, downloaded > 0 else { return nil }
        var parts = [AppState.formatByteCount(downloaded)]
        if let expected = progress.expectedBytes, expected > 0 {
            parts[0] += " of \(AppState.formatByteCount(expected))"
        }
        if progress.stage == "Downloading", let speed = progress.bytesPerSecond, speed > 0 {
            parts.append("\(AppState.formatByteCount(speed))/s")
            if let timeLeft = timeLeft(downloaded: downloaded, speed: speed) { parts.append("\(timeLeft) left") }
        }
        return parts.joined(separator: " · ")
    }

    /// Nil until there is enough of the download to go by.
    private func timeLeft(downloaded: Int64, speed: Int64) -> String? {
        guard let expected = progress.expectedBytes, expected > downloaded, downloaded >= 262_144, speed >= 32_768 else {
            return nil
        }
        let seconds = max(Double(expected - downloaded) / Double(speed), 1)
        guard seconds < 36_000 else { return nil }
        return Duration.seconds(seconds.rounded())
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
}

/// Every runtime and core on its way in, from the sidebar's activity.
struct RuntimeInstallsPopover: View {
    let appState: AppState
    let onOpenRuntimes: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: LarSpacing.control) {
            ForEach(appState.runtimeInstalls) { install in
                RuntimeProgressView(progress: install.progress, showsName: true) {
                    appState.cancelRuntimeInstall(id: install.id)
                }
            }
            Button("Open Runtimes", action: onOpenRuntimes).controlSize(.small)
        }
        .padding(LarSpacing.control)
        .frame(width: 320)
    }
}

import AppKit
import LarGamesCore
import SwiftUI

/// Native macOS Runtimes & Updates view showing Apple silicon host readiness, verified signed
/// ARM64 Windows Proton/FEX + Metal runtime status, emulator detection, DepotDownloader readiness,
/// and one-click managed runtime rollback (`docs/ARCHITECTURE.md` §3).
struct RuntimesView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var feedbackMessage: String?

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var hostCaps: HostCapabilities {
        appState.hostCapabilities
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow
                hostReadinessBanner

                if let feedbackMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(accent)
                        Text(feedbackMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Dismiss") {
                            self.feedbackMessage = nil
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                    )
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Game Runners & Verified Runtimes")
                        .font(.title3.weight(.semibold))

                    VStack(spacing: 0) {
                        ForEach(Array(appState.runtimeSummaries.enumerated()), id: \.element.id) { index, summary in
                            runtimeRow(summary)
                            if index < appState.runtimeSummaries.count - 1 {
                                Divider()
                                    .padding(.leading, 56)
                            }
                        }
                    }
                    .background(cardBackground)
                    .overlay(cardBorder)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Installation Tools & Compatibility Profiles")
                        .font(.title3.weight(.semibold))

                    VStack(spacing: 0) {
                        toolRow(
                            icon: "arrow.down.doc",
                            title: "DepotDownloader (ARM64)",
                            status: appState.depotDownloaderStatus,
                            detail: depotDetailText
                        )
                        Divider()
                            .padding(.leading, 56)
                        HStack(spacing: 14) {
                            Image(systemName: "checklist.checked")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(accent)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text("Bundled Compatibility Profiles")
                                        .font(.subheadline.weight(.semibold))
                                    statusPill(
                                        text: "\(CompatibilityProfileStore.defaultBundledProfiles.count) Titles",
                                        tone: .neutral
                                    )
                                }
                                Text("Strict exact-key environment allowlist active (zero wildcards, zero Steam config.vdf mutations).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .background(cardBackground)
                    .overlay(cardBorder)
                }
            }
            .padding(28)
            .frame(maxWidth: 960, alignment: .leading)
        }
        .task {
            if appState.runtimeSummaries.isEmpty {
                await appState.refreshRuntimes()
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center) {
            Text("Signed ARM64 Windows runtimes are verified directly via codesign without ever re-signing or mutating upstream apps.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                Task {
                    await appState.refreshRuntimes()
                    feedbackMessage = "Runtime status refreshed."
                }
            } label: {
                Label(appState.isRefreshingRuntimes ? "Checking…" : "Refresh Status", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(appState.isRefreshingRuntimes)
        }
    }

    private var hostReadinessBanner: some View {
        let windowsReady = hostCaps.supportsWindowsARM64Runtime
        let nativeReady = hostCaps.supportsNativeAndEmulators

        return HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.24 : 0.14))
                    .frame(width: 48, height: 48)
                Image(systemName: "cpu")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(hostCaps.isAppleSilicon ? "Apple Silicon" : "Unsupported CPU")
                        .font(.headline)
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text("macOS \(hostCaps.macOSMajorVersion).\(hostCaps.macOSMinorVersion)")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    statusPill(
                        text: nativeReady ? "macOS & Emulators Ready" : "Requires macOS 15+",
                        tone: nativeReady ? .ready : .warning
                    )
                    statusPill(
                        text: windowsReady ? "ARM64 Windows Runtime Supported" : "Windows Runtime Requires macOS 27+",
                        tone: windowsReady ? .ready : .warning
                    )
                }
            }
            Spacer()
        }
        .padding(16)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func runtimeRow(_ summary: DetectedRuntimeSummary) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: iconName(for: summary.runnerID))
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(summary.status.isReady ? accent : .secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(summary.displayName)
                        .font(.subheadline.weight(.semibold))

                    statusBadge(for: summary.status)

                    if case let .ready(version, _, source, _) = summary.status {
                        statusPill(text: sourceLabel(source, version: version), tone: .neutral)
                    }
                }

                Text(summary.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let path = summary.status.resolvedPath, summary.runnerID != .nativeMacOS {
                    Text(path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                if summary.canRollback, let rtID = managedRuntimeID(for: summary.runnerID) {
                    Button("Roll Back") {
                        Task {
                            feedbackMessage = await appState.rollbackRuntime(runtimeID: rtID)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let path = summary.status.resolvedPath, summary.runnerID != .nativeMacOS {
                    Button("Reveal") {
                        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func toolRow(icon: String, title: String, status: RuntimeStatus, detail: String) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(status.isReady ? accent : .secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    statusBadge(for: status)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let path = status.resolvedPath {
                    Text(path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            if let path = status.resolvedPath {
                Button("Reveal") {
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var depotDetailText: String {
        switch appState.depotDownloaderStatus {
        case .ready:
            return "Ready for Windows Steam depot downloads with QR login and 0700 app-private session isolation."
        case let .missing(guidance):
            return guidance
        case let .invalidSignature(detail):
            return detail
        case let .unsupportedHost(reason):
            return reason
        }
    }

    private enum PillTone {
        case ready
        case warning
        case error
        case neutral
    }

    private func statusBadge(for status: RuntimeStatus) -> some View {
        switch status {
        case let .ready(_, _, source, isCodeSignVerified):
            if isCodeSignVerified {
                return statusPill(text: "Verified", tone: .ready)
            }
            switch source {
            case .builtin:
                return statusPill(text: "Built-in", tone: .ready)
            case .managed, .systemApplication, .externalProtium:
                return statusPill(text: "Installed", tone: .ready)
            }
        case .missing:
            return statusPill(text: "Not Installed", tone: .warning)
        case .invalidSignature:
            return statusPill(text: "Signature Invalid", tone: .error)
        case .unsupportedHost:
            return statusPill(text: "Unsupported macOS", tone: .warning)
        }
    }

    private func statusPill(text: String, tone: PillTone) -> some View {
        let fg: Color
        let bg: Color
        switch tone {
        case .ready:
            fg = colorScheme == .dark ? Color(red: 0.42, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.44, blue: 0.18)
            bg = fg.opacity(colorScheme == .dark ? 0.18 : 0.11)
        case .warning:
            fg = colorScheme == .dark ? .orange : Color(red: 0.66, green: 0.30, blue: 0.0)
            bg = fg.opacity(colorScheme == .dark ? 0.18 : 0.11)
        case .error:
            fg = colorScheme == .dark ? Color(red: 1.0, green: 0.46, blue: 0.46) : Color(red: 0.72, green: 0.10, blue: 0.10)
            bg = fg.opacity(colorScheme == .dark ? 0.20 : 0.12)
        case .neutral:
            fg = .secondary
            bg = Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
        }

        return Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(bg))
    }

    private func sourceLabel(_ source: RuntimeSource, version: String) -> String {
        switch source {
        case .externalProtium: return "Protium · Team \(RuntimeManager.protiumExpectedTeamID)"
        case .managed: return "Managed · \(version)"
        case .systemApplication: return "/Applications · \(version)"
        case .builtin: return version
        }
    }

    private func iconName(for runner: RunnerID) -> String {
        switch runner {
        case .nativeMacOS: return "desktopcomputer"
        case .windowsProton: return "bolt.shield"
        case .retroArch: return "gamecontroller"
        case .ppsspp: return "dpad"
        case .dolphin: return "opticaldisc"
        case .switchMetal: return "rectangle.on.rectangle"
        }
    }

    private func managedRuntimeID(for runner: RunnerID) -> String? {
        switch runner {
        case .windowsProton: return "proton-arm64"
        case .retroArch: return "retroarch"
        case .ppsspp: return "ppsspp"
        case .dolphin: return "dolphin"
        default: return nil
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.88))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }
}

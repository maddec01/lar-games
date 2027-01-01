import AppKit
import LarGamesCore
import SwiftUI

/// Native macOS Runtimes & Updates view showing:
/// - Lar Games app version & live update check
/// - Apple silicon host readiness
/// - Every runtime's installed version vs latest upstream version, one-click Install/Update,
///   background auto-install status, and one-click rollback
/// - MacGlantine recommendation for Switch 1 & 2 (strictly suggestion/detection-only, never auto-downloaded)
struct RuntimesView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var feedbackMessage: String?
    @State private var pendingUninstallTarget: (id: String, name: String)?
    @State private var pendingReinstallTarget: (id: String, name: String)?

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
                appUpdateAndHostCard
                runtimeStorageCard

                if !appState.activeRuntimeInstalls.isEmpty {
                    activeInstallsBanner
                }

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
                    HStack {
                        Text("Runners & Emulators")
                            .font(.title3.weight(.semibold))
                        Spacer()
                        Toggle("Automatically install missing emulators and cores", isOn: $appState.autoInstallMissingRuntimes)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout)
                    }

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
                    Text("Tools & Compatibility")
                        .font(.title3.weight(.semibold))

                    VStack(spacing: 0) {
                        depotDownloaderRow
                        Divider()
                            .padding(.leading, 56)
                        HStack(spacing: 14) {
                            Image(systemName: "checklist.checked")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(accent)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text("Compatibility Profiles")
                                        .font(.subheadline.weight(.semibold))
                                    statusPill(
                                        text: "\(CompatibilityProfileStore.defaultBundledProfiles.count) Games",
                                        tone: .neutral
                                    )
                                }
                                Text("Preconfigured launch settings for supported games.")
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if appState.runtimeSummaries.isEmpty {
                await appState.refreshRuntimes()
            }
            if appState.lastRuntimeUpdateCheckAt == nil && !appState.isCheckingRuntimeUpdates {
                await appState.checkAllRuntimeAndAppUpdates()
            }
        }
        .confirmationDialog(
            "Uninstall \(pendingUninstallTarget?.name ?? "Runtime")?",
            isPresented: Binding(
                get: { pendingUninstallTarget != nil },
                set: { if !$0 { pendingUninstallTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingUninstallTarget {
                Button("Uninstall", role: .destructive) {
                    pendingUninstallTarget = nil
                    Task {
                        feedbackMessage = await appState.uninstallRuntime(id: target.id)
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingUninstallTarget = nil
            }
        } message: {
            Text(appState.paths.isUsingCustomRuntimesRoot
                 ? "Removes only the copy managed by Lar Games in your chosen runtime location. Apps in /Applications, ROMs, and saves aren't affected."
                 : "Removes only the copy managed by Lar Games. Apps in /Applications, ROMs, and saves aren't affected.")
        }
        .confirmationDialog(
            "Reinstall \(pendingReinstallTarget?.name ?? "Runtime")?",
            isPresented: Binding(
                get: { pendingReinstallTarget != nil },
                set: { if !$0 { pendingReinstallTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingReinstallTarget {
                Button("Download & Reinstall") {
                    pendingReinstallTarget = nil
                    Task {
                        feedbackMessage = await appState.reinstallRuntime(id: target.id)
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingReinstallTarget = nil
            }
        } message: {
            Text("Downloads and verifies a fresh copy before replacing the current one. If the download fails, your existing runtime stays untouched.")
        }
    }

    private var runtimeStorageCard: some View {
        let isCustomLocation = appState.paths.isUsingCustomRuntimesRoot
        let isAvailable = appState.paths.isCustomRuntimesRootAvailable
        let activePath = appState.paths.customRuntimesRoot?.path ?? appState.paths.runtimesDirectory.path

        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill((isCustomLocation ? accent : Color.secondary).opacity(colorScheme == .dark ? 0.22 : 0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: isCustomLocation ? "folder.fill" : "internaldrive.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(isCustomLocation ? accent : .secondary)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Runtime Location")
                        .font(.headline)
                    statusPill(
                        text: isCustomLocation ? (isAvailable ? "Custom Location" : "Location Unavailable") : "This Mac",
                        tone: isCustomLocation ? (isAvailable ? .ready : .warning) : .neutral
                    )
                }
                Text(isCustomLocation
                     ? (isAvailable
                        ? "New emulators and cores are installed here. Emulators in the previous location aren't moved and won't be used."
                        : "This location isn't available. Reconnect the drive or switch back to This Mac.")
                     : "Managed emulators and cores are stored on this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(activePath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                Button(isCustomLocation ? "Change Location…" : "Choose Location…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    panel.prompt = "Choose Location"
                    if panel.runModal() == .OK, let url = panel.url {
                        Task {
                            if let err = await appState.setCustomRuntimesRoot(url.path) {
                                feedbackMessage = err
                            } else {
                                let scan = appState.inspectPortableFolder(at: url)
                                feedbackMessage = scan.summaryText
                            }
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if isCustomLocation {
                    Button("Use This Mac") {
                        Task {
                            if let err = await appState.setCustomRuntimesRoot(nil) {
                                feedbackMessage = err
                            } else {
                                feedbackMessage = "Switched runtime location back to This Mac."
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(16)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func runtimeProgressInlineCard(_ progress: RuntimeInstallProgress) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                statusPill(text: progress.stage, tone: .accent)
                Text(progress.message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let frac = progress.fractionCompleted {
                    Text("\(Int((min(max(frac, 0), 1) * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                }
            }
            if let frac = progress.fractionCompleted {
                ProgressView(value: min(max(frac, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(accent)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(accent)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(accent.opacity(colorScheme == .dark ? 0.12 : 0.07))
        )
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Runtimes & Updates")
                    .font(.largeTitle.weight(.bold))
                if let checked = appState.lastRuntimeUpdateCheckAt {
                    Text("Last checked \(checked.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Manage installed emulators, tools, and app updates.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                Task {
                    await appState.checkAllRuntimeAndAppUpdates()
                    feedbackMessage = "Checked for updates."
                }
            } label: {
                Label(
                    appState.isCheckingRuntimeUpdates ? "Checking…" : "Check for Updates",
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(LarTheme.brandFill)
            .disabled(appState.isCheckingRuntimeUpdates)
        }
    }

    private var appUpdateAndHostCard: some View {
        let windowsReady = hostCaps.supportsWindowsARM64Runtime
        let nativeReady = hostCaps.supportsNativeAndEmulators
        let appUpdate = appState.runtimeUpdatesByID["lar-games-app"]

        return VStack(spacing: 0) {
            // Lar Games App Version Row
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Lar Games")
                            .font(.headline)
                        statusPill(text: "v\(appState.appVersionString)", tone: .neutral)
                        if let appUpdate {
                            updateStatePill(appUpdate.state)
                        }
                    }
                    Text(appUpdateCaption(appUpdate))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let appUpdate, case let .updateAvailable(_, _, pageURL?, _) = appUpdate.state {
                    Button("View Release") {
                        NSWorkspace.shared.open(pageURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(LarTheme.brandFill)
                    .controlSize(.small)
                }
            }
            .padding(16)

            Divider().padding(.leading, 74)

            // Host Readiness Row
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LarTheme.brandFill.opacity(colorScheme == .dark ? 0.22 : 0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: "cpu")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(hostCaps.isAppleSilicon ? "Apple Silicon" : "Unsupported Mac")
                            .font(.subheadline.weight(.semibold))
                        Text("·")
                            .foregroundStyle(.secondary)
                        Text("macOS \(hostCaps.macOSMajorVersion).\(hostCaps.macOSMinorVersion)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 8) {
                        statusPill(
                            text: nativeReady ? "macOS & Emulators Ready" : "Requires macOS 15+",
                            tone: nativeReady ? .ready : .warning
                        )
                        statusPill(
                            text: windowsReady ? "Windows Runtime Supported" : "Windows Runtime Requires macOS 27+",
                            tone: windowsReady ? .ready : .warning
                        )
                    }
                }
                Spacer()
            }
            .padding(16)
        }
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private var activeInstallsBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(appState.activeRuntimeInstalls.values).sorted(by: { $0.runtimeID < $1.runtimeID }), id: \.runtimeID) { prog in
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(prog.message)
                        .font(.callout.weight(.medium))
                    Spacer()
                    if let frac = prog.fractionCompleted {
                        Text("\(Int((frac * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 1)
        )
    }

    private func appUpdateCaption(_ info: RuntimeUpdateInfo?) -> String {
        guard let info else {
            return "Check for updates to see if a newer version is available."
        }
        switch info.state {
        case let .upToDate(latest):
            return "You're running the latest version (\(latest))."
        case let .updateAvailable(latest, _, _, _):
            return "Version \(latest) is available on GitHub Releases."
        case let .checkFailed(reason):
            return reason
        default:
            return "Check for updates to see if a newer version is available."
        }
    }

    private func runtimeRow(_ summary: DetectedRuntimeSummary) -> some View {
        let updateInfo = appState.runtimeUpdatesByID[summary.runnerID.rawValue]
        let activeProgress = appState.activeRuntimeInstalls[summary.runnerID.rawValue]

        return HStack(alignment: .center, spacing: 14) {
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

                    if let updateInfo, summary.runnerID != .nativeMacOS {
                        updateStatePill(updateInfo.state, installedVersion: updateInfo.installedVersion)
                    }
                }

                if let activeProgress {
                    runtimeProgressInlineCard(activeProgress)
                } else {
                    Text(summary.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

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
                let isManagedInstalled: Bool = {
                    if case let .ready(_, _, source, _) = summary.status {
                        return source == .managed
                    }
                    return false
                }()

                if activeProgress == nil, let updateInfo {
                    switch updateInfo.state {
                    case .installAvailable(_, .some, _, _):
                        Button("Install") {
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: summary.runnerID.rawValue) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)

                    case let .updateAvailable(ver, .some, _, _):
                        Button("Update to \(ver)") {
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: summary.runnerID.rawValue) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)

                    case let .manualRecommendation(latestVer, pageURL, _):
                        let isUnsupportedHost: Bool = {
                            if case .unsupportedHost = summary.status { return true }
                            return false
                        }()
                        if !isUnsupportedHost {
                            let isOutdatedInstalled: Bool = {
                                guard let inst = updateInfo.installedVersion, let latestVer else { return false }
                                return RuntimeUpdateService.isNewerVersion(latestVer, than: inst)
                            }()
                            let label: String = {
                                if summary.runnerID == .switchMetal {
                                    return isOutdatedInstalled ? "Update MacGlantine…" : "Download MacGlantine…"
                                }
                                return isOutdatedInstalled ? "Update…" : "Download…"
                            }()
                            Button(label) {
                                NSWorkspace.shared.open(pageURL)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                    default:
                        EmptyView()
                    }
                }

                if activeProgress == nil && isManagedInstalled && managedReinstallableRuntimeID(for: summary.runnerID) != nil {
                    Button("Reinstall") {
                        pendingReinstallTarget = (id: summary.runnerID.rawValue, name: summary.displayName)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Uninstall", role: .destructive) {
                        pendingUninstallTarget = (id: summary.runnerID.rawValue, name: summary.displayName)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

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

    private var depotDownloaderRow: some View {
        let id = "depotdownloader-arm64"
        let updateInfo = appState.runtimeUpdatesByID[id]
        let activeProgress = appState.activeRuntimeInstalls[id]

        return HStack(alignment: .center, spacing: 14) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(appState.depotDownloaderStatus.isReady ? accent : .secondary)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Windows Steam Downloader")
                        .font(.subheadline.weight(.semibold))
                    statusBadge(for: appState.depotDownloaderStatus)
                    if case let .ready(ver, _, _, _) = appState.depotDownloaderStatus {
                        statusPill(text: ver, tone: .neutral)
                    }
                    if let updateInfo {
                        updateStatePill(updateInfo.state)
                    }
                }

                if let activeProgress {
                    runtimeProgressInlineCard(activeProgress)
                } else {
                    Text(depotDetailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let path = appState.depotDownloaderStatus.resolvedPath {
                    Text(path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                let isManagedDepot: Bool = {
                    if case let .ready(_, _, source, _) = appState.depotDownloaderStatus {
                        return source == .managed
                    }
                    return false
                }()

                if activeProgress == nil, let updateInfo {
                    switch updateInfo.state {
                    case .installAvailable(_, .some, _, _):
                        Button("Install") {
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    case let .updateAvailable(ver, .some, _, _):
                        Button("Update to \(ver)") {
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                    case let .manualRecommendation(_, pageURL, _):
                        Button("Download…") {
                            NSWorkspace.shared.open(pageURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    default:
                        EmptyView()
                    }
                }

                if activeProgress == nil && isManagedDepot {
                    Button("Reinstall") {
                        pendingReinstallTarget = (id: id, name: "Windows Steam Downloader")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Uninstall", role: .destructive) {
                        pendingUninstallTarget = (id: id, name: "Windows Steam Downloader")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let path = appState.depotDownloaderStatus.resolvedPath {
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

    @ViewBuilder
    private func updateStatePill(_ state: RuntimeUpdateState, installedVersion: String? = nil) -> some View {
        switch state {
        case let .upToDate(ver):
            statusPill(text: "Latest (\(ver))", tone: .ready)
        case let .installedUnknownVersion(ver, _):
            statusPill(text: "Latest \(ver)", tone: .neutral)
        case let .updateAvailable(ver, _, _, _):
            statusPill(text: "Update \(ver)", tone: .accent)
        case let .installAvailable(ver, _, _, _):
            statusPill(text: "Latest \(ver)", tone: .neutral)
        case let .manualRecommendation(ver, _, _):
            if let ver {
                let isOutdated = installedVersion.map { RuntimeUpdateService.isNewerVersion(ver, than: $0) } ?? false
                statusPill(text: isOutdated ? "Update \(ver)" : "Latest \(ver)", tone: .accent)
            }
        case .checking:
            statusPill(text: "Checking…", tone: .neutral)
        case let .checkFailed(msg):
            if msg.lowercased().contains("no published") {
                statusPill(text: "No Releases Yet", tone: .neutral)
            } else {
                statusPill(text: "Check Failed", tone: .warning)
            }
        case .unchecked:
            EmptyView()
        }
    }

    private var depotDetailText: String {
        switch appState.depotDownloaderStatus {
        case .ready:
            return "Ready to download Windows Steam games directly inside Lar Games."
        case .missing:
            return "Installs automatically when you download a Windows Steam game."
        case let .invalidSignature(detail):
            return detail
        case let .unsupportedHost(reason):
            return reason
        }
    }

    private enum PillTone {
        case ready
        case accent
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
            return statusPill(text: "Verification Failed", tone: .error)
        case .unsupportedHost:
            return statusPill(text: "Unsupported on This Mac", tone: .warning)
        }
    }

    private func statusPill(text: String, tone: PillTone) -> some View {
        let fg: Color
        let bg: Color
        switch tone {
        case .ready:
            fg = colorScheme == .dark ? Color(red: 0.42, green: 0.88, blue: 0.56) : Color(red: 0.06, green: 0.44, blue: 0.18)
            bg = fg.opacity(colorScheme == .dark ? 0.18 : 0.11)
        case .accent:
            fg = accent
            bg = fg.opacity(colorScheme == .dark ? 0.22 : 0.12)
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
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = trimmed.isEmpty ? "" : " · \(trimmed)"
        switch source {
        case .externalProtium: return trimmed.isEmpty ? "Protium" : "Protium · \(trimmed)"
        case .managed: return (appState.paths.isUsingCustomRuntimesRoot ? "Custom Location" : "Managed") + suffix
        case .systemApplication: return "/Applications" + suffix
        case .builtin: return trimmed.isEmpty ? "Built-in" : trimmed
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

    private func managedReinstallableRuntimeID(for runner: RunnerID) -> String? {
        switch runner {
        case .retroArch: return "retroarch"
        case .ppsspp: return "ppsspp"
        case .dolphin: return "dolphin"
        default: return nil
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

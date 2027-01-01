import AppKit
import LarGamesCore
import SwiftUI

/// Native macOS Runtimes & Updates view showing:
/// - Lar Games app version & live update check
/// - Apple silicon host readiness & runtime storage location
/// - Every runtime's installed version vs latest upstream version, one-click in-app Install/Update,
///   real-time download/verification/install progress with ETA & cancel support, and one-click rollback
struct RuntimesView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var feedbackMessage: String?
    @State private var pendingUninstallTarget: (id: String, name: String)?
    @State private var pendingReinstallTarget: (id: String, name: String)?
    @State private var isUpdatingAll = false
    @State private var isInstallingMissing = false

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var hostCaps: HostCapabilities {
        appState.hostCapabilities
    }

    private var hasActiveRuntimeOperations: Bool {
        appState.isChangingRuntimeLocation
            || !appState.activeRuntimeInstalls.isEmpty
            || appState.activeLaunchPreparation != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow
                appUpdateAndHostCard
                runtimeStorageCard

                if !bannerRuntimeInstalls.isEmpty {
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
                        Toggle("Automatically install missing runtimes in the background", isOn: $appState.autoInstallMissingRuntimes)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout)
                            .help("When off, clicking Play still offers to install missing runtimes after asking.")
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(appState.runtimeSummaries.enumerated()), id: \.element.id) { index, summary in
                            runtimeRow(summary)
                            if index < appState.runtimeSummaries.count - 1 {
                                Divider()
                                    .padding(.leading, 66)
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
                            .padding(.leading, 66)
                        HStack(spacing: 14) {
                            runtimeIconBadge(systemName: "checklist.checked", active: true)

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
                    .foregroundStyle(.tertiary)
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
                .disabled(hasActiveRuntimeOperations)
                .help(hasActiveRuntimeOperations ? "Finish or cancel active runtime downloads before changing location." : "Choose where managed runtimes are stored")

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
                    .disabled(hasActiveRuntimeOperations)
                }
            }
        }
        .padding(16)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func runtimeProgressInlineCard(_ progress: RuntimeInstallProgress, cancelID: String) -> some View {
        RuntimeProgressInlineView(
            progress: progress,
            compact: false,
            onCancel: {
                appState.cancelRuntimeInstall(id: cancelID)
                feedbackMessage = "Cancelled \(progress.displayName)."
            }
        )
    }

    /// Active downloads that don't have their own row in `RuntimesView` (such as RetroArch cores).
    /// Managed runtimes and tools render their live progress card directly inside their own row.
    private var bannerRuntimeInstalls: [(key: String, progress: RuntimeInstallProgress)] {
        appState.activeRuntimeInstalls
            .filter { $0.key.hasPrefix("retroarch-core:") }
            .map { (key: $0.key, progress: $0.value) }
            .sorted { $0.key < $1.key }
    }

    private var headerRow: some View {
        let updatableCount = appState.updatableRuntimeIDs.count
        let missingCount = appState.missingInstallableRuntimeIDs.count
        let hasPrimaryBatchAction = updatableCount >= 2 || missingCount >= 2

        return HStack(alignment: .center, spacing: 10) {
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

            if missingCount >= 2 {
                Button {
                    isInstallingMissing = true
                    Task {
                        feedbackMessage = await appState.installAllMissingRuntimes()
                        isInstallingMissing = false
                    }
                } label: {
                    Label(
                        isInstallingMissing ? "Installing…" : "Install Missing (\(missingCount))",
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .disabled(isInstallingMissing || isUpdatingAll || appState.isCheckingRuntimeUpdates)
            }

            if updatableCount >= 2 {
                Button {
                    isUpdatingAll = true
                    Task {
                        feedbackMessage = await appState.updateAllAvailableRuntimes()
                        isUpdatingAll = false
                    }
                } label: {
                    Label(
                        isUpdatingAll ? "Updating…" : "Update All (\(updatableCount))",
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(LarTheme.brandFill)
                .disabled(isUpdatingAll || isInstallingMissing || appState.isCheckingRuntimeUpdates)
            }

            if hasPrimaryBatchAction {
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
                .buttonStyle(.bordered)
                .disabled(appState.isCheckingRuntimeUpdates)
            } else {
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
                        Text("v\(appState.appVersionString)")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        if let appUpdate {
                            appUpdateStatePill(appUpdate.state)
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
        VStack(alignment: .leading, spacing: 10) {
            Text(bannerRuntimeInstalls.count == 1 ? "Active Core Download" : "Active Core Downloads (\(bannerRuntimeInstalls.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(bannerRuntimeInstalls, id: \.key) { item in
                RuntimeProgressInlineView(
                    progress: item.progress,
                    compact: true,
                    onCancel: {
                        appState.cancelRuntimeInstall(id: item.key)
                        feedbackMessage = "Cancelled \(item.progress.displayName)."
                    }
                )
            }
        }
        .padding(14)
        .background(cardBackground)
        .overlay(cardBorder)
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

    private func runtimeIconBadge(systemName: String, active: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(active ? accent.opacity(colorScheme == .dark ? 0.20 : 0.11) : Color.primary.opacity(0.06))
                .frame(width: 36, height: 36)
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? accent : .secondary)
        }
    }

    private func runtimeRow(_ summary: DetectedRuntimeSummary) -> some View {
        let id = summary.runnerID.rawValue
        let updateInfo = appState.runtimeUpdatesByID[id]
        let activeProgress = appState.activeRuntimeInstalls[id]
        let isManagedInstalled: Bool = {
            if case let .ready(_, _, source, _) = summary.status {
                return source == .managed
            }
            return false
        }()
        let isUnsupportedHost: Bool = {
            if case .unsupportedHost = summary.status { return true }
            return false
        }()
        let resolvedPath = summary.runnerID == .nativeMacOS ? nil : summary.status.resolvedPath
        let canManage = activeProgress == nil && isManagedInstalled && managedReinstallableRuntimeID(for: summary.runnerID) != nil
        let canRollbackNow = activeProgress == nil && summary.canRollback && managedRuntimeID(for: summary.runnerID) != nil
        let hasOverflowActions = canManage || canRollbackNow || resolvedPath != nil

        return HStack(alignment: .center, spacing: 14) {
            runtimeIconBadge(systemName: iconName(for: summary.runnerID), active: summary.status.isReady)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(summary.displayName)
                        .font(.subheadline.weight(.semibold))

                    primaryRowStatusPill(
                        status: summary.status,
                        updateState: summary.runnerID == .nativeMacOS ? nil : updateInfo?.state,
                        activeProgress: activeProgress
                    )
                }

                if let activeProgress {
                    runtimeProgressInlineCard(activeProgress, cancelID: id)
                        .padding(.top, 2)
                } else {
                    Text(runtimeMetadataLine(summary: summary, updateInfo: updateInfo))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if activeProgress == nil, let resolvedPath {
                    Text(resolvedPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                if activeProgress == nil, !isUnsupportedHost, let updateInfo {
                    switch updateInfo.state {
                    case .installAvailable(_, .some, _, _):
                        Button("Install") {
                            feedbackMessage = nil
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                        .disabled(appState.isChangingRuntimeLocation)

                    case let .updateAvailable(ver, .some, _, _):
                        Button("Update to \(ver)") {
                            feedbackMessage = nil
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                        .disabled(appState.isChangingRuntimeLocation)

                    case .checkFailed, .manualRecommendation:
                        Button("Retry Check") {
                            Task {
                                await appState.refreshSingleRuntimeUpdateInfo(id: id)
                                feedbackMessage = "Rechecked \(summary.displayName)."
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                    default:
                        EmptyView()
                    }
                }

                if hasOverflowActions {
                    Menu {
                        if canRollbackNow, let rtID = managedRuntimeID(for: summary.runnerID) {
                            Button {
                                Task {
                                    feedbackMessage = await appState.rollbackRuntime(runtimeID: rtID)
                                }
                            } label: {
                                Label("Roll Back to Previous", systemImage: "arrow.uturn.backward")
                            }
                        }

                        if canManage {
                            Button {
                                pendingReinstallTarget = (id: id, name: summary.displayName)
                            } label: {
                                Label("Reinstall…", systemImage: "arrow.clockwise")
                            }
                        }

                        if let resolvedPath {
                            Button {
                                NSWorkspace.shared.selectFile(resolvedPath, inFileViewerRootedAtPath: "")
                            } label: {
                                Label("Reveal in Finder", systemImage: "folder")
                            }
                        }

                        if canManage {
                            Divider()
                            Button(role: .destructive) {
                                pendingUninstallTarget = (id: id, name: summary.displayName)
                            } label: {
                                Label("Uninstall…", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Manage \(summary.displayName)")
                    .accessibilityLabel("Manage \(summary.displayName)")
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
        let isManagedDepot: Bool = {
            if case let .ready(_, _, source, _) = appState.depotDownloaderStatus {
                return source == .managed
            }
            return false
        }()
        let resolvedPath = appState.depotDownloaderStatus.resolvedPath
        let canManage = activeProgress == nil && isManagedDepot
        let hasOverflowActions = canManage || resolvedPath != nil

        return HStack(alignment: .center, spacing: 14) {
            runtimeIconBadge(systemName: "arrow.down.circle", active: appState.depotDownloaderStatus.isReady)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Windows Steam Downloader")
                        .font(.subheadline.weight(.semibold))
                    primaryRowStatusPill(
                        status: appState.depotDownloaderStatus,
                        updateState: updateInfo?.state,
                        activeProgress: activeProgress
                    )
                }

                if let activeProgress {
                    runtimeProgressInlineCard(activeProgress, cancelID: id)
                        .padding(.top, 2)
                } else {
                    Text(depotMetadataLine(updateInfo: updateInfo))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if activeProgress == nil, let resolvedPath {
                    Text(resolvedPath)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                if activeProgress == nil, let updateInfo {
                    switch updateInfo.state {
                    case .installAvailable(_, .some, _, _):
                        Button("Install") {
                            feedbackMessage = nil
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                        .disabled(appState.isChangingRuntimeLocation)

                    case let .updateAvailable(ver, .some, _, _):
                        Button("Update to \(ver)") {
                            feedbackMessage = nil
                            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: id) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .controlSize(.small)
                        .disabled(appState.isChangingRuntimeLocation)

                    case .checkFailed, .manualRecommendation:
                        Button("Retry Check") {
                            Task {
                                await appState.refreshSingleRuntimeUpdateInfo(id: id)
                                feedbackMessage = "Rechecked Windows Steam Downloader."
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                    default:
                        EmptyView()
                    }
                }

                if hasOverflowActions {
                    Menu {
                        if canManage {
                            Button {
                                pendingReinstallTarget = (id: id, name: "Windows Steam Downloader")
                            } label: {
                                Label("Reinstall…", systemImage: "arrow.clockwise")
                            }
                        }
                        if let resolvedPath {
                            Button {
                                NSWorkspace.shared.selectFile(resolvedPath, inFileViewerRootedAtPath: "")
                            } label: {
                                Label("Reveal in Finder", systemImage: "folder")
                            }
                        }
                        if canManage {
                            Divider()
                            Button(role: .destructive) {
                                pendingUninstallTarget = (id: id, name: "Windows Steam Downloader")
                            } label: {
                                Label("Uninstall…", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Manage Windows Steam Downloader")
                    .accessibilityLabel("Manage Windows Steam Downloader")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    /// Single crisp status badge per runtime row (eliminates competing multi-pill clutter).
    @ViewBuilder
    private func primaryRowStatusPill(
        status: RuntimeStatus,
        updateState: RuntimeUpdateState?,
        activeProgress: RuntimeInstallProgress?
    ) -> some View {
        if let activeProgress {
            statusPill(text: "\(activeProgress.operation.activeVerb)…", tone: .accent)
        } else if case let .updateAvailable(ver, .some, _, _) = updateState {
            statusPill(text: "Update \(ver)", tone: .accent)
        } else if case .checking = updateState, !status.isReady {
            statusPill(text: "Checking…", tone: .neutral)
        } else {
            statusBadge(for: status)
        }
    }

    private func runtimeMetadataLine(summary: DetectedRuntimeSummary, updateInfo: RuntimeUpdateInfo?) -> String {
        if summary.runnerID == .nativeMacOS {
            return summary.detail
        }

        switch summary.status {
        case let .ready(version, _, source, _):
            var parts: [String] = []
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                parts.append(trimmed.hasPrefix("v") || trimmed.hasPrefix("macOS") ? trimmed : "v\(trimmed)")
            }
            parts.append(sourceShortLabel(source))
            if let updateState = updateInfo?.state {
                switch updateState {
                case .upToDate:
                    parts.append("Up to date")
                case let .updateAvailable(ver, _, _, _):
                    parts.append("v\(ver) available")
                case .checking:
                    parts.append("Checking for updates…")
                case let .checkFailed(reason):
                    parts.append(reason)
                case let .manualRecommendation(_, _, note):
                    parts.append(note)
                default:
                    break
                }
            }
            return parts.joined(separator: " · ")

        case .missing:
            if let updateState = updateInfo?.state {
                switch updateState {
                case let .installAvailable(ver, _, _, _):
                    return "Latest v\(ver) ready to install directly inside Lar Games."
                case .checking:
                    return "Checking latest release…"
                case let .checkFailed(reason):
                    return reason
                case let .manualRecommendation(_, _, note):
                    return note
                default:
                    break
                }
            }
            return summary.detail

        case .invalidSignature, .unsupportedHost:
            return summary.detail
        }
    }

    private func depotMetadataLine(updateInfo: RuntimeUpdateInfo?) -> String {
        switch appState.depotDownloaderStatus {
        case let .ready(ver, _, source, _):
            var parts: [String] = []
            let trimmed = ver.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                parts.append(trimmed.hasPrefix("v") ? trimmed : "v\(trimmed)")
            }
            parts.append(sourceShortLabel(source))
            if let updateState = updateInfo?.state {
                switch updateState {
                case .upToDate:
                    parts.append("Up to date")
                case let .updateAvailable(latest, _, _, _):
                    parts.append("v\(latest) available")
                case .checking:
                    parts.append("Checking for updates…")
                case let .checkFailed(reason):
                    parts.append(reason)
                case let .manualRecommendation(_, _, note):
                    parts.append(note)
                default:
                    break
                }
            } else {
                parts.append("Downloads Windows Steam games inside Lar Games")
            }
            return parts.joined(separator: " · ")

        case .missing:
            if let updateState = updateInfo?.state {
                switch updateState {
                case let .installAvailable(ver, _, _, _):
                    return "Latest v\(ver) ready to install · Required for downloading Windows Steam games."
                case .checking:
                    return "Checking latest release…"
                case let .checkFailed(reason):
                    return reason
                case let .manualRecommendation(_, _, note):
                    return note
                default:
                    break
                }
            }
            return "Installs automatically when you download a Windows Steam game."

        case let .invalidSignature(detail):
            return detail
        case let .unsupportedHost(reason):
            return reason
        }
    }

    private func sourceShortLabel(_ source: RuntimeSource) -> String {
        switch source {
        case .managed: return appState.paths.isUsingCustomRuntimesRoot ? "Custom Location" : "Managed by Lar Games"
        case .systemApplication: return "/Applications"
        case .externalProtium: return "Protium"
        case .builtin: return "Built-in"
        }
    }

    @ViewBuilder
    private func appUpdateStatePill(_ state: RuntimeUpdateState) -> some View {
        switch state {
        case .upToDate:
            statusPill(text: "Up to Date", tone: .ready)
        case let .updateAvailable(ver, _, _, _):
            statusPill(text: "Update \(ver)", tone: .accent)
        case .checking:
            statusPill(text: "Checking…", tone: .neutral)
        case let .checkFailed(msg):
            if msg.lowercased().contains("no published") {
                statusPill(text: "Development Build", tone: .neutral)
            } else {
                statusPill(text: "Check Failed", tone: .warning)
            }
        default:
            EmptyView()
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
        case .windowsProton: return "proton-arm64"
        case .retroArch: return "retroarch"
        case .ppsspp: return "ppsspp"
        case .dolphin: return "dolphin"
        case .switchMetal: return "switch-metal"
        case .nativeMacOS: return nil
        }
    }

    private func managedRuntimeID(for runner: RunnerID) -> String? {
        switch runner {
        case .windowsProton: return "proton-arm64"
        case .retroArch: return "retroarch"
        case .ppsspp: return "ppsspp"
        case .dolphin: return "dolphin"
        case .switchMetal: return "switch-metal"
        case .nativeMacOS: return nil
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

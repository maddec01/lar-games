import AppKit
import LarGamesCore
import SwiftUI

/// What plays the library's games: the app and this Mac, PC runtimes, installed emulators, and optional Apple Silicon
/// native emulator suggestions per console.
struct RuntimesView: View {
    @Bindable var appState: AppState
    @State private var feedbackMessage: String?
    @State private var pendingUninstallTarget: (id: String, name: String)?
    @State private var pendingReinstallTarget: (id: String, name: String)?
    @State private var isUpdatingAll = false
    @State private var selectedConsoleFilter: PlatformSystem? = nil

    private static let depotDownloaderID = "depotdownloader-arm64"

    private var coreInstalls: [RuntimeInstall] {
        appState.runtimeInstalls.filter { $0.id.hasPrefix("retroarch-core:") }
    }

    private var emulatedConsoles: [PlatformSystem] {
        PlatformSystem.allCases.filter { $0.isEmulated && $0 != .other }
    }

    /// A runtime or tool as its row shows it.
    private struct Item: Identifiable {
        let id: String
        let runnerID: RunnerID?
        let name: String
        let symbol: String
        let status: RuntimeStatus
        let detail: String
        var scopeTag: String? = nil
        var isRecommended = false
        var isSystemDefault = false
        var isBuiltIn = false
        var reinstallableID: String?
        var rollbackID: String?
        var releasesPageURL: URL? = nil
        var isExternalOnly = false
    }

    private var pcRuntimes: [Item] {
        appState.runtimeSummaries
            .filter { !$0.runnerID.isEmulator }
            .map { summary in
                Item(
                    id: summary.runnerID.rawValue,
                    runnerID: summary.runnerID,
                    name: summary.displayName,
                    symbol: summary.runnerID.symbolName,
                    status: summary.status,
                    detail: summary.detail,
                    isBuiltIn: summary.runnerID == .nativeMacOS,
                    reinstallableID: summary.runnerID.managedRuntimeID,
                    rollbackID: summary.canRollback ? summary.runnerID.managedRuntimeID : nil
                )
            }
    }

    private var installedEmulators: [Item] {
        appState.runtimeSummaries
            .filter { $0.runnerID.isEmulator && ($0.status.isReady || appState.activeRuntimeInstalls[$0.runnerID.rawValue] != nil) }
            .map { summary in
                let suggestion = EmulatorSuggestionCatalog.suggestion(for: summary.runnerID)
                return Item(
                    id: summary.runnerID.rawValue,
                    runnerID: summary.runnerID,
                    name: summary.displayName,
                    symbol: summary.runnerID.symbolName,
                    status: summary.status,
                    detail: summary.detail,
                    scopeTag: suggestion?.scopeSummary,
                    reinstallableID: summary.runnerID.managedRuntimeID,
                    rollbackID: summary.canRollback ? summary.runnerID.managedRuntimeID : nil,
                    releasesPageURL: suggestion?.releasesPageURL,
                    isExternalOnly: isExternalOnly(suggestion)
                )
            }
    }

    private var suggestedEmulators: [Item] {
        let summariesByID = Dictionary(uniqueKeysWithValues: appState.runtimeSummaries.map { ($0.runnerID, $0) })
        if let console = selectedConsoleFilter {
            let activeDefault = appState.resolvedRunnerID(for: console)
            return EmulatorSuggestionCatalog.options(for: console).map { option in
                let suggestion = option.suggestion
                let summary = summariesByID[suggestion.runnerID]
                let status = summary?.status ?? .missing(guidance: suggestion.tagline)
                return Item(
                    id: suggestion.runnerID.rawValue,
                    runnerID: suggestion.runnerID,
                    name: suggestion.displayName,
                    symbol: suggestion.runnerID.symbolName,
                    status: status,
                    detail: option.note,
                    scopeTag: suggestion.scopeSummary,
                    isRecommended: option.isRecommended,
                    isSystemDefault: activeDefault == suggestion.runnerID,
                    reinstallableID: suggestion.managedRuntimeID,
                    rollbackID: (summary?.canRollback == true) ? suggestion.managedRuntimeID : nil,
                    releasesPageURL: suggestion.releasesPageURL,
                    isExternalOnly: isExternalOnly(suggestion)
                )
            }
        }
        return EmulatorSuggestionCatalog.allSuggestions
            .filter { suggestion in
                let ready = summariesByID[suggestion.runnerID]?.status.isReady ?? false
                let installing = appState.activeRuntimeInstalls[suggestion.runnerID.rawValue] != nil
                return !ready && !installing
            }
            .map { suggestion in
                let summary = summariesByID[suggestion.runnerID]
                let status = summary?.status ?? .missing(guidance: suggestion.tagline)
                return Item(
                    id: suggestion.runnerID.rawValue,
                    runnerID: suggestion.runnerID,
                    name: suggestion.displayName,
                    symbol: suggestion.runnerID.symbolName,
                    status: status,
                    detail: suggestion.tagline,
                    scopeTag: suggestion.scopeSummary,
                    reinstallableID: suggestion.managedRuntimeID,
                    rollbackID: (summary?.canRollback == true) ? suggestion.managedRuntimeID : nil,
                    releasesPageURL: suggestion.releasesPageURL,
                    isExternalOnly: isExternalOnly(suggestion)
                )
            }
    }

    private func isExternalOnly(_ suggestion: EmulatorSuggestion?) -> Bool {
        guard let suggestion else { return false }
        if case .externalReleasesPage = suggestion.upstreamSource { return true }
        return false
    }

    var body: some View {
        LarPage {
            if let feedbackMessage {
                LarNotice(.info, feedbackMessage) { Button("Dismiss") { self.feedbackMessage = nil } }
            }
            appAndMac
            if !coreInstalls.isEmpty {
                VStack(alignment: .leading, spacing: LarSpacing.standard) {
                    LarSectionHeader(
                        coreInstalls.count == 1 ? "Active Core Download" : "Active Core Downloads (\(coreInstalls.count))"
                    )
                    LarRowGroup {
                        ForEach(coreInstalls) { install in
                            RuntimeProgressView(progress: install.progress, showsName: true) {
                                appState.cancelRuntimeInstall(id: install.id)
                                feedbackMessage = "Cancelled \(install.progress.displayName)."
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                LarSectionHeader("System and PC Runtimes")
                LarRowGroup(dividerInset: 64) {
                    ForEach(pcRuntimes) { row($0) }
                    row(
                        Item(
                            id: Self.depotDownloaderID,
                            runnerID: nil,
                            name: "Windows Steam Downloader",
                            symbol: "arrow.down.circle",
                            status: appState.depotDownloaderStatus,
                            detail: depotDetailText,
                            reinstallableID: Self.depotDownloaderID
                        )
                    )
                    HStack(spacing: LarSpacing.standard) {
                        LarIconTile(systemImage: "checklist")
                        VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                            Text("Compatibility Profiles").font(.callout.weight(.semibold))
                            Text("Ready-made launch settings for \(CompatibilityProfileStore.defaultBundledProfiles.count) games.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !installedEmulators.isEmpty {
                VStack(alignment: .leading, spacing: LarSpacing.standard) {
                    LarSectionHeader(
                        "Installed Emulators",
                        subtitle: "Apple Silicon native emulators detected on this Mac or installed by your choice."
                    )
                    LarRowGroup(dividerInset: 64) {
                        ForEach(installedEmulators) { row($0) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: LarSpacing.standard) {
                LarSectionHeader(
                    "Suggested Apple Silicon Emulators",
                    subtitle: "Optional third-party native emulators. Lar Games never bundles or auto-installs emulators — pick what you want for each console."
                ) {
                    Picker("Console", selection: $selectedConsoleFilter) {
                        Text("All Consoles").tag(PlatformSystem?.none)
                        Divider()
                        ForEach(emulatedConsoles) { console in
                            Text(console.displayName).tag(PlatformSystem?.some(console))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 210)
                }
                if suggestedEmulators.isEmpty {
                    Text("Every suggested emulator is already installed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    LarRowGroup(dividerInset: 64) {
                        ForEach(suggestedEmulators) { row($0, consoleContext: selectedConsoleFilter) }
                    }
                }
            }
            storage
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                let updatableCount = appState.updatableRuntimeIDs.count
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
                    .disabled(isUpdatingAll || appState.isCheckingRuntimeUpdates || appState.isChangingRuntimeLocation)
                }
                Button("Check for Updates", systemImage: "arrow.triangle.2.circlepath") {
                    Task {
                        await appState.checkAllRuntimeAndAppUpdates()
                        feedbackMessage = "Checked for updates."
                    }
                }
                .disabled(appState.isCheckingRuntimeUpdates)
                .help(
                    appState.lastRuntimeUpdateCheckAt.map {
                        "Check for Updates. Last checked \($0.formatted(date: .abbreviated, time: .shortened))."
                    } ?? "Check for Updates"
                )
            }
            CouchModeToolbarItem(appState: appState)
        }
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

    // MARK: - App and Mac

    private var appAndMac: some View {
        let host = appState.hostCapabilities
        let update = appState.runtimeUpdatesByID["lar-games-app"]
        return LarRowGroup(dividerInset: 64) {
            HStack(spacing: LarSpacing.standard) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text("Lar Games \(appState.appVersionString)").font(.callout.weight(.semibold))
                    Text(appUpdateCaption(update)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: LarSpacing.standard)
                if let update {
                    if case let .updateAvailable(_, _, pageURL?, _) = update.state {
                        Button("View Release") { NSWorkspace.shared.open(pageURL) }
                            .buttonStyle(.borderedProminent)
                            .tint(LarTheme.brandFill)
                            .controlSize(.small)
                    } else {
                        updateTag(update)
                    }
                }
            }
            HStack(spacing: LarSpacing.standard) {
                LarIconTile(systemImage: "macbook")
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text(
                        "\(host.isAppleSilicon ? "Apple Silicon" : "Unsupported") Mac · macOS \(host.macOSMajorVersion).\(host.macOSMinorVersion)"
                    )
                    .font(.callout.weight(.semibold))
                    Text(
                        !host.supportsNativeAndEmulators
                            ? "Lar Games needs macOS 26 or later on Apple silicon."
                            : host.supportsWindowsARM64Runtime
                                ? "Plays Mac, Apple Silicon emulated, and Windows games."
                                : "Plays Mac and Apple Silicon emulated games. Windows games need macOS 27 or later."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: LarSpacing.standard)
                if host.supportsNativeAndEmulators {
                    LarTag("Ready", tint: LarColor.success)
                } else {
                    LarTag("Unsupported", tint: LarColor.warning)
                }
            }
        }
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

    // MARK: - Rows

    private func row(_ item: Item, consoleContext: PlatformSystem? = nil) -> some View {
        let update = appState.runtimeUpdatesByID[item.id]
        let progress = appState.activeRuntimeInstalls[item.id]
        return HStack(spacing: LarSpacing.standard) {
            LarIconTile(systemImage: item.symbol, tint: item.status.isReady ? LarColor.accent : .secondary)
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                HStack(spacing: LarSpacing.related) {
                    Text(item.name).font(.callout.weight(.semibold)).larSingleLine()
                    if item.isRecommended {
                        LarTag("Recommended", tint: LarColor.accent)
                    }
                    if item.isSystemDefault, consoleContext != nil {
                        LarTag("Default", tint: LarColor.success)
                    }
                    if let scope = item.scopeTag {
                        LarTag(scope)
                    }
                    primaryRowTag(item: item, update: update, progress: progress)
                }
                if let progress {
                    RuntimeProgressView(progress: progress) {
                        appState.cancelRuntimeInstall(id: item.id)
                        feedbackMessage = "Cancelled \(progress.displayName)."
                    }
                    .padding(.top, LarSpacing.compact)
                } else {
                    Text(metadataLine(item, update: update))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.isBuiltIn, let path = item.status.resolvedPath {
                        Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                    }
                }
            }
            Spacer(minLength: LarSpacing.standard)
            if progress == nil {
                HStack(spacing: LarSpacing.related) {
                    if let consoleContext, let rid = item.runnerID, !item.isSystemDefault {
                        Button("Set Default") {
                            appState.setPreferredEmulator(rid, for: consoleContext)
                            feedbackMessage = "\(item.name) is now the default for \(consoleContext.displayName)."
                        }
                        .controlSize(.small)
                    }
                    mainAction(item, update: update)
                    if !item.isBuiltIn { moreMenu(item) }
                }
            }
        }
    }

    @ViewBuilder
    private func primaryRowTag(item: Item, update: RuntimeUpdateInfo?, progress: RuntimeInstallProgress?) -> some View {
        if let progress {
            LarTag("\(progress.operation.activeVerb)…", tint: LarColor.accent)
        } else if !item.isBuiltIn, case let .updateAvailable(version, .some, _, _) = update?.state {
            LarTag("Update \(version)", tint: LarColor.accent)
        } else if !item.isBuiltIn, case .checking = update?.state, !item.status.isReady {
            LarTag("Checking…")
        } else if item.runnerID?.isEmulator == true && !item.status.isReady {
            LarTag("Optional")
        } else {
            statusTag(item.status)
        }
    }

    private func metadataLine(_ item: Item, update: RuntimeUpdateInfo?) -> String {
        if item.isBuiltIn { return item.detail }
        switch item.status {
        case let .ready(version, path, source, _):
            var parts = [sourceLabel(source, version: version, path: path)]
            if let state = update?.state {
                switch state {
                case .upToDate: parts.append("Up to date")
                case let .updateAvailable(latest, _, _, _): parts.append("v\(latest) available")
                case .checking: parts.append("Checking for updates…")
                case let .checkFailed(reason): parts.append(reason)
                case let .manualRecommendation(_, _, note): parts.append(note)
                default: break
                }
            }
            return parts.joined(separator: " · ")
        case .missing:
            if let state = update?.state {
                switch state {
                case let .installAvailable(version, _, _, _):
                    return "\(item.detail) · Latest v\(version) ready to install in-app."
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
            return item.detail
        case .invalidSignature, .unsupportedHost:
            return item.detail
        }
    }

    @ViewBuilder
    private func mainAction(_ item: Item, update: RuntimeUpdateInfo?) -> some View {
        if !item.status.isUnsupportedHost {
            if let update {
                switch update.state {
                case .installAvailable(_, .some, _, _):
                    installButton("Install", item)
                case let .updateAvailable(version, .some, _, _):
                    installButton("Update to \(version)", item)
                case let .manualRecommendation(_, pageURL, _):
                    Button("Official Releases…") {
                        NSWorkspace.shared.open(pageURL)
                    }
                    .controlSize(.small)
                case .checkFailed:
                    Button("Retry Check") {
                        Task {
                            await appState.refreshSingleRuntimeUpdateInfo(id: item.id)
                            feedbackMessage = "Rechecked \(item.name)."
                        }
                    }
                    .controlSize(.small)
                default:
                    EmptyView()
                }
            } else if !item.status.isReady, item.runnerID?.isEmulator == true {
                if item.isExternalOnly, let url = item.releasesPageURL {
                    Button("Official Releases…") {
                        NSWorkspace.shared.open(url)
                    }
                    .controlSize(.small)
                } else {
                    installButton("Install", item)
                }
            }
        }
    }

    private func installButton(_ title: String, _ item: Item) -> some View {
        Button(title) {
            feedbackMessage = nil
            Task { feedbackMessage = await appState.installOrUpdateRuntime(id: item.id) }
        }
        .buttonStyle(.borderedProminent)
        .tint(LarTheme.brandFill)
        .controlSize(.small)
        .disabled(appState.isChangingRuntimeLocation)
    }

    @ViewBuilder
    private func moreMenu(_ item: Item) -> some View {
        let path = item.status.resolvedPath
        let isManaged = item.status.isManaged && item.reinstallableID != nil
        if path != nil || isManaged || item.rollbackID != nil || item.releasesPageURL != nil {
            Menu("More", systemImage: "ellipsis") {
                if let url = item.releasesPageURL {
                    Button("Open Official Releases…") { NSWorkspace.shared.open(url) }
                }
                if let path {
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") }
                }
                if let rollbackID = item.rollbackID {
                    Button("Roll Back to Previous Version") {
                        Task { feedbackMessage = await appState.rollbackRuntime(runtimeID: rollbackID) }
                    }
                }
                if isManaged {
                    Divider()
                    Button("Reinstall…") { pendingReinstallTarget = (id: item.id, name: item.name) }
                    Button("Uninstall…", role: .destructive) { pendingUninstallTarget = (id: item.id, name: item.name) }
                }
            }
            .labelStyle(.iconOnly)
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
    }

    @ViewBuilder
    private func statusTag(_ status: RuntimeStatus) -> some View {
        switch status {
        case let .ready(_, _, source, isVerified):
            LarTag(isVerified ? "Verified" : source == .builtin ? "Built In" : "Installed", tint: LarColor.success)
        case .missing: LarTag("Not Installed", tint: LarColor.warning)
        case .invalidSignature: LarTag("Verification Failed", tint: LarColor.critical)
        case .unsupportedHost: LarTag("Unsupported on This Mac", tint: LarColor.warning)
        }
    }

    @ViewBuilder
    private func updateTag(_ update: RuntimeUpdateInfo) -> some View {
        switch update.state {
        case .upToDate: LarTag("Up to Date")
        case let .installedUnknownVersion(version, _), let .installAvailable(version, _, _, _):
            LarTag("Latest \(version)")
        case let .updateAvailable(version, _, _, _): LarTag("Update \(version)", tint: LarColor.accent)
        case let .manualRecommendation(version?, _, _):
            let isOutdated = update.installedVersion.map { RuntimeUpdateService.isNewerVersion(version, than: $0) } ?? false
            LarTag(isOutdated ? "Update \(version)" : "Latest \(version)", tint: isOutdated ? LarColor.accent : .secondary)
        case .checking: LarTag("Checking…")
        case let .checkFailed(reason):
            if reason.lowercased().contains("no published") {
                LarTag("No Releases Yet")
            } else {
                LarTag("Check Failed", tint: LarColor.warning).help(reason)
            }
        case .manualRecommendation, .unchecked: EmptyView()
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

    private func sourceLabel(_ source: RuntimeSource, version: String, path: String) -> String {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = trimmed.isEmpty ? "" : " · \(trimmed)"
        switch source {
        case .externalProtium: return trimmed.isEmpty ? "Protium" : trimmed
        case .managed: return (appState.paths.isUsingCustomRuntimesRoot ? "Custom Location" : "Managed") + suffix
        case .systemApplication:
            guard path.hasPrefix("/Applications/") || path.contains("/Applications/") else {
                return trimmed.isEmpty ? path : trimmed
            }
            return "/Applications" + suffix
        case .builtin: return trimmed.isEmpty ? "Built-in" : trimmed
        }
    }

    // MARK: - Storage

    private var storage: some View {
        let isCustom = appState.paths.isUsingCustomRuntimesRoot
        let isAvailable = appState.paths.isCustomRuntimesRootAvailable
        let path = appState.paths.customRuntimesRoot?.path ?? appState.paths.runtimesDirectory.path
        return VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("Storage")
            LarRowGroup {
                HStack(spacing: LarSpacing.standard) {
                    LarIconTile(
                        systemImage: isCustom ? "externaldrive.fill" : "internaldrive.fill",
                        tint: isCustom && !isAvailable ? LarColor.warning : LarColor.accent
                    )
                    VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                        HStack(spacing: LarSpacing.related) {
                            Text(isCustom ? "Your Folder" : "This Mac").font(.callout.weight(.semibold))
                            if isCustom, !isAvailable { LarTag("Unavailable", tint: LarColor.warning) }
                        }
                        Text(
                            !isCustom
                                ? "Runtimes and cores you install are kept on this Mac."
                                : isAvailable
                                    ? "New runtimes and cores are installed here. Ones in the previous location aren’t moved or used."
                                    : "Reconnect the drive, or switch back to this Mac."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(path)
                    }
                    Spacer(minLength: LarSpacing.standard)
                    Button("Choose Location…", action: chooseLocation)
                        .controlSize(.small)
                        .disabled(!appState.canChangeRuntimeLocation)
                        .help(
                            appState.canChangeRuntimeLocation
                                ? "Choose where managed runtimes are stored"
                                : "Finish or cancel active runtime downloads before changing location."
                        )
                    if isCustom {
                        Button("Use This Mac") {
                            Task {
                                feedbackMessage = await appState.setCustomRuntimesRoot(nil)
                                    ?? "Runtimes and cores are kept on this Mac again."
                            }
                        }
                        .controlSize(.small)
                        .disabled(!appState.canChangeRuntimeLocation)
                    }
                }
            }
        }
    }

    private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Location"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            feedbackMessage = await appState.setCustomRuntimesRoot(url.path)
                ?? appState.inspectPortableFolder(at: url).summaryText
        }
    }
}

private extension RuntimeStatus {
    var isManaged: Bool {
        if case .ready(_, _, .managed, _) = self { true } else { false }
    }

    var isUnsupportedHost: Bool {
        if case .unsupportedHost = self { true } else { false }
    }
}

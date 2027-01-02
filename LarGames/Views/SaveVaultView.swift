import AppKit
import LarGamesCore
import SwiftUI

struct SaveRootStatusViewModel: Identifiable, Sendable, Equatable {
    let id: String
    let rootID: String
    let path: String
    let isolation: SaveIsolationMode
    let isUnscopedShared: Bool
    let isMounted: Bool
    let existsOnDisk: Bool
    let note: String?
}

struct SnapshotRowViewModel: Identifiable, Equatable {
    var id: String { snapshot.id }
    let snapshot: SaveSnapshotRecord
    let hasUnavailableRoot: Bool
    let isConsumedPreRestore: Bool
}

/// Every game's save snapshots: the games beside the one selected, with where it saves and what can be restored.
struct SaveVaultView: View {
    @Bindable var appState: AppState

    @State private var games: [LibraryGame] = []
    @State private var selectedGameID: String?
    @State private var resolvedPlan: ResolvedSavePlan?
    @State private var rootStatuses: [SaveRootStatusViewModel] = []
    @State private var snapshotRows: [SnapshotRowViewModel] = []
    @State private var pendingRestoreTarget: SaveSnapshotRecord?
    @State private var confirmingUndo = false

    private var selectedGame: LibraryGame? {
        games.first { $0.id == selectedGameID } ?? games.first
    }

    private func isGameLocked(_ gameID: String) -> Bool {
        appState.globalVaultRecoveryBarrier != nil
            || appState.activeSessionsByGameID[gameID] != nil
            || appState.pendingRecoveryLockedGameIDs.contains(gameID)
            || appState.sharedLockedGameIDs.contains(gameID)
    }

    private var activeLoadKey: String {
        "\(selectedGame?.id ?? "none")|\(appState.saveVaultRefreshToken)"
    }

    private struct ListKey: Equatable {
        let library: Int
        let counts: [String: SaveSnapshotCountSummary]
    }

    var body: some View {
        Group {
            if appState.library.all.isEmpty, appState.saveSnapshotCountsByGameID.isEmpty {
                ContentUnavailableView(
                    "No Games Yet", systemImage: "externaldrive",
                    description: Text("Add your Steam library or a folder of games to keep their saves.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    gameList.frame(width: 260)
                    Divider().ignoresSafeArea()
                    detail
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { locationMenu }
            CouchModeToolbarItem(appState: appState)
        }
        .onChange(
            of: ListKey(library: appState.library.revision, counts: appState.saveSnapshotCountsByGameID), initial: true
        ) {
            sortGames()
        }
        .task {
            // Opened from a game, the vault starts at that game.
            if selectedGameID == nil { selectedGameID = appState.selectedGame?.id ?? games.first?.id }
            await appState.refreshSaveVaultSummary()
        }
        .task(id: activeLoadKey) {
            // Cleared first, so one game's snapshots never show beside another's name while they load.
            pendingRestoreTarget = nil
            resolvedPlan = nil
            rootStatuses = []
            snapshotRows = []
            guard let game = selectedGame else { return }
            await loadSelectedGameState(game)
        }
        .alert(
            pendingRestoreTarget?.trigger == .preRestore ? "Undo Previous Restore?" : "Restore Snapshot?",
            isPresented: Binding(
                get: { pendingRestoreTarget != nil },
                set: { if !$0 { pendingRestoreTarget = nil } }
            ),
            presenting: pendingRestoreTarget
        ) { target in
            Button("Cancel", role: .cancel) {
                pendingRestoreTarget = nil
            }
            Button(target.trigger == .preRestore ? "Undo Restore" : "Restore") {
                guard let game = selectedGame, target.gameID == game.id else {
                    pendingRestoreTarget = nil
                    return
                }
                let snap = target
                pendingRestoreTarget = nil
                Task {
                    await appState.restoreSaveSnapshot(snap, for: game)
                    await loadSelectedGameState(game)
                }
            }
        } message: { target in
            if target.trigger == .preRestore {
                Text("Reverts only the files changed by the restore from \(target.createdAt.formatted(date: .abbreviated, time: .shortened)) and keeps anything you've modified since.")
            } else {
                let sharedWarn = (resolvedPlan?.hasUnscopedSharedRoot == true)
                    ? " Because this emulator shares one save folder across games, restoring may affect other games in the same folder (extra files won't be removed)."
                    : ""
                let fileWord = target.fileCount == 1 ? "file" : "files"
                Text("Lar Games will back up your current saves first, then restore \(target.fileCount) \(fileWord) from \(target.createdAt.formatted(date: .abbreviated, time: .shortened)). In dedicated save folders, files added since this snapshot will be removed.\(sharedWarn)")
            }
        }
        .alert("Undo Last Restore?", isPresented: $confirmingUndo) {
            Button("Cancel", role: .cancel) {}
            Button("Undo Restore") {
                guard let game = selectedGame else { return }
                Task {
                    await appState.undoLastRestore(for: game)
                    await loadSelectedGameState(game)
                }
            }
        } message: {
            Text("Reverts the files changed by your last restore, removes files it added if unchanged, and keeps anything you've modified since.")
        }
    }

    /// Games with snapshots first, then the installed ones, each by title. Snapshots stay within reach whoever is signed
    /// in, so a game the other pages hide is here while it has any.
    private func sortGames() {
        let counts = appState.saveSnapshotCountsByGameID
        func rank(_ game: LibraryGame) -> (Int, Int) { (counts[game.id]?.count ?? 0, game.isInstalled ? 1 : 0) }
        let hidden = appState.games.filter { counts[$0.id] != nil && !appState.library.isVisible($0.id) }
        games = (appState.library.all + hidden).enumerated()
            .sorted { lhs, rhs in
                let (left, right) = (rank(lhs.element), rank(rhs.element))
                return left == right ? lhs.offset < rhs.offset : left > right
            }
            .map(\.element)
    }

    /// Loads snapshots, resolves save roots, checks filesystem availability, and decodes manifests OFF the main actor
    /// so `SaveVaultView.body` performs zero synchronous disk I/O or JSON decoding.
    private func loadSelectedGameState(_ game: LibraryGame) async {
        await appState.loadSaveSnapshots(for: game.id)
        let plan = await appState.resolveSavePlan(for: game)
        let statuses = await appState.inspectSaveRootsOffMain(for: plan)
        let rawSnaps = appState.saveSnapshotsByGameID[game.id] ?? []
        let rows = await Task.detached(priority: .userInitiated) {
            var consumedIDs: Set<String> = []
            var decodedByID: [String: SaveSnapshotManifest] = [:]
            for snap in rawSnaps {
                if let manifest = snap.decodedManifest {
                    decodedByID[snap.id] = manifest
                    if snap.trigger == .undo, let uid = manifest.undidRestoreID {
                        consumedIDs.insert(uid)
                    }
                }
            }
            return rawSnaps.map { snap in
                let manifest = decodedByID[snap.id]
                let hasUnavailable = manifest?.roots.contains(where: { $0.status == .unavailable }) ?? false
                let isConsumed = snap.trigger == .preRestore
                    && (manifest?.undoWriteSet.map { consumedIDs.contains($0.sourceRestoreID) } ?? false)
                return SnapshotRowViewModel(
                    snapshot: snap,
                    hasUnavailableRoot: hasUnavailable,
                    isConsumedPreRestore: isConsumed
                )
            }
        }.value

        guard !Task.isCancelled, selectedGame?.id == game.id else { return }
        resolvedPlan = plan
        rootStatuses = statuses
        snapshotRows = rows
    }

    // MARK: - Location

    private var locationMenu: some View {
        let stats = appState.saveVaultStats
        return Menu("Vault Location", systemImage: "externaldrive") {
            Section((stats.vaultPath as NSString).abbreviatingWithTildeInPath) {
                Button("Choose Location…") { pickCustomVaultFolder() }
                Button("Use iCloud Drive") { Task { await appState.useICloudSaveVault() } }
                if appState.customSaveVaultPath != nil {
                    Button(appState.paths.isUsingCustomStorageRoot ? "Use App Storage Location" : "Use This Mac") {
                        Task { await appState.useDefaultLocalSaveVault() }
                    }
                }
            }
            .disabled(appState.isPerformingSaveVaultOp)
            Button("Show in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: stats.vaultPath)
            }
            .disabled(!stats.isAvailable)
        }
        .help("Vault Location")
    }

    private var vaultStatus: some View {
        let stats = appState.saveVaultStats
        return HStack(spacing: LarSpacing.related) {
            Image(systemName: stats.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(stats.isAvailable ? LarColor.success : LarColor.warning)
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                Text(stats.isAvailable ? "Vault available" : "Vault unavailable").font(.callout.weight(.medium))
                Text(
                    "\(stats.blobCount == 1 ? "1 file" : "\(stats.blobCount) files") · \(AppState.formatByteCount(stats.totalBytes))"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LarSpacing.control)
        .padding(.vertical, LarSpacing.standard)
        .help(stats.vaultPath)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Games

    private var gameList: some View {
        List(games, selection: $selectedGameID) { game in
            let count = appState.saveSnapshotCountsByGameID[game.id]?.count ?? 0
            HStack(spacing: LarSpacing.standard) {
                LarPlatformTile(system: game.game.platformSystem, size: 30)
                VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                    Text(verbatim: game.game.title).larSingleLine()
                    Text(count == 0 ? "No snapshots" : count == 1 ? "1 snapshot" : "\(count) snapshots")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isGameLocked(game.id) {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).help("Saves are locked")
                }
            }
            .padding(.vertical, LarSpacing.compact)
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                vaultStatus
            }
            .background(LarColor.background)
        }
    }

    // MARK: - Detail

    private var detail: some View {
        LarPage(maxWidth: 820, spacing: LarSpacing.spacious) {
            vaultNotices
            if let game = selectedGame {
                let isLocked = isGameLocked(game.id)
                header(game, isLocked: isLocked)
                gameNotices(game)
                snapshots(isLocked: isLocked)
                locations
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ game: LibraryGame, isLocked: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LarSpacing.control) {
                title(game)
                Spacer(minLength: LarSpacing.standard)
                actions(game, isLocked: isLocked)
            }
            VStack(alignment: .leading, spacing: LarSpacing.control) {
                title(game)
                actions(game, isLocked: isLocked)
            }
        }
    }

    private func title(_ game: LibraryGame) -> some View {
        HStack(spacing: LarSpacing.control) {
            GameCoverView(
                game: game, width: 56, height: 80, cacheRoot: appState.paths.artworkCacheDirectory,
                allowsRemoteSteamCover: game.game.source == .steam
            )
            VStack(alignment: .leading, spacing: LarSpacing.compact) {
                Button { appState.open(game) } label: {
                    HStack(spacing: LarSpacing.compact) {
                        Text(verbatim: game.game.title).font(.title2.weight(.bold)).lineLimit(2)
                        Image(systemName: "chevron.forward")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Open \(game.game.title)")
                Text(game.game.platformSystem.displayName).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func actions(_ game: LibraryGame, isLocked: Bool) -> some View {
        HStack(spacing: LarSpacing.standard) {
            Button(appState.isPerformingSaveVaultOp ? "Working…" : "Back Up Now", systemImage: "externaldrive.badge.plus") {
                Task {
                    await appState.createManualSaveSnapshot(for: game)
                    await loadSelectedGameState(game)
                }
            }
            .buttonStyle(LarPrimaryActionStyle())
            .disabled(isLocked || appState.isPerformingSaveVaultOp || rootStatuses.isEmpty)
            Button("Undo Last Restore", systemImage: "arrow.uturn.backward") { confirmingUndo = true }
                .buttonStyle(LarGlassCircleStyle())
                .disabled(
                    appState.undoAvailableByGameID[game.id] != true || isLocked || appState.isPerformingSaveVaultOp
                )
                .help("Undo Last Restore")
        }
        .fixedSize()
    }

    // MARK: - Notices

    @ViewBuilder
    private var vaultNotices: some View {
        if appState.corruptedRecoveryJournalCount > 0 || appState.globalVaultRecoveryBarrier != nil {
            LarNotice(
                .critical, "Save recovery isn’t finished",
                message: appState.globalVaultRecoveryBarrier
                    ?? "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
            ) {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([appState.paths.restoreRecoveryDirectory])
                }
                Button("Try Again") { Task { await appState.retryPendingVaultPromotions() } }
            }
        }
        if !appState.pendingLocalUndos.isEmpty {
            let count = appState.pendingLocalUndos.count
            LarNotice(
                .warning, count == 1 ? "1 backup is waiting to sync" : "\(count) backups are waiting to sync",
                message: "They were kept before a restore. Undo already works without the vault."
            ) {
                Button("Sync Now") { Task { await appState.retryPendingVaultPromotions() } }
            }
        }
        if let message = appState.saveVaultStatusMessage {
            LarNotice(.info, message) { Button("Dismiss") { appState.saveVaultStatusMessage = nil } }
        }
    }

    @ViewBuilder
    private func gameNotices(_ game: LibraryGame) -> some View {
        let isDirect = appState.pendingRecoveryLockedGameIDs.contains(game.id)
        if isDirect || appState.sharedPendingRecoveryGameIDs.contains(game.id) {
            LarNotice(
                .warning, "Pending Save Recovery",
                message: isDirect
                    ? "A restore was interrupted. Your previous saves are backed up, and this game is paused until recovery finishes. Reconnect the save drive, then try again."
                    : "Save recovery is pending for another game sharing this save folder. Reconnect the save drive, then try again."
            ) {
                Button("Try Again") { Task { await appState.retryPendingVaultPromotions() } }
            }
        } else if appState.activeSessionsByGameID[game.id] != nil || appState.sharedLockedGameIDs.contains(game.id) {
            LarNotice(
                .warning, "Saves Locked While Playing",
                message: "Snapshots and restores are paused while this game (or another game sharing its save folder) is running."
            )
        }
        if let plan = resolvedPlan {
            if plan.hasUnscopedSharedRoot {
                LarNotice(
                    .warning, "Shared Save Folder",
                    message: "This emulator stores saves for multiple games in one folder. Restoring a snapshot may affect other games in the same folder, so extra files won't be removed."
                )
            }
            if !plan.unsupportedRegistryPaths.isEmpty {
                LarNotice(
                    .warning, "Windows Registry Saves Not Included",
                    message: "This game also stores data in the Windows Registry, which Save Vault doesn't back up: \(plan.unsupportedRegistryPaths.joined(separator: ", "))."
                )
            }
            if plan.usesSteamCloud {
                LarNotice(
                    .info, "Steam Cloud Supported",
                    message: "Save Vault keeps its own local snapshots. If Steam Cloud is enabled for this game, Steam may ask whether to keep your local or cloud saves after a restore."
                )
            }
        }
    }

    // MARK: - Locations

    private var locations: some View {
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("Save Locations")
            if rootStatuses.isEmpty {
                Text("No save locations found yet. If this game saves somewhere else, add the folder in its Game Options.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                LarRowGroup(dividerInset: 64) {
                    ForEach(rootStatuses) { root in
                        HStack(spacing: LarSpacing.standard) {
                            LarIconTile(systemImage: "folder.fill")
                            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                                Text(Self.friendlySaveRootName(for: root.rootID)).font(.callout.weight(.semibold))
                                Text(verbatim: (root.path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(root.path)
                            }
                            Spacer(minLength: 0)
                            if !root.isMounted {
                                LarTag("Drive Offline", tint: LarColor.warning)
                            } else if !root.existsOnDisk {
                                LarTag("Not Created Yet")
                            }
                            LarTag(
                                root.isolation == .sharedDirectory ? "Shared" : "This Game Only",
                                tint: root.isolation == .sharedDirectory ? LarColor.warning : LarColor.accent
                            )
                        }
                    }
                }
            }
        }
    }

    // MARK: - Snapshots

    private func snapshots(isLocked: Bool) -> some View {
        VStack(alignment: .leading, spacing: LarSpacing.standard) {
            LarSectionHeader("Snapshots")
            if snapshotRows.isEmpty {
                Text(
                    rootStatuses.isEmpty
                        ? "Snapshots start once Lar Games knows where this game saves."
                        : "One is kept each time you finish playing, or whenever you choose Back Up Now."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            } else {
                LarRowGroup(dividerInset: 64) {
                    ForEach(snapshotRows) { row in snapshotRow(row, isLocked: isLocked) }
                }
            }
        }
    }

    private func snapshotRow(_ row: SnapshotRowViewModel, isLocked: Bool) -> some View {
        let snapshot = row.snapshot
        let (symbol, tint): (String, Color) = switch snapshot.trigger {
        case .postExit: ("gamecontroller.fill", LarColor.accent)
        case .manual: ("externaldrive.fill", LarColor.success)
        case .preRestore: ("clock.arrow.circlepath", LarColor.warning)
        case .undo: ("arrow.uturn.backward", .secondary)
        }
        let facts = [
            snapshot.trigger.displayName, snapshot.fileCount == 1 ? "1 file" : "\(snapshot.fileCount) files",
            AppState.formatByteCount(snapshot.totalBytes),
        ] + (snapshot.trigger == .manual ? [snapshot.note ?? ""].filter { !$0.isEmpty } : [])
        return HStack(spacing: LarSpacing.standard) {
            LarIconTile(systemImage: symbol, tint: tint)
            VStack(alignment: .leading, spacing: LarSpacing.hairline) {
                HStack(spacing: LarSpacing.related) {
                    Text("\(snapshot.createdAt.larDayTitle), \(snapshot.createdAt.formatted(date: .omitted, time: .shortened))")
                        .font(.callout.weight(.semibold))
                        .help(snapshot.createdAt.formatted(date: .complete, time: .standard))
                    if row.hasUnavailableRoot { LarTag("Incomplete", tint: LarColor.warning) }
                    if row.isConsumedPreRestore { LarTag("Undone") }
                }
                Text(verbatim: facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: LarSpacing.standard)
            if snapshot.trigger != .undo {
                Button(snapshot.trigger == .preRestore ? "Undo…" : "Restore…") { pendingRestoreTarget = snapshot }
                    .controlSize(.small)
                    .disabled(isLocked || appState.isPerformingSaveVaultOp || row.isConsumedPreRestore)
            }
        }
    }

    private static func friendlySaveRootName(for rootID: String) -> String {
        switch rootID {
        case "retroarch-saves": return "RetroArch Saves"
        case "retroarch-states": return "RetroArch Save States"
        case "ppsspp-savedata": return "PPSSPP Saves"
        case "wine-prefix-users": return "Windows Saves"
        case "dolphin-gc": return "GameCube Saves"
        case "dolphin-wii": return "Wii Saves"
        case "ryubing-saves": return "Ryubing Switch Saves"
        case "vita3k-saves": return "Vita3K Saves"
        case "xemu-eeprom": return "xemu EEPROM"
        case "ares-saves": return "ares Saves"
        case "mgba-saves": return "mGBA Saves"
        case "mgba-states": return "mGBA Save States"
        default:
            if rootID.hasPrefix("custom-") {
                return "Custom Save Folder"
            }
            if rootID.hasPrefix("ludusavi-windows-") {
                return "Windows Save Folder"
            }
            if rootID.hasPrefix("ludusavi-macos-") {
                return "macOS Save Folder"
            }
            if rootID.hasPrefix("ludusavi-") {
                return "Detected Save Folder"
            }
            return "Save Folder"
        }
    }

    private func pickCustomVaultFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Location"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await appState.setCustomSaveVaultPath(url.path) }
        }
    }
}

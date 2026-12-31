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

/// Native macOS Unified Save Vault view with vault location controls, off-main-actor declared save root
/// inspector, explicit Windows Registry & unscoped shared-directory warnings, snapshot timeline, safe
/// journaled restore, and one-click inverse-write-set Undo Restore (including offline recovery copies).
struct SaveVaultView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedGameID: String?
    @State private var resolvedPlan: ResolvedSavePlan?
    @State private var rootStatuses: [SaveRootStatusViewModel] = []
    @State private var snapshotRows: [SnapshotRowViewModel] = []
    @State private var pendingRestoreTarget: SaveSnapshotRecord?
    @State private var confirmingUndo = false

    private var accent: Color {
        LarTheme.accent(for: colorScheme)
    }

    private var successTint: Color {
        colorScheme == .dark
            ? Color(red: 0.42, green: 0.88, blue: 0.56)
            : Color(red: 0.06, green: 0.44, blue: 0.18)
    }

    private var warningTint: Color {
        colorScheme == .dark
            ? .orange
            : Color(red: 0.66, green: 0.30, blue: 0.0)
    }

    private var orderedGames: [LibraryGame] {
        appState.games.sorted { lhs, rhs in
            let lc = appState.saveSnapshotCountsByGameID[lhs.id]?.count ?? 0
            let rc = appState.saveSnapshotCountsByGameID[rhs.id]?.count ?? 0
            if lc != rc { return lc > rc }
            if lhs.isInstalled != rhs.isInstalled { return lhs.isInstalled }
            return lhs.game.title.localizedCaseInsensitiveCompare(rhs.game.title) == .orderedAscending
        }
    }

    private var selectedGame: LibraryGame? {
        if let selectedGameID, let match = orderedGames.first(where: { $0.id == selectedGameID }) {
            return match
        }
        return orderedGames.first
    }

    private func canUndo(for gameID: String) -> Bool {
        appState.undoAvailableByGameID[gameID] == true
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topVaultHeader
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 16)

            Divider()

            if orderedGames.isEmpty {
                ContentUnavailableView(
                    "No Games in Library",
                    systemImage: "externaldrive.badge.checkmark",
                    description: Text("Add a Steam library or ROM folder first to inspect save locations and capture snapshots.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    gameListColumn
                        .frame(width: 268)
                    Divider()
                    gameVaultDetailColumn
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if selectedGameID == nil {
                selectedGameID = orderedGames.first?.id
            }
            await appState.refreshSaveVaultSummary()
        }
        .task(id: activeLoadKey) {
            // Clear stale detail state immediately on game switch so a previous game's timeline rows
            // can NEVER be paired with the newly selected game while loading!
            pendingRestoreTarget = nil
            resolvedPlan = nil
            rootStatuses = []
            snapshotRows = []
            guard let game = selectedGame else { return }
            await loadSelectedGameState(game)
        }
        .alert(
            pendingRestoreTarget?.trigger == .preRestore ? "Apply Pre-Restore Safety Undo?" : "Restore Save Snapshot?",
            isPresented: Binding(
                get: { pendingRestoreTarget != nil },
                set: { if !$0 { pendingRestoreTarget = nil } }
            ),
            presenting: pendingRestoreTarget
        ) { target in
            Button("Cancel", role: .cancel) {
                pendingRestoreTarget = nil
            }
            Button(target.trigger == .preRestore ? "Apply Safe Undo" : "Restore Snapshot") {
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
                Text("Applies the recorded inverse write-set from \(target.createdAt.formatted(date: .abbreviated, time: .shortened)): restores only the files overwritten or pruned by that restore and preserves any files modified since.")
            } else {
                let sharedWarn = (resolvedPlan?.hasUnscopedSharedRoot == true)
                    ? " Warning: this game uses an un-scoped shared emulator save directory, so restoring it may affect other games stored in that directory (extra files will not be auto-pruned)."
                    : ""
                let fileWord = target.fileCount == 1 ? "file" : "files"
                Text("Lar Games will first capture an automatic local Pre-Restore safety snapshot with full F_FULLFSYNC durability, verify all blobs, and restore \(target.fileCount) \(fileWord) from \(target.createdAt.formatted(date: .abbreviated, time: .shortened)).\(sharedWarn)")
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
            Text("Restores only the files overwritten or pruned by the last restore, removes newly created files only if their hash still matches, preserves any files modified since, and records a backup snapshot of the current state.")
        }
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

    // MARK: - Top Vault Location & Status Header

    private var topVaultHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Unified Save Vault")
                        .font(.title.weight(.bold))
                    Text("Content-addressed save snapshots with crash-safe journaled restores and one-click inverse Undo.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                HStack(spacing: 8) {
                    Button("Choose Folder…") {
                        pickCustomVaultFolder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isPerformingSaveVaultOp)

                    Button("Use iCloud Drive") {
                        Task { await appState.useICloudSaveVault() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(appState.isPerformingSaveVaultOp)

                    if appState.customSaveVaultPath != nil {
                        Button("Local Default") {
                            Task { await appState.useDefaultLocalSaveVault() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(appState.isPerformingSaveVaultOp)
                    }
                }
            }

            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(appState.saveVaultStats.isAvailable ? successTint : warningTint)
                        .frame(width: 8, height: 8)
                    Text(appState.saveVaultStats.isAvailable ? "Vault Online" : "Vault Offline")
                        .font(.caption.weight(.semibold))
                    Text("·")
                        .foregroundStyle(.secondary)
                    Text(appState.saveVaultStats.vaultPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text("\(appState.saveVaultStats.blobCount) blobs · \(AppState.formatByteCount(appState.saveVaultStats.totalBytes))")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

            if appState.corruptedRecoveryJournalCount > 0 || appState.globalVaultRecoveryBarrier != nil {
                let cCount = max(1, appState.corruptedRecoveryJournalCount)
                let jWord = cCount == 1 ? "journal" : "journals"
                let bannerText = appState.globalVaultRecoveryBarrier
                    ?? "\(cCount) unreadable restore recovery \(jWord) preserved in Application Support/Lar Games/RestoreRecovery. Launches and vault mutations are paused to protect saves."
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                    Text(bannerText)
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([appState.paths.restoreRecoveryDirectory])
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("Re-Check") {
                        Task { await appState.retryPendingVaultPromotions() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.red.opacity(colorScheme == .dark ? 0.16 : 0.10))
                )
            }

            if !appState.pendingLocalUndos.isEmpty {
                let pCount = appState.pendingLocalUndos.count
                let snapWord = pCount == 1 ? "snapshot" : "snapshots"
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundStyle(warningTint)
                    Text("\(pCount) committed pre-restore safety \(snapWord) waiting for vault promotion. Local one-click Undo remains available offline.")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("Retry Promotion") {
                        Task { await appState.retryPendingVaultPromotions() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(warningTint.opacity(colorScheme == .dark ? 0.14 : 0.10))
                )
            }

            if let msg = appState.saveVaultStatusMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(accent)
                    Text(msg)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") {
                        appState.saveVaultStatusMessage = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
        }
    }

    // MARK: - Left Game Picker Column

    private var gameListColumn: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(orderedGames) { game in
                    let isSelected = game.id == selectedGame?.id
                    let count = appState.saveSnapshotCountsByGameID[game.id]?.count ?? 0
                    let locked = isGameLocked(game.id)

                    Button {
                        selectedGameID = game.id
                    } label: {
                        HStack(spacing: 10) {
                            PlatformGlyphView(system: game.game.platformSystem, size: 15)
                                .foregroundStyle(isSelected ? .white : .secondary)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(game.game.title)
                                    .font(.callout.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .lineLimit(1)
                                Text(count == 0 ? "No snapshots" : (count == 1 ? "1 snapshot" : "\(count) snapshots"))
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
                            }

                            Spacer(minLength: 0)

                            if locked {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(isSelected ? .white : warningTint)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? LarTheme.brandFill : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.25 : 0.45))
    }

    // MARK: - Right Game Save Vault Detail Column

    private var gameVaultDetailColumn: some View {
        ScrollView {
            if let game = selectedGame {
                let locked = isGameLocked(game.id)
                let undoReady = canUndo(for: game.id)

                VStack(alignment: .leading, spacing: 20) {
                    // Game Header + Actions
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(game.game.title)
                                    .font(.title2.weight(.bold))
                                if locked {
                                    pill("Locked", tint: warningTint)
                                }
                            }
                            Text(game.game.platformSystem.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()

                        Button {
                            confirmingUndo = true
                        } label: {
                            Label("Undo Last Restore", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .disabled(!undoReady || locked || appState.isPerformingSaveVaultOp)

                        Button {
                            Task {
                                await appState.createManualSaveSnapshot(for: game)
                                await loadSelectedGameState(game)
                            }
                        } label: {
                            Label(
                                appState.isPerformingSaveVaultOp ? "Working…" : "Snapshot Now",
                                systemImage: "camera.aperture"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(LarTheme.brandFill)
                        .disabled(locked || appState.isPerformingSaveVaultOp || rootStatuses.isEmpty)
                    }

                    // Notices (Locked / Registry Unsupported / Unscoped Shared Dir / Steam Cloud)
                    if appState.pendingRecoveryLockedGameIDs.contains(game.id) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "externaldrive.badge.exclamationmark")
                                .foregroundStyle(warningTint)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Pending Save Recovery")
                                    .font(.subheadline.weight(.semibold))
                                Text("An interrupted restore left a preserved local backup for this title. Launches and restores are paused automatically until recovery completes (reconnect the original save volume, or click Re-Check Recovery).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Button("Re-Check Recovery") {
                                Task { await appState.retryPendingVaultPromotions() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(warningTint.opacity(colorScheme == .dark ? 0.13 : 0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(warningTint.opacity(0.24), lineWidth: 1)
                        )
                    } else if appState.activeSessionsByGameID[game.id] != nil || appState.sharedLockedGameIDs.contains(game.id) {
                        noticeCard(
                            icon: "lock.shield.fill",
                            tint: warningTint,
                            title: "Save Container Locked While Running",
                            body: "Snapshots and restores are disabled while this game (or another title sharing its save directory) is running."
                        )
                    }

                    if let plan = resolvedPlan, plan.hasUnscopedSharedRoot {
                        noticeCard(
                            icon: "folder.badge.questionmark",
                            tint: warningTint,
                            title: "Un-Scoped Shared Save Directory",
                            body: "This title uses a shared emulator save folder whose files cannot be narrowed to a single game ID. Restoring a snapshot may overwrite saves for other titles in that folder, and extra files are never auto-pruned."
                        )
                    }

                    if let plan = resolvedPlan, !plan.unsupportedRegistryPaths.isEmpty {
                        noticeCard(
                            icon: "exclamationmark.triangle.fill",
                            tint: warningTint,
                            title: "Windows Registry Saves Not Backed Up in v1",
                            body: "This title stores additional settings or progress in Windows Registry keys that Save Vault v1 does not snapshot: \(plan.unsupportedRegistryPaths.joined(separator: ", "))."
                        )
                    }

                    if let plan = resolvedPlan, plan.usesSteamCloud {
                        noticeCard(
                            icon: "icloud",
                            tint: accent,
                            title: "Steam Cloud Supported",
                            body: "Save Vault keeps local timestamped safety snapshots independently of Steam Cloud. If Steam Cloud is enabled for this title, Steam may prompt to choose Local vs. Cloud files after a restore."
                        )
                    }

                    // Declared Save Roots (rendered strictly from off-main-actor `rootStatuses`)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Declared Save Locations")
                            .font(.headline)

                        if !rootStatuses.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(Array(rootStatuses.enumerated()), id: \.element.id) { idx, root in
                                    HStack(spacing: 12) {
                                        Image(systemName: root.isolation == .sharedDirectory ? "folder.badge.person.crop" : "folder.fill")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 8) {
                                                Text(root.rootID)
                                                    .font(.subheadline.weight(.semibold))
                                                pill(
                                                    root.isolation == .sharedDirectory
                                                        ? (root.isUnscopedShared ? "Unscoped Shared" : "Shared Container")
                                                        : "Game-Scoped",
                                                    tint: root.isolation == .sharedDirectory ? warningTint : accent
                                                )
                                                if !root.isMounted {
                                                    pill("Volume Offline", tint: warningTint)
                                                } else if !root.existsOnDisk {
                                                    pill("Not Created Yet", tint: .secondary)
                                                }
                                            }
                                            Text(root.path)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)

                                    if idx < rootStatuses.count - 1 {
                                        Divider().padding(.leading, 40)
                                    }
                                }
                            }
                            .background(cardBackground)
                            .overlay(cardBorder)
                        } else {
                            Text("No save paths detected yet. Add custom save paths under Game Options if this title stores saves in a custom folder.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Snapshot Timeline (rendered strictly from pre-decoded `snapshotRows`)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Snapshot Timeline")
                                .font(.headline)
                            Spacer()
                            Text("\(snapshotRows.count) total")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if snapshotRows.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.title2)
                                    .foregroundStyle(.secondary.opacity(0.65))
                                Text("No Snapshots Yet")
                                    .font(.subheadline.weight(.semibold))
                                Text("Lar Games automatically captures a deduplicated snapshot when you exit a game, or click Snapshot Now above.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                            .background(cardBackground)
                            .overlay(cardBorder)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(snapshotRows.enumerated()), id: \.element.id) { idx, row in
                                    snapshotRow(row, isLocked: locked)
                                    if idx < snapshotRows.count - 1 {
                                        Divider().padding(.leading, 16)
                                    }
                                }
                            }
                            .background(cardBackground)
                            .overlay(cardBorder)
                        }
                    }
                }
                .padding(24)
            }
        }
    }

    private func snapshotRow(_ row: SnapshotRowViewModel, isLocked: Bool) -> some View {
        let snap = row.snapshot
        let triggerTint: Color = {
            switch snap.trigger {
            case .postExit: return accent
            case .manual: return successTint
            case .preRestore: return warningTint
            case .undo: return .secondary
            }
        }()

        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    pill(snap.trigger.displayName, tint: triggerTint)
                    Text(snap.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    if row.hasUnavailableRoot {
                        pill("Partial (Volume Offline)", tint: warningTint)
                    }
                    if row.isConsumedPreRestore {
                        pill("Undone", tint: .secondary)
                    }
                }

                HStack(spacing: 8) {
                    Text("\(snap.fileCount) \(snap.fileCount == 1 ? "file" : "files")")
                    Text("·")
                    Text(AppState.formatByteCount(snap.totalBytes))
                    Text("·")
                    Text("SHA \(snap.contentHash.prefix(8))")
                        .font(.caption.monospaced())
                    if let note = snap.note, !note.isEmpty {
                        Text("·")
                        Text(note)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if snap.trigger == .undo {
                pill("Audit Record", tint: .secondary)
            } else {
                Button(snap.trigger == .preRestore ? "Apply Undo…" : "Restore…") {
                    pendingRestoreTarget = snap
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLocked || appState.isPerformingSaveVaultOp || row.isConsumedPreRestore)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func noticeCard(icon: String, tint: Color, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(colorScheme == .dark ? 0.13 : 0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.24), lineWidth: 1)
        )
    }

    private func pill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(colorScheme == .dark ? 0.20 : 0.12)))
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.55 : 0.85))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
    }

    private func pickCustomVaultFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Save Vault Folder"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await appState.setCustomSaveVaultPath(url.path) }
        }
    }
}

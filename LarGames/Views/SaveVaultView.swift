import AppKit
import LarGamesCore
import SwiftUI

/// Native macOS Unified Save Vault view with vault location controls, declared save root inspector,
/// explicit Windows Registry unsupported notices, snapshot timeline, safe journaled restore, and
/// one-click inverse-write-set Undo Restore (including offline recovery copies).
struct SaveVaultView: View {
    @Bindable var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedGameID: String?
    @State private var resolvedPlan: ResolvedSavePlan?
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

    private var selectedSnapshots: [SaveSnapshotRecord] {
        guard let game = selectedGame else { return [] }
        return appState.saveSnapshotsByGameID[game.id] ?? []
    }

    private func canUndo(for gameID: String) -> Bool {
        if appState.pendingLocalUndos.contains(where: { $0.gameID == gameID }) {
            return true
        }
        return (appState.saveSnapshotsByGameID[gameID] ?? []).contains { $0.trigger == .preRestore }
    }

    private func isGameLocked(_ gameID: String) -> Bool {
        appState.activeSessionsByGameID[gameID] != nil
            || appState.pendingRecoveryLockedGameIDs.contains(gameID)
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
            if let game = selectedGame {
                await loadSelectedGameState(game)
            }
        }
        .onChange(of: selectedGameID) { _, _ in
            if let game = selectedGame {
                Task { await loadSelectedGameState(game) }
            }
        }
        .alert(
            "Restore Save Snapshot?",
            isPresented: Binding(
                get: { pendingRestoreTarget != nil },
                set: { if !$0 { pendingRestoreTarget = nil } }
            ),
            presenting: pendingRestoreTarget
        ) { target in
            Button("Cancel", role: .cancel) {
                pendingRestoreTarget = nil
            }
            Button("Restore Snapshot") {
                guard let game = selectedGame else { return }
                let snap = target
                pendingRestoreTarget = nil
                Task {
                    await appState.restoreSaveSnapshot(snap, for: game)
                    await loadSelectedGameState(game)
                }
            }
        } message: { target in
            Text("Lar Games will first capture an automatic local Pre-Restore safety snapshot with full F_FULLFSYNC durability, verify all blobs, and restore \(target.fileCount) file(s) from \(target.createdAt.formatted(date: .abbreviated, time: .shortened)). You can reverse it with one-click Undo Last Restore.")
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
            Text("Restores only the files overwritten or pruned by the last restore, and removes newly created files only if their content hash still matches (preserving any files modified since).")
        }
    }

    private func loadSelectedGameState(_ game: LibraryGame) async {
        await appState.loadSaveSnapshots(for: game.id)
        resolvedPlan = await appState.resolveSavePlan(for: game)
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

                    Button("Use iCloud Drive") {
                        Task { await appState.useICloudSaveVault() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if appState.customSaveVaultPath != nil {
                        Button("Local Default") {
                            Task { await appState.useDefaultLocalSaveVault() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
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
                        .foregroundStyle(.tertiary)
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

            if !appState.pendingLocalUndos.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundStyle(warningTint)
                    Text("\(appState.pendingLocalUndos.count) committed pre-restore safety snapshot(s) waiting for vault promotion. Local one-click Undo remains available offline.")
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
                        .disabled(locked || appState.isPerformingSaveVaultOp || (resolvedPlan?.specs.isEmpty ?? true))
                    }

                    // Notices (Locked / Registry Unsupported / Steam Cloud / Unscoped Shared Dir)
                    if appState.pendingRecoveryLockedGameIDs.contains(game.id) {
                        noticeCard(
                            icon: "externaldrive.badge.exclamationmark",
                            tint: warningTint,
                            title: "Pending Volume Recovery",
                            body: "An interrupted restore is waiting for its original save volume to reconnect. Launches and restores are paused for this game until the volume returns."
                        )
                    } else if appState.activeSessionsByGameID[game.id] != nil {
                        noticeCard(
                            icon: "lock.shield.fill",
                            tint: warningTint,
                            title: "Save Container Locked While Running",
                            body: "Snapshots and restores are disabled while this game (or a title sharing its save directory) is running."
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
                            title: "Steam Cloud Active",
                            body: "Save Vault keeps local timestamped safety snapshots independently of Steam Cloud. After restoring an older snapshot, Steam may prompt to choose Local vs. Cloud files."
                        )
                    }

                    // Declared Save Roots
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Declared Save Locations")
                            .font(.headline)

                        if let plan = resolvedPlan, !plan.specs.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(Array(plan.specs.enumerated()), id: \.element.id) { idx, spec in
                                    let mounted = DurableFileIO.isTargetVolumeMounted(forPath: spec.path)
                                    let exists = mounted && FileManager.default.fileExists(atPath: spec.path)
                                    HStack(spacing: 12) {
                                        Image(systemName: spec.isolation == .sharedDirectory ? "folder.badge.person.crop" : "folder.fill")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 8) {
                                                Text(spec.rootID)
                                                    .font(.subheadline.weight(.semibold))
                                                pill(
                                                    spec.isolation == .sharedDirectory ? "Shared Container" : "Game-Scoped",
                                                    tint: spec.isolation == .sharedDirectory ? warningTint : accent
                                                )
                                                if !mounted {
                                                    pill("Volume Offline", tint: warningTint)
                                                } else if !exists {
                                                    pill("Not Created Yet", tint: .secondary)
                                                }
                                            }
                                            Text(spec.path)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)

                                    if idx < plan.specs.count - 1 {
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

                    // Snapshot Timeline
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Snapshot Timeline")
                                .font(.headline)
                            Spacer()
                            Text("\(selectedSnapshots.count) total")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if selectedSnapshots.isEmpty {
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
                                ForEach(Array(selectedSnapshots.enumerated()), id: \.element.id) { idx, snap in
                                    snapshotRow(snap, isLocked: locked)
                                    if idx < selectedSnapshots.count - 1 {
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

    private func snapshotRow(_ snap: SaveSnapshotRecord, isLocked: Bool) -> some View {
        let triggerTint: Color = {
            switch snap.trigger {
            case .postExit: return accent
            case .manual: return successTint
            case .preRestore: return warningTint
            case .undo: return .secondary
            }
        }()

        let manifest = snap.decodedManifest
        let hasUnavailableRoot = manifest?.roots.contains(where: { $0.status == .unavailable }) ?? false

        return HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    pill(snap.trigger.displayName, tint: triggerTint)
                    Text(snap.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    if hasUnavailableRoot {
                        pill("Partial (Volume Offline)", tint: warningTint)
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

            Button("Restore…") {
                pendingRestoreTarget = snap
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLocked || appState.isPerformingSaveVaultOp)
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

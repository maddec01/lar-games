import Darwin
import Foundation

public enum SaveVaultError: Error, LocalizedError, Sendable {
    case gameLocked(String)
    case noSaveRootsConfigured
    case savePlanGameMismatch(snapshotGameID: String, planGameID: String)
    case unapprovedSaveRoot(rootID: String)
    case duplicateSaveRootID(rootID: String)
    case unapprovedSaveFile(rootID: String, relativePath: String)
    case undoSnapshotNotRestorable
    case undoAlreadyConsumed(restoreID: String)
    case missingManifest(String)
    case missingBlob(sha256: String)
    case corruptedBlob(sha256: String, actual: String)
    case noUndoAvailable(String)
    case vaultUnavailable(String)
    case restoreFailedAndRolledBack(underlying: String)
    case rollbackIncompleteRecoveryPending(restoreID: String, reason: String)
    case restoreDeferredVolumeMismatch(restoreID: String, reason: String)
    case vaultMigrationFailed(String)
    case injectedFault(String)

    public var errorDescription: String? {
        switch self {
        case let .gameLocked(msg): return msg
        case .noSaveRootsConfigured: return "No save locations are configured for this game."
        case .savePlanGameMismatch: return "This snapshot belongs to another game, so it wasn't restored."
        case .unapprovedSaveRoot, .duplicateSaveRootID, .unapprovedSaveFile:
            return "This snapshot doesn't match the game's current save locations, so it wasn't restored."
        case .undoSnapshotNotRestorable: return "This backup record can't be restored."
        case .undoAlreadyConsumed: return "This restore has already been undone."
        case .missingManifest: return "This snapshot is incomplete and can't be restored."
        case .missingBlob: return "Some files are missing from this snapshot. Try another snapshot."
        case .corruptedBlob: return "This snapshot is damaged and can't be restored."
        case let .noUndoAvailable(title): return "There's no restore to undo for \(title)."
        case .vaultUnavailable: return "Save Vault isn't currently available. Check the selected folder or drive."
        case .restoreFailedAndRolledBack: return "The restore didn't finish, and your previous saves were kept intact."
        case .rollbackIncompleteRecoveryPending: return "Couldn't finish recovering your saves. Your backup is safe, and launching this game is paused until recovery finishes."
        case .restoreDeferredVolumeMismatch: return "Save recovery is paused because the save drive isn't available or changed."
        case .vaultMigrationFailed: return "Couldn't copy Save Vault to the new location."
        case let .injectedFault(msg): return msg
        }
    }
}

public enum SnapshotOutcome: Sendable, Equatable {
    case created(SaveSnapshotRecord)
    case unchanged(SaveSnapshotRecord)
}

public struct RestoreOutcome: Sendable, Equatable {
    public let restoreID: String
    public let preRestoreSnapshotID: String
    public let restoredFileCount: Int
    public let prunedFileCount: Int
    public let promotedToVault: Bool

    public init(
        restoreID: String,
        preRestoreSnapshotID: String,
        restoredFileCount: Int,
        prunedFileCount: Int,
        promotedToVault: Bool
    ) {
        self.restoreID = restoreID
        self.preRestoreSnapshotID = preRestoreSnapshotID
        self.restoredFileCount = restoredFileCount
        self.prunedFileCount = prunedFileCount
        self.promotedToVault = promotedToVault
    }
}

public struct UndoRestoreOutcome: Sendable, Equatable {
    public let restoredFileCount: Int
    public let deletedCreatedFileCount: Int
    public let preservedConflictPaths: [String]
    public let usedLocalRecoveryCopy: Bool
    public let undoSnapshotID: String?

    public init(
        restoredFileCount: Int,
        deletedCreatedFileCount: Int,
        preservedConflictPaths: [String],
        usedLocalRecoveryCopy: Bool,
        undoSnapshotID: String? = nil
    ) {
        self.restoredFileCount = restoredFileCount
        self.deletedCreatedFileCount = deletedCreatedFileCount
        self.preservedConflictPaths = preservedConflictPaths
        self.usedLocalRecoveryCopy = usedLocalRecoveryCopy
        self.undoSnapshotID = undoSnapshotID
    }
}

public struct PendingLocalUndoInfo: Sendable, Equatable, Identifiable {
    public var id: String { restoreID }
    public let restoreID: String
    public let gameID: String
    public let preRestoreSnapshotID: String
    public let createdAt: Date
    public let restoredFromSnapshotID: String

    public init(
        restoreID: String,
        gameID: String,
        preRestoreSnapshotID: String,
        createdAt: Date,
        restoredFromSnapshotID: String
    ) {
        self.restoreID = restoreID
        self.gameID = gameID
        self.preRestoreSnapshotID = preRestoreSnapshotID
        self.createdAt = createdAt
        self.restoredFromSnapshotID = restoredFromSnapshotID
    }
}

public struct SaveVaultStats: Sendable, Equatable {
    public let vaultPath: String
    public let isAvailable: Bool
    public let blobCount: Int
    public let totalBytes: Int64

    public init(vaultPath: String, isAvailable: Bool, blobCount: Int, totalBytes: Int64) {
        self.vaultPath = vaultPath
        self.isAvailable = isAvailable
        self.blobCount = blobCount
        self.totalBytes = totalBytes
    }
}

/// Deterministic fault injection hooks for automated crash-recovery, rollback-failure & offline-vault tests.
public enum RestoreFaultInjection: Sendable, Equatable {
    case none
    case failDuringApplyAfterFirstWrite
    case failDuringApplyAndRollback
    case crashDuringPromotingPreRestore
    case crashDuringCommittingUndo
    case failBeforeUndoCommit
    case simulateVaultOfflineOnPromotion
}

public enum RestoreJournalPhase: String, Codable, Sendable {
    case preparing
    case applying
    case promotingPreRestore = "promoting_pre_restore"
    case committingUndo = "committing_undo"
    case committed
    case rolledBack = "rolled_back"
}

public struct RestoreJournalRootRecord: Codable, Sendable, Equatable {
    public let rootID: String
    public let canonicalPath: String
    public let volumeUUID: String
    public let isolation: SaveIsolationMode
    public let hadPreExistingFiles: Bool
    public let rootDeviceID: UInt64?
    public let rootInode: UInt64?

    public init(
        rootID: String,
        canonicalPath: String,
        volumeUUID: String,
        isolation: SaveIsolationMode,
        hadPreExistingFiles: Bool,
        rootDeviceID: UInt64? = nil,
        rootInode: UInt64? = nil
    ) {
        self.rootID = rootID
        self.canonicalPath = canonicalPath
        self.volumeUUID = volumeUUID
        self.isolation = isolation
        self.hadPreExistingFiles = hadPreExistingFiles
        self.rootDeviceID = rootDeviceID
        self.rootInode = rootInode
    }
}

public struct RestoreJournalRecord: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let restoreID: String
    public let gameID: String
    public let targetSnapshotID: String
    public let preRestoreSnapshotID: String
    public let createdAt: Date
    public var phase: RestoreJournalPhase
    public let roots: [RestoreJournalRootRecord]
    public let overwrittenPaths: [SaveManifestFileEntry]
    public let prunedPaths: [SaveManifestFileEntry]
    public let createdPaths: [SaveCreatedFileRecord]
    public let unsupportedRegistryPaths: [String]
    public let usesSteamCloud: Bool
}

/// Safe, crash-recoverable, descriptor-bound, content-addressed Unified Save Vault (`docs/ARCHITECTURE.md` §7).
public actor SaveVaultManager {
    private let repository: LibraryRepository
    private let sessionMonitor: ProcessSessionMonitor
    private let paths: LarGamesPaths
    private var vaultRootURL: URL
    private let deviceID: String
    private let nowProvider: @Sendable () -> Date

    private var startupRecoveryCompleted = false
    private var isReconcilingRecoveries = false
    private var reconcilePendingAgain = false
    private var reconcileWaiters: [CheckedContinuation<StartupRecoveryReport, Never>] = []
    private var lastCorruptedJournalCount = 0
    private var activeCorruptLockOwners: Set<String> = []

    public func corruptedJournalCount() -> Int {
        lastCorruptedJournalCount
    }

    public init(
        repository: LibraryRepository,
        sessionMonitor: ProcessSessionMonitor,
        paths: LarGamesPaths = .defaultLocal(),
        vaultRootURL: URL? = nil,
        deviceID: String = Host.current().localizedName ?? "local",
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        self.sessionMonitor = sessionMonitor
        self.paths = paths
        self.vaultRootURL = vaultRootURL ?? paths.defaultSaveVaultDirectory
        self.deviceID = deviceID
        self.nowProvider = nowProvider
    }

    public func currentVaultRoot() -> URL {
        vaultRootURL
    }

    /// Directly sets the vault root (for tests simulating offline vault transitions without migration).
    public func setVaultRoot(_ newURL: URL) {
        vaultRootURL = newURL
    }

    /// Safely migrates ALL existing blobs and manifests from the current vault root to `newURL`
    /// (requiring source vault availability & readability, rejecting global recovery barrier, evicted
    /// `.icloud` stubs, symlinks, and enumeration errors, and verifying EVERY blob referenced by SQLite
    /// manifests exists in `newURL`) BEFORE switching `vaultRootURL`.
    ///
    /// When `allowEmptyStartWhenSourceUnavailable` is `true` (explicitly confirmed by the user after
    /// losing/disconnecting an external drive) and the previous volume is unmounted, validates `newURL`
    /// and switches `vaultRootURL` without copying from the unavailable volume.
    public func migrateVaultRoot(
        to newURL: URL,
        allowEmptyStartWhenSourceUnavailable: Bool = false
    ) async throws -> Int {
        await ensureStartupRecoveryCompleted()
        if let barrier = await sessionMonitor.globalVaultRecoveryBarrier() {
            throw RunnerError.saveRecoveryPaused(barrier)
        }
        let oldRoot = vaultRootURL
        let oldNorm = oldRoot.standardizedFileURL.path
        let newNorm = newURL.standardizedFileURL.path
        if oldNorm == newNorm { return 0 }

        guard DurableFileIO.isTargetVolumeMounted(forPath: newNorm) else {
            throw SaveVaultError.vaultUnavailable(newNorm)
        }

        let fm = FileManager.default
        let unavailableHistoryFilename = ".unavailable-historical-snapshots.json"
        let sourceMounted = DurableFileIO.isTargetVolumeMounted(forPath: oldNorm)
        let sourceDirMissing: Bool = {
            guard sourceMounted else { return true }
            var st = stat()
            return Darwin.lstat(oldRoot.path, &st) != 0 && errno == ENOENT
        }()
        if !sourceMounted || (allowEmptyStartWhenSourceUnavailable && sourceDirMissing) {
            guard allowEmptyStartWhenSourceUnavailable else {
                throw SaveVaultError.vaultUnavailable(oldNorm)
            }
            let allSnapshots = try await repository.fetchSaveSnapshots(gameID: nil)
            guard vaultRootURL == oldRoot else {
                throw SaveVaultError.vaultMigrationFailed("Vault location changed concurrently; please retry.")
            }
            let abandonedSnapshotIDs: [String] = allSnapshots
                .filter { $0.trigger != .undo }
                .map(\.id)
                .sorted()
            var newRootStat = stat()
            if Darwin.lstat(newURL.path, &newRootStat) == 0 {
                let newRootType = newRootStat.st_mode & S_IFMT
                if newRootType == S_IFLNK {
                    throw DurableIOError.symlinkRejected(path: newURL.path)
                }
                guard newRootType == S_IFDIR else {
                    throw DurableIOError.openFailed(path: newURL.path, errno: ENOTDIR)
                }
            } else if errno != ENOENT {
                throw DurableIOError.openFailed(path: newURL.path, errno: errno)
            }
            for sub in ["blobs", "manifests"] {
                let subPath = newURL.appendingPathComponent(sub).path
                var subSt = stat()
                if Darwin.lstat(subPath, &subSt) == 0 {
                    let stype = subSt.st_mode & S_IFMT
                    if stype == S_IFLNK {
                        throw DurableIOError.symlinkRejected(path: subPath)
                    }
                    guard stype == S_IFDIR else {
                        throw DurableIOError.openFailed(path: subPath, errno: ENOTDIR)
                    }
                } else if errno != ENOENT {
                    throw DurableIOError.openFailed(path: subPath, errno: errno)
                }
            }
            try fm.createDirectory(at: newURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: newURL.appendingPathComponent("blobs", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: newURL.appendingPathComponent("manifests", isDirectory: true), withIntermediateDirectories: true)
            // Record abandoned historical SNAPSHOT IDs (not raw SHAs) so future migrations ALWAYS require
            // every blob referenced by any snapshot taken AFTER this switch — even if its content hash matches
            // an older abandoned snapshot!
            if !abandonedSnapshotIDs.isEmpty {
                let markerURL = newURL.appendingPathComponent(unavailableHistoryFilename, isDirectory: false)
                let encoded = try JSONEncoder().encode(abandonedSnapshotIDs)
                try DurableFileIO.atomicWriteDurable(encoded, to: markerURL, mode: 0o644)
            }
            vaultRootURL = newURL
            return 0
        }

        let allSnapshots = try await repository.fetchSaveSnapshots(gameID: nil)
        guard vaultRootURL == oldRoot else {
            throw SaveVaultError.vaultMigrationFailed("Vault location changed concurrently; please retry.")
        }
        // Only snapshots explicitly recorded as abandoned during a prior confirmed no-copy switch may have
        // missing blobs; every snapshot created after that switch MUST have 100% of its blobs copied & verified.
        let abandonedSnapshotIDs: Set<String> = {
            let markerURL = oldRoot.appendingPathComponent(unavailableHistoryFilename, isDirectory: false)
            guard let data = try? Data(contentsOf: markerURL),
                  let ids = try? JSONDecoder().decode([String].self, from: data)
            else { return [] }
            return Set(ids)
        }()
        let requiredBlobs: Set<String> = Set(
            allSnapshots
                .filter { $0.trigger != .undo && !abandonedSnapshotIDs.contains($0.id) }
                .compactMap(\.decodedManifest)
                .flatMap { $0.files.map(\.blobSHA256) }
        )

        // Probe `oldRoot` strictly with POSIX `lstat` + `contentsOfDirectory` so an unreadable (`EACCES`)
        // or symlinked source vault is NEVER mistaken for an absent directory or redirected outside the vault!
        var oldRootStat = stat()
        let oldRootStatRC = Darwin.lstat(oldRoot.path, &oldRootStat)
        if oldRootStatRC == 0 {
            if (oldRootStat.st_mode & S_IFMT) == S_IFLNK {
                throw DurableIOError.symlinkRejected(path: oldRoot.path)
            }
            _ = try fm.contentsOfDirectory(atPath: oldRoot.path)
        } else {
            let code = errno
            if code != ENOENT {
                throw DurableIOError.openFailed(path: oldRoot.path, errno: code)
            }
            if !requiredBlobs.isEmpty {
                throw SaveVaultError.vaultUnavailable(oldNorm)
            }
        }

        // Reject symlinked destination root OR symlinked destination `blobs`/`manifests` subdirs BEFORE writing!
        var newRootStat = stat()
        if Darwin.lstat(newURL.path, &newRootStat) == 0 {
            let newRootType = newRootStat.st_mode & S_IFMT
            if newRootType == S_IFLNK {
                throw DurableIOError.symlinkRejected(path: newURL.path)
            }
            guard newRootType == S_IFDIR else {
                throw DurableIOError.openFailed(path: newURL.path, errno: ENOTDIR)
            }
        } else if errno != ENOENT {
            throw DurableIOError.openFailed(path: newURL.path, errno: errno)
        }
        for sub in ["blobs", "manifests"] {
            let subPath = newURL.appendingPathComponent(sub).path
            var subSt = stat()
            if Darwin.lstat(subPath, &subSt) == 0 {
                let stype = subSt.st_mode & S_IFMT
                if stype == S_IFLNK {
                    throw DurableIOError.symlinkRejected(path: subPath)
                }
                guard stype == S_IFDIR else {
                    throw DurableIOError.openFailed(path: subPath, errno: ENOTDIR)
                }
            } else if errno != ENOENT {
                throw DurableIOError.openFailed(path: subPath, errno: errno)
            }
        }

        try DurableFileIO.createDirectoryDurably(at: newURL, mode: 0o755)
        let canonicalNewRoot = URL(fileURLWithPath: newURL.path).resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalNewURL = URL(fileURLWithPath: canonicalNewRoot, isDirectory: true)
        var migratedCount = 0

        // Helper that walks recursively WITHOUT skipping hidden files: checks `lstat` for symlinks on
        // EVERY entry (including `.DS_Store`/`.lar-tmp-*`) and throws on symlinks or I/O errors!
        // When `requireMaterialized == true` (source vault), also rejects evicted `.icloud` stubs;
        // when `false` (destination pre-check), allows unrelated pre-existing `.icloud` stubs in a shared iCloud vault!
        func collectAllFilesStrictly(
            in rootDir: URL,
            requireMaterialized: Bool
        ) throws -> [(relativePath: String, url: URL)] {
            var rootSt = stat()
            if Darwin.lstat(rootDir.path, &rootSt) != 0 {
                let code = errno
                if code == ENOENT { return [] }
                throw DurableIOError.openFailed(path: rootDir.path, errno: code)
            }
            let rootType = rootSt.st_mode & S_IFMT
            if rootType == S_IFLNK {
                throw DurableIOError.symlinkRejected(path: rootDir.path)
            }
            guard rootType == S_IFDIR else {
                throw DurableIOError.openFailed(path: rootDir.path, errno: ENOTDIR)
            }
            var found: [(String, URL)] = []
            func walk(dir: URL, relPrefix: String) throws {
                let names = try fm.contentsOfDirectory(atPath: dir.path)
                for name in names {
                    let child = dir.appendingPathComponent(name)
                    var st = stat()
                    guard Darwin.lstat(child.path, &st) == 0 else {
                        throw DurableIOError.openFailed(path: child.path, errno: errno)
                    }
                    let ftype = st.st_mode & S_IFMT
                    if ftype == S_IFLNK {
                        throw DurableIOError.symlinkRejected(path: child.path)
                    }
                    if name == ".DS_Store" || name.hasPrefix(".lar-tmp-") { continue }
                    if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                        if requireMaterialized {
                            throw DurableIOError.iCloudNotDownloaded(path: child.path)
                        }
                        continue
                    }
                    let rel = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"
                    if ftype == S_IFDIR {
                        try walk(dir: child, relPrefix: rel)
                    } else if ftype == S_IFREG {
                        if requireMaterialized {
                            try DurableFileIO.assertLocalAndMaterialized(at: child)
                        }
                        found.append((rel, child))
                    }
                }
            }
            try walk(dir: rootDir, relPrefix: "")
            return found
        }

        // Pre-validate the ENTIRE existing destination `blobs/` and `manifests/` trees for symlinks & I/O errors
        // (rejecting even unused symlinked shards like `blobs/ff -> /outside`, while tolerating unrelated `.icloud` stubs)!
        _ = try collectAllFilesStrictly(in: canonicalNewURL.appendingPathComponent("blobs", isDirectory: true), requireMaterialized: false)
        _ = try collectAllFilesStrictly(in: canonicalNewURL.appendingPathComponent("manifests", isDirectory: true), requireMaterialized: false)

        // 1. Copy and SHA-256 verify ALL blobs from oldRoot (verifying zero symlinks inside destination!)
        let oldBlobs = oldRoot.appendingPathComponent("blobs", isDirectory: true)
        for (_, item) in try collectAllFilesStrictly(in: oldBlobs, requireMaterialized: true) {
            let sha = item.lastPathComponent
            let data = try Data(contentsOf: item)
            let actual = DurableFileIO.sha256Data(data)
            guard actual == sha else {
                throw SaveVaultError.corruptedBlob(sha256: sha, actual: actual)
            }
            _ = try DurableFileIO.validatedFileURL(
                relativePath: "blobs/\(String(sha.prefix(2)))/\(sha)",
                insideCanonicalRoot: canonicalNewRoot
            )
            try storeBlobDurably(data: data, sha256: sha, inRoot: canonicalNewURL)
            _ = try loadAndVerifyBlob(sha256: sha, fromRoot: canonicalNewURL)
            migratedCount += 1
        }

        // 2. Copy ALL manifests durably (verifying zero symlinks inside destination!)
        let oldManifests = oldRoot.appendingPathComponent("manifests", isDirectory: true)
        for (rel, item) in try collectAllFilesStrictly(in: oldManifests, requireMaterialized: true) {
            let dest = try DurableFileIO.validatedFileURL(
                relativePath: "manifests/\(rel)",
                insideCanonicalRoot: canonicalNewRoot
            )
            let data = try Data(contentsOf: item)
            try DurableFileIO.atomicWriteDurable(data, to: dest, mode: 0o644)
            migratedCount += 1
        }

        // 3. Verify EVERY blob referenced by EVERY restorable SQLite snapshot (excluding any historical
        //    SHAs previously abandoned on a lost drive) exists & verifies in `canonicalNewURL`
        //    BEFORE switching `vaultRootURL`!
        for sha in requiredBlobs {
            _ = try loadAndVerifyBlob(sha256: sha, fromRoot: canonicalNewURL)
        }

        // Propagate abandoned historical snapshot IDs whose blobs aren't yet present in `canonicalNewURL`
        // so subsequent migrations stay unblocked while all newer snapshots remain 100% strictly verified.
        let remainingAbandonedIDs: [String] = allSnapshots
            .filter { snap in
                guard abandonedSnapshotIDs.contains(snap.id),
                      let manifest = snap.decodedManifest
                else { return false }
                return manifest.files.contains { file in
                    (try? loadAndVerifyBlob(sha256: file.blobSHA256, fromRoot: canonicalNewURL)) == nil
                }
            }
            .map(\.id)
            .sorted()
        if !remainingAbandonedIDs.isEmpty {
            let destMarker = try DurableFileIO.validatedFileURL(
                relativePath: unavailableHistoryFilename,
                insideCanonicalRoot: canonicalNewRoot
            )
            let encoded = try JSONEncoder().encode(remainingAbandonedIDs)
            try DurableFileIO.atomicWriteDurable(encoded, to: destMarker, mode: 0o644)
        }

        vaultRootURL = canonicalNewURL
        return migratedCount
    }

    public func vaultStats() -> SaveVaultStats {
        let fm = FileManager.default
        let mounted = DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path)
        let blobsDir = vaultRootURL.appendingPathComponent("blobs", isDirectory: true)
        guard mounted else {
            return SaveVaultStats(vaultPath: vaultRootURL.path, isAvailable: false, blobCount: 0, totalBytes: 0)
        }
        guard fm.fileExists(atPath: blobsDir.path),
              let enumerator = fm.enumerator(
                at: blobsDir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
              ) else {
            return SaveVaultStats(vaultPath: vaultRootURL.path, isAvailable: true, blobCount: 0, totalBytes: 0)
        }
        var count = 0
        var bytes: Int64 = 0
        while let obj = enumerator.nextObject() as? URL {
            if let vals = try? obj.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true {
                count += 1
                bytes += Int64(vals.fileSize ?? 0)
            }
        }
        return SaveVaultStats(vaultPath: vaultRootURL.path, isAvailable: true, blobCount: count, totalBytes: bytes)
    }

    public func ensureStartupRecoveryCompleted() async {
        if startupRecoveryCompleted { return }
        _ = await reconcilePendingRecoveriesOnStartup()
    }

    // MARK: - Snapshot Creation (Write Settling + Content-Addressed Deduplication)

    public func createSnapshot(
        gameID: String,
        savePlan: ResolvedSavePlan,
        trigger: SaveSnapshotTrigger,
        note: String? = nil,
        settleMilliseconds: UInt64 = 500
    ) async throws -> SnapshotOutcome {
        await ensureStartupRecoveryCompleted()
        guard savePlan.gameID == gameID else {
            throw SaveVaultError.savePlanGameMismatch(snapshotGameID: gameID, planGameID: savePlan.gameID)
        }
        guard !savePlan.specs.isEmpty else {
            throw SaveVaultError.noSaveRootsConfigured
        }
        var seenPlanRootIDs: Set<String> = []
        for spec in savePlan.specs {
            if !seenPlanRootIDs.insert(spec.rootID).inserted {
                throw SaveVaultError.duplicateSaveRootID(rootID: spec.rootID)
            }
        }

        let lockOwner = "snapshot-\(UUID().uuidString.lowercased())"
        try await sessionMonitor.acquireExternalLock(
            ownerID: lockOwner,
            gameID: gameID,
            protectedSaveRoots: savePlan.specs.map(\.path)
        )

        do {
            let outcome = try await performCreateSnapshot(
                gameID: gameID,
                savePlan: savePlan,
                trigger: trigger,
                note: note,
                settleMilliseconds: settleMilliseconds
            )
            await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
            return outcome
        } catch {
            await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
            throw error
        }
    }

    private func performCreateSnapshot(
        gameID: String,
        savePlan: ResolvedSavePlan,
        trigger: SaveSnapshotTrigger,
        note: String?,
        settleMilliseconds: UInt64
    ) async throws -> SnapshotOutcome {
        guard DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path) else {
            throw SaveVaultError.vaultUnavailable(vaultRootURL.path)
        }

        if settleMilliseconds > 0 {
            try await waitForWriteSettle(specs: savePlan.specs, settleMilliseconds: settleMilliseconds)
        }

        var rootEntries: [SaveManifestRootEntry] = []
        var fileEntries: [SaveManifestFileEntry] = []

        for spec in savePlan.specs {
            // Symlink-resolved mount & dangling-symlink check across primary path AND any deduplicated
            // alias paths: an unmounted external drive OR dangling symlink -> `.unavailable` (never `.empty`)!
            if !Self.isRootTargetMounted(path: spec.path, availabilityCheckPaths: spec.availabilityCheckPaths) {
                rootEntries.append(SaveManifestRootEntry(
                    rootID: spec.rootID,
                    canonicalPath: spec.path,
                    isolation: spec.isolation,
                    status: .unavailable,
                    fileCount: 0,
                    totalBytes: 0,
                    globPatterns: spec.globPatterns
                ))
                continue
            }
            let resolvedTarget = DurableFileIO.resolveSymlinkComponentsOnly(spec.path)
            if !DurableFileIO.isTargetVolumeMounted(forPath: resolvedTarget) {
                rootEntries.append(SaveManifestRootEntry(
                    rootID: spec.rootID,
                    canonicalPath: resolvedTarget,
                    isolation: spec.isolation,
                    status: .unavailable,
                    fileCount: 0,
                    totalBytes: 0,
                    globPatterns: spec.globPatterns
                ))
                continue
            }
            if let expectedResolvedPath = spec.expectedResolvedPath,
               resolvedTarget != expectedResolvedPath {
                throw SaveVaultError.unapprovedSaveRoot(rootID: spec.rootID)
            }
            if spec.rootID.hasPrefix("custom-"),
               SaveRootIDGenerator.customRootID(expandedPath: resolvedTarget) != spec.rootID {
                throw SaveVaultError.unapprovedSaveRoot(rootID: spec.rootID)
            }

            // Open the symlink-free approved target ONCE via component-wise `openat(..., O_NOFOLLOW)`
            // so snapshot enumeration and file reading NEVER re-resolve paths or follow a swapped parent symlink!
            let desc: HeldDirectoryDescriptor
            do {
                desc = try HeldDirectoryDescriptor(directoryPath: resolvedTarget, rejectSymlinks: true)
            } catch DurableIOError.openFailed(_, errno: let code) where code == ENOENT || code == ENOTDIR {
                rootEntries.append(SaveManifestRootEntry(
                    rootID: spec.rootID,
                    canonicalPath: resolvedTarget,
                    isolation: spec.isolation,
                    status: .empty,
                    fileCount: 0,
                    totalBytes: 0,
                    globPatterns: spec.globPatterns
                ))
                continue
            } catch DurableIOError.volumeUnmounted {
                rootEntries.append(SaveManifestRootEntry(
                    rootID: spec.rootID,
                    canonicalPath: resolvedTarget,
                    isolation: spec.isolation,
                    status: .unavailable,
                    fileCount: 0,
                    totalBytes: 0,
                    globPatterns: spec.globPatterns
                ))
                continue
            }
            defer { desc.close() }

            let canonicalRoot = desc.canonicalPath
            let discovered = try desc.enumerateSafeFiles(globPatterns: spec.globPatterns, globMatcher: Self.matchesGlob)

            if discovered.isEmpty {
                rootEntries.append(SaveManifestRootEntry(
                    rootID: spec.rootID,
                    canonicalPath: canonicalRoot,
                    isolation: spec.isolation,
                    status: .empty,
                    fileCount: 0,
                    totalBytes: 0,
                    globPatterns: spec.globPatterns
                ))
                continue
            }

            var rootBytes: Int64 = 0
            for relativePath in discovered {
                let fileInfo = try desc.readRegularFileData(relativePath: relativePath)
                let sha = DurableFileIO.sha256Data(fileInfo.data)
                try storeBlobDurably(data: fileInfo.data, sha256: sha, inRoot: vaultRootURL)
                let entry = SaveManifestFileEntry(
                    rootID: spec.rootID,
                    relativePath: relativePath,
                    blobSHA256: sha,
                    byteSize: Int64(fileInfo.data.count),
                    modifiedAt: fileInfo.modifiedAt,
                    posixPermissions: fileInfo.posixPermissions
                )
                fileEntries.append(entry)
                rootBytes += Int64(fileInfo.data.count)
            }

            rootEntries.append(SaveManifestRootEntry(
                rootID: spec.rootID,
                canonicalPath: canonicalRoot,
                isolation: spec.isolation,
                status: .captured,
                fileCount: discovered.count,
                totalBytes: rootBytes,
                globPatterns: spec.globPatterns
            ))
        }

        let sortedRoots = rootEntries.sorted { $0.rootID < $1.rootID }
        let sortedFiles = fileEntries.sorted { ($0.rootID, $0.relativePath) < ($1.rootID, $1.relativePath) }
        let contentHash = Self.computeContentHash(roots: sortedRoots, files: sortedFiles)

        // Deduplicate unchanged post-exit snapshots!
        if trigger == .postExit,
           let latest = try await repository.fetchLatestSaveSnapshot(gameID: gameID),
           latest.contentHash == contentHash {
            return .unchanged(latest)
        }

        let now = nowProvider()
        let snapshotID = UUID().uuidString.lowercased()
        let manifest = SaveSnapshotManifest(
            gameID: gameID,
            createdAt: now,
            trigger: trigger,
            roots: sortedRoots,
            files: sortedFiles,
            unsupportedRegistryPaths: savePlan.unsupportedRegistryPaths,
            usesSteamCloud: savePlan.usesSteamCloud
        )
        let manifestData = try Self.encodeManifest(manifest)
        let manifestJSON = String(decoding: manifestData, as: UTF8.self)

        let manifestURL = try validatedVaultManifestURL(gameID: gameID, snapshotID: snapshotID, inRoot: vaultRootURL)
        try DurableFileIO.atomicWriteDurable(manifestData, to: manifestURL, mode: 0o644)

        let totalBytes = sortedFiles.reduce(Int64(0)) { $0 + $1.byteSize }
        let record = SaveSnapshotRecord(
            id: snapshotID,
            gameID: gameID,
            deviceID: deviceID,
            createdAt: now,
            trigger: trigger,
            contentHash: contentHash,
            fileCount: sortedFiles.count,
            totalBytes: totalBytes,
            manifestJSON: manifestJSON,
            note: note,
            updatedAt: now
        )
        try await repository.insertSaveSnapshot(record)
        return .created(record)
    }

    private static func isRootTargetMounted(path: String, availabilityCheckPaths: [String]) -> Bool {
        guard DurableFileIO.isTargetVolumeMounted(forPath: path) else { return false }
        for alias in availabilityCheckPaths {
            if !DurableFileIO.isTargetVolumeMounted(forPath: alias) {
                return false
            }
        }
        return true
    }

    /// Resolves symlinks ONCE in pre-flight, verifies mount/dangling-alias safety, checks
    /// `expectedResolvedPath` (for ALL root types: Ludusavi, Wine, Emulator, Custom) and
    /// `customRootID` (for `custom-` roots), and returns the symlink-free resolved target path
    /// so subsequent directory opens NEVER follow a live symlink again.
    private static func resolveAndVerifyApprovedTarget(
        path: String,
        rootID: String,
        expectedResolvedPath: String?,
        availabilityCheckPaths: [String]
    ) throws -> String {
        guard isRootTargetMounted(path: path, availabilityCheckPaths: availabilityCheckPaths) else {
            throw DurableIOError.volumeUnmounted(path: path)
        }
        let resolvedTarget = DurableFileIO.resolveSymlinkComponentsOnly(path)
        guard DurableFileIO.isTargetVolumeMounted(forPath: resolvedTarget) else {
            throw DurableIOError.volumeUnmounted(path: resolvedTarget)
        }
        if let expectedResolvedPath, resolvedTarget != expectedResolvedPath {
            throw SaveVaultError.unapprovedSaveRoot(rootID: rootID)
        }
        if rootID.hasPrefix("custom-"),
           SaveRootIDGenerator.customRootID(expandedPath: resolvedTarget) != rootID {
            throw SaveVaultError.unapprovedSaveRoot(rootID: rootID)
        }
        return resolvedTarget
    }

    // MARK: - Journaled Multi-Root Restore (Approved-Root Bound, Descriptor-Bound, 10-Step Protocol)

    private struct ApprovedRestoreRoot {
        let rootID: String
        let approvedPath: String
        let expectedResolvedPath: String?
        let availabilityCheckPaths: [String]
        let isolation: SaveIsolationMode
        let globPatterns: [String]
        let snapshotStatus: SaveRootStatus
    }

    public func restoreSnapshot(
        _ snapshot: SaveSnapshotRecord,
        approvedSavePlan: ResolvedSavePlan,
        faultInjection: RestoreFaultInjection = .none
    ) async throws -> RestoreOutcome {
        await ensureStartupRecoveryCompleted()
        guard approvedSavePlan.gameID == snapshot.gameID else {
            throw SaveVaultError.savePlanGameMismatch(
                snapshotGameID: snapshot.gameID,
                planGameID: approvedSavePlan.gameID
            )
        }
        guard snapshot.trigger != .undo else {
            throw SaveVaultError.undoSnapshotNotRestorable
        }
        guard let manifest = snapshot.decodedManifest else {
            throw SaveVaultError.missingManifest(snapshot.id)
        }
        guard manifest.gameID == snapshot.gameID else {
            throw SaveVaultError.savePlanGameMismatch(
                snapshotGameID: manifest.gameID,
                planGameID: approvedSavePlan.gameID
            )
        }

        // Safety snapshots (`.preRestore`) hold ONLY the original inverse write-set, NOT a full-root snapshot!
        // Route them through the inverse write-set undo path so ordinary full-root pruning can NEVER delete
        // out-of-scope files — and reject already-consumed safety snapshots!
        if snapshot.trigger == .preRestore {
            guard let undoSet = manifest.undoWriteSet else {
                throw SaveVaultError.missingManifest(snapshot.id)
            }
            let consumed = try await consumedRestoreIDs(for: snapshot.gameID)
            if consumed.contains(undoSet.sourceRestoreID) {
                throw SaveVaultError.undoAlreadyConsumed(restoreID: undoSet.sourceRestoreID)
            }
            guard DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path) else {
                throw SaveVaultError.vaultUnavailable(vaultRootURL.path)
            }
            let undoRes = try await executeInverseWriteSetUndo(
                gameID: snapshot.gameID,
                undoSet: undoSet,
                approvedSavePlan: approvedSavePlan,
                blobSourceRoot: vaultRootURL,
                usedLocalRecoveryCopy: false,
                faultInjection: faultInjection
            )
            return RestoreOutcome(
                restoreID: undoSet.sourceRestoreID,
                preRestoreSnapshotID: undoRes.undoSnapshotID ?? snapshot.id,
                restoredFileCount: undoRes.restoredFileCount,
                prunedFileCount: undoRes.deletedCreatedFileCount,
                promotedToVault: true
            )
        }

        // Bind EVERY eligible manifest `rootID` strictly to its approved machine-local `SavePathSpec`!
        // Reject duplicate `rootID`s explicitly instead of trapping in `Dictionary(uniqueKeysWithValues:)`.
        var specByRootID: [String: SavePathSpec] = [:]
        for spec in approvedSavePlan.specs {
            if specByRootID[spec.rootID] != nil {
                throw SaveVaultError.duplicateSaveRootID(rootID: spec.rootID)
            }
            specByRootID[spec.rootID] = spec
        }
        var approvedRoots: [ApprovedRestoreRoot] = []
        var seenManifestRootIDs: Set<String> = []
        for root in manifest.roots {
            if !seenManifestRootIDs.insert(root.rootID).inserted {
                throw SaveVaultError.duplicateSaveRootID(rootID: root.rootID)
            }
            if root.status == .unavailable { continue }
            guard let spec = specByRootID[root.rootID] else {
                throw SaveVaultError.unapprovedSaveRoot(rootID: root.rootID)
            }
            if root.status == .empty && spec.isolation != .gameScoped {
                continue
            }
            approvedRoots.append(ApprovedRestoreRoot(
                rootID: spec.rootID,
                approvedPath: spec.path,
                expectedResolvedPath: spec.expectedResolvedPath,
                availabilityCheckPaths: spec.availabilityCheckPaths,
                isolation: spec.isolation,
                globPatterns: spec.globPatterns,
                snapshotStatus: root.status
            ))
        }
        guard !approvedRoots.isEmpty else {
            throw SaveVaultError.noSaveRootsConfigured
        }

        let restoreID = UUID().uuidString.lowercased()
        let lockOwner = "restore-\(restoreID)"

        // Step 1: Acquire game + shared-container locks on approved local roots!
        try await sessionMonitor.acquireExternalLock(
            ownerID: lockOwner,
            gameID: snapshot.gameID,
            protectedSaveRoots: approvedRoots.map(\.approvedPath)
        )
        var lockOwnerActive: String? = lockOwner

        func releaseRestoreLockIfHeld() async {
            if let owner = lockOwnerActive {
                lockOwnerActive = nil
                await sessionMonitor.releaseExternalLock(ownerID: owner)
            }
        }

        func upgradeRestoreLockToPendingRecovery(roots: [String]) async {
            if let owner = lockOwnerActive {
                lockOwnerActive = nil
                await sessionMonitor.upgradeExternalLockToPendingRecovery(
                    fromOwnerID: owner,
                    toOwnerID: "recovery-\(restoreID)",
                    gameID: snapshot.gameID,
                    protectedSaveRoots: roots
                )
            }
        }

        do {
            let outcome = try await performRestoreSnapshot(
                snapshot: snapshot,
                manifest: manifest,
                approvedRoots: approvedRoots,
                restoreID: restoreID,
                faultInjection: faultInjection,
                releaseLockNow: releaseRestoreLockIfHeld,
                upgradeLockToRecovery: upgradeRestoreLockToPendingRecovery
            )
            await releaseRestoreLockIfHeld()
            return outcome
        } catch {
            await releaseRestoreLockIfHeld()
            throw error
        }
    }

    private func performRestoreSnapshot(
        snapshot: SaveSnapshotRecord,
        manifest: SaveSnapshotManifest,
        approvedRoots: [ApprovedRestoreRoot],
        restoreID: String,
        faultInjection: RestoreFaultInjection,
        releaseLockNow: () async -> Void,
        upgradeLockToRecovery: ([String]) async -> Void
    ) async throws -> RestoreOutcome {
        let fm = FileManager.default

        // Step 2a (PRE-FLIGHT BEFORE creating ANY missing root directories!):
        // Verify all target volumes are mounted, validate EVERY manifest relative path & symlink safety,
        // and verify EVERY referenced blob exists locally (not evicted `.icloud`) and passes SHA-256!
        let eligibleRootIDs = Set(approvedRoots.map(\.rootID))
        let targetFiles = manifest.files.filter { eligibleRootIDs.contains($0.rootID) }
        var verifiedTargetBlobs: [String: Data] = [:]

        var resolvedTargetByRootID: [String: String] = [:]
        for root in approvedRoots {
            resolvedTargetByRootID[root.rootID] = try Self.resolveAndVerifyApprovedTarget(
                path: root.approvedPath,
                rootID: root.rootID,
                expectedResolvedPath: root.expectedResolvedPath,
                availabilityCheckPaths: root.availabilityCheckPaths
            )
        }
        let rootByID = Dictionary(uniqueKeysWithValues: approvedRoots.map { ($0.rootID, $0) })
        for file in targetFiles {
            _ = try DurableFileIO.validatedRelativeComponents(file.relativePath)
            if let root = rootByID[file.rootID],
               let resolvedTarget = resolvedTargetByRootID[file.rootID] {
                if !root.globPatterns.isEmpty {
                    let checkPath = fm.fileExists(atPath: resolvedTarget)
                        ? resolvedTarget
                        : URL(fileURLWithPath: resolvedTarget).deletingLastPathComponent().path
                    let caseInsensitive = !DurableFileIO.isVolumeCaseSensitive(forPath: checkPath)
                    let allowed = root.globPatterns.contains {
                        Self.matchesGlob(file.relativePath, pattern: $0, caseInsensitive: caseInsensitive)
                    }
                    if !allowed {
                        throw SaveVaultError.unapprovedSaveFile(rootID: file.rootID, relativePath: file.relativePath)
                    }
                }
                if fm.fileExists(atPath: resolvedTarget) {
                    _ = try DurableFileIO.validatedFileURL(relativePath: file.relativePath, insideCanonicalRoot: resolvedTarget)
                }
            }
            if verifiedTargetBlobs[file.blobSHA256] == nil {
                verifiedTargetBlobs[file.blobSHA256] = try loadAndVerifyBlob(sha256: file.blobSHA256, fromRoot: vaultRootURL)
            }
        }

        // Step 2b: Atomically create any missing live root directories AND open & hold
        // component-wise `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` descriptors from `/` on the
        // ALREADY-RESOLVED symlink-free target paths (never following any parent or leaf symlink!).
        var heldDescriptors: [String: HeldDirectoryDescriptor] = [:]
        defer {
            for desc in heldDescriptors.values { desc.close() }
        }
        for root in approvedRoots {
            guard let resolvedTarget = resolvedTargetByRootID[root.rootID] else { continue }
            let desc = try HeldDirectoryDescriptor(
                directoryPath: resolvedTarget,
                rejectSymlinks: true,
                createIfMissing: true,
                mode: 0o755
            )
            heldDescriptors[root.rootID] = desc
        }

        // Step 5: Compute exact planned write-set using FILESYSTEM IDENTITY `(st_dev, st_ino)` (so case-insensitive
        // APFS `Slot.sav` vs `slot.sav` is NEVER misclassified as overwrite + prune!), and durably store
        // local `preRestore` safety blobs in strictly local `RestoreRecovery/<restoreId>/` (`0700`)!
        let recoveryDir = paths.restoreRecoveryDirectory.appendingPathComponent(restoreID, isDirectory: true)
        try ensureRecoveryDirectory0700(recoveryDir)

        var journalRoots: [RestoreJournalRootRecord] = []
        var overwrittenPaths: [SaveManifestFileEntry] = []
        var prunedPaths: [SaveManifestFileEntry] = []
        var createdPaths: [SaveCreatedFileRecord] = []
        var preRestoreRootEntries: [SaveManifestRootEntry] = []
        var preRestoreAllFiles: [SaveManifestFileEntry] = []

        for root in approvedRoots {
            guard let desc = heldDescriptors[root.rootID] else { continue }
            let liveFiles = try desc.enumerateSafeFiles(globPatterns: root.globPatterns, globMatcher: Self.matchesGlob)
            let rootTargetFiles = targetFiles.filter { $0.rootID == root.rootID }

            // Map every existing target path's filesystem `(st_dev, st_ino)` -> planned target SHA-256!
            var targetIdentityToSHA: [FileSystemIdentity: String] = [:]
            var targetRelToSHA: [String: String] = [:]
            for tf in rootTargetFiles {
                targetRelToSHA[tf.relativePath] = tf.blobSHA256
                if let fid = try desc.fileIdentity(forRelativePath: tf.relativePath) {
                    targetIdentityToSHA[fid] = tf.blobSHA256
                }
            }

            var rootLiveEntries: [SaveManifestFileEntry] = []
            var rootLiveBytes: Int64 = 0
            var backedUpIdentities: Set<FileSystemIdentity> = []

            for relativePath in liveFiles {
                let liveIdentity = try desc.fileIdentity(forRelativePath: relativePath)
                let matchedTargetSHA: String? = targetRelToSHA[relativePath]
                    ?? liveIdentity.flatMap { targetIdentityToSHA[$0] }
                let isOverwritten = matchedTargetSHA != nil
                let isPruned = !isOverwritten && root.isolation == .gameScoped
                guard isOverwritten || isPruned else { continue }

                let fileInfo = try desc.readRegularFileData(relativePath: relativePath)
                let sha = DurableFileIO.sha256Data(fileInfo.data)
                try storeBlobDurably(data: fileInfo.data, sha256: sha, inRoot: recoveryDir)

                let entry = SaveManifestFileEntry(
                    rootID: root.rootID,
                    relativePath: relativePath,
                    blobSHA256: sha,
                    byteSize: Int64(fileInfo.data.count),
                    modifiedAt: fileInfo.modifiedAt,
                    posixPermissions: fileInfo.posixPermissions,
                    restoredSHA256: matchedTargetSHA
                )
                if isOverwritten {
                    overwrittenPaths.append(entry)
                } else {
                    prunedPaths.append(entry)
                }
                if let liveIdentity { backedUpIdentities.insert(liveIdentity) }
                rootLiveEntries.append(entry)
                preRestoreAllFiles.append(entry)
                rootLiveBytes += Int64(fileInfo.data.count)
            }

            // Belt-and-suspenders: guarantee EVERY existing live file that ANY target write will touch
            // (including case-folded aliases on case-insensitive APFS) is backed up BEFORE mutating!
            for tf in rootTargetFiles {
                if let fid = try desc.fileIdentity(forRelativePath: tf.relativePath) {
                    if !backedUpIdentities.contains(fid) {
                        let fileInfo = try desc.readRegularFileData(relativePath: tf.relativePath)
                        let sha = DurableFileIO.sha256Data(fileInfo.data)
                        try storeBlobDurably(data: fileInfo.data, sha256: sha, inRoot: recoveryDir)
                        let data = fileInfo.data
                        let mtime = fileInfo.modifiedAt
                        let perms: UInt16? = fileInfo.posixPermissions
                        let entry = SaveManifestFileEntry(
                            rootID: root.rootID,
                            relativePath: tf.relativePath,
                            blobSHA256: sha,
                            byteSize: Int64(data.count),
                            modifiedAt: mtime,
                            posixPermissions: perms,
                            restoredSHA256: tf.blobSHA256
                        )
                        overwrittenPaths.append(entry)
                        backedUpIdentities.insert(fid)
                        rootLiveEntries.append(entry)
                        preRestoreAllFiles.append(entry)
                        rootLiveBytes += Int64(data.count)
                    }
                } else {
                    createdPaths.append(SaveCreatedFileRecord(
                        rootID: root.rootID,
                        relativePath: tf.relativePath,
                        restoredSHA256: tf.blobSHA256
                    ))
                }
            }

            journalRoots.append(RestoreJournalRootRecord(
                rootID: root.rootID,
                canonicalPath: desc.canonicalPath,
                volumeUUID: desc.expectedVolumeUUID,
                isolation: root.isolation,
                hadPreExistingFiles: !liveFiles.isEmpty,
                rootDeviceID: UInt64(UInt32(bitPattern: desc.rootIdentity.dev)),
                rootInode: UInt64(desc.rootIdentity.ino)
            ))

            preRestoreRootEntries.append(SaveManifestRootEntry(
                rootID: root.rootID,
                canonicalPath: desc.canonicalPath,
                isolation: root.isolation,
                status: rootLiveEntries.isEmpty ? .empty : .captured,
                fileCount: rootLiveEntries.count,
                totalBytes: rootLiveBytes,
                globPatterns: root.globPatterns
            ))
        }

        // Flush `RestoreRecovery/<restoreId>` and its `blobs/` hierarchy durably!
        try syncRecoveryBlobHierarchy(in: recoveryDir)

        let now = nowProvider()
        let preRestoreSnapshotID = UUID().uuidString.lowercased()
        let journalURL = recoveryDir.appendingPathComponent("restore-journal.json")

        // Step 6: Write `restore-journal.json` in phase `preparing` (`F_FULLFSYNC` + parent dir sync)
        var journal = RestoreJournalRecord(
            schemaVersion: 1,
            restoreID: restoreID,
            gameID: snapshot.gameID,
            targetSnapshotID: snapshot.id,
            preRestoreSnapshotID: preRestoreSnapshotID,
            createdAt: now,
            phase: .preparing,
            roots: journalRoots,
            overwrittenPaths: overwrittenPaths,
            prunedPaths: prunedPaths,
            createdPaths: createdPaths,
            unsupportedRegistryPaths: manifest.unsupportedRegistryPaths,
            usesSteamCloud: manifest.usesSteamCloud
        )
        try writeJournalDurably(journal, to: journalURL)

        // Step 7: Transition journal to `applying` (`F_FULLFSYNC`) INSIDE the guarded block so even a
        // post-rename directory sync error rolls back cleanly, re-verify every held FD's volumeUUID + inode,
        // and apply ALL writes & `.gameScoped` prunes strictly through the held directory descriptors!
        var appliedCount = 0
        do {
            journal.phase = .applying
            try writeJournalDurably(journal, to: journalURL)

            for desc in heldDescriptors.values {
                try desc.verifyVolumeUnchanged()
            }

            for file in targetFiles {
                guard let desc = heldDescriptors[file.rootID],
                      let blobData = verifiedTargetBlobs[file.blobSHA256] else { continue }
                let mode: mode_t = file.posixPermissions.map { mode_t($0) } ?? 0o644
                try desc.writeFileAtomicallyDurable(relativePath: file.relativePath, data: blobData, mode: mode)
                appliedCount += 1

                if (faultInjection == .failDuringApplyAfterFirstWrite || faultInjection == .failDuringApplyAndRollback) && appliedCount == 1 {
                    throw SaveVaultError.injectedFault("Simulated I/O failure mid-apply after first file write.")
                }
            }

            // Prune extra post-snapshot files strictly inside `.gameScoped` roots via `unlinkat` + parent dir F_FULLFSYNC!
            for pruned in prunedPaths {
                guard let desc = heldDescriptors[pruned.rootID] else { continue }
                _ = try desc.unlinkFileDurable(relativePath: pruned.relativePath)
            }

            // Step 8 (DURABLE FLUSH ORDER & COMMIT POINT — `applying` -> `promotingPreRestore`):
            // Every written file and every modified/pruned parent directory was F_FULLFSYNC'd above;
            // also F_FULLFSYNC every held root directory descriptor now.
            for desc in heldDescriptors.values {
                try desc.fullFsync()
            }

            // Write & flush the local `preRestore` undo manifest recording exact inverse write-set + original volumeUUIDs & inodes!
            let undoWriteSet = SaveUndoWriteSet(
                sourceRestoreID: restoreID,
                restoredFromSnapshotID: snapshot.id,
                roots: journalRoots.map {
                    SaveUndoRootInfo(
                        rootID: $0.rootID,
                        canonicalPath: $0.canonicalPath,
                        volumeUUID: $0.volumeUUID,
                        rootInode: $0.rootInode,
                        isolation: $0.isolation,
                        hadPreExistingFiles: $0.hadPreExistingFiles
                    )
                },
                overwrittenPaths: overwrittenPaths,
                prunedPaths: prunedPaths,
                createdPaths: createdPaths
            )
            let preRestoreManifest = SaveSnapshotManifest(
                gameID: snapshot.gameID,
                createdAt: now,
                trigger: .preRestore,
                roots: preRestoreRootEntries.sorted { $0.rootID < $1.rootID },
                files: preRestoreAllFiles.sorted { ($0.rootID, $0.relativePath) < ($1.rootID, $1.relativePath) },
                unsupportedRegistryPaths: manifest.unsupportedRegistryPaths,
                usesSteamCloud: manifest.usesSteamCloud,
                undoWriteSet: undoWriteSet
            )
            let preRestoreManifestData = try Self.encodeManifest(preRestoreManifest)
            let localUndoManifestURL = recoveryDir.appendingPathComponent("pre-restore-manifest.json")
            try DurableFileIO.atomicWriteDurable(preRestoreManifestData, to: localUndoManifestURL, mode: 0o600)

            // Atomically replace + flush `restore-journal.json` to `promotingPreRestore`!
            // THIS IS THE DURABLE COMMIT POINT OF THE RESTORE!
            journal.phase = .promotingPreRestore
            try writeJournalDurably(journal, to: journalURL)

            // Close held descriptors & release game/container locks NOW that the restore is committed!
            for desc in heldDescriptors.values { desc.close() }
            heldDescriptors.removeAll()
            await releaseLockNow()

            if faultInjection == .crashDuringPromotingPreRestore {
                return RestoreOutcome(
                    restoreID: restoreID,
                    preRestoreSnapshotID: preRestoreSnapshotID,
                    restoredFileCount: appliedCount,
                    prunedFileCount: prunedPaths.count,
                    promotedToVault: false
                )
            }

            // Step 9: Idempotently promote `preRestore` blobs & manifest into `<vaultRoot>` + SQLite!
            let promoted: Bool
            if faultInjection == .simulateVaultOfflineOnPromotion {
                promoted = false
            } else {
                promoted = await promotePreRestoreToVault(
                    recoveryDir: recoveryDir,
                    journal: journal,
                    preRestoreManifest: preRestoreManifest,
                    preRestoreManifestData: preRestoreManifestData
                )
            }

            return RestoreOutcome(
                restoreID: restoreID,
                preRestoreSnapshotID: preRestoreSnapshotID,
                restoredFileCount: appliedCount,
                prunedFileCount: prunedPaths.count,
                promotedToVault: promoted
            )
        } catch {
            // Guard: if the journal rename to `promotingPreRestore` already landed on disk before a post-rename
            // sync error, NEVER roll back a committed restore!
            if let diskData = try? Data(contentsOf: journalURL),
               let diskJournal = try? Self.decodeJournal(diskData),
               diskJournal.phase == .promotingPreRestore {
                for desc in heldDescriptors.values { desc.close() }
                heldDescriptors.removeAll()
                await releaseLockNow()
                return RestoreOutcome(
                    restoreID: restoreID,
                    preRestoreSnapshotID: preRestoreSnapshotID,
                    restoredFileCount: appliedCount,
                    prunedFileCount: prunedPaths.count,
                    promotedToVault: false
                )
            }

            for desc in heldDescriptors.values { desc.close() }
            heldDescriptors.removeAll()

            // Mid-apply failure -> ONLY roll back if ALL journaled volumes still match, AND ONLY delete
            // `recoveryDir` if BOTH rollback AND writing `.rolledBack` succeed with ZERO errors!
            if verifyAllJournalVolumesMatch(journal: journal) {
                do {
                    try rollbackApplyingJournal(
                        journal: journal,
                        recoveryDir: recoveryDir,
                        injectFailure: faultInjection == .failDuringApplyAndRollback
                    )
                    journal.phase = .rolledBack
                    try writeJournalDurably(journal, to: journalURL)
                    try? fm.removeItem(at: recoveryDir)
                } catch let rollbackErr {
                    // Rollback OR terminal journal write failed!
                    // PRESERVE `recoveryDir`, KEEP journal in `.applying`, and ATOMICALLY upgrade lock to pending recovery!
                    await upgradeLockToRecovery(journalRoots.map(\.canonicalPath))
                    throw SaveVaultError.rollbackIncompleteRecoveryPending(
                        restoreID: restoreID,
                        reason: rollbackErr.localizedDescription
                    )
                }
                throw SaveVaultError.restoreFailedAndRolledBack(underlying: error.localizedDescription)
            } else {
                // Volume unmounted/swapped mid-restore -> leave journal in `.applying` & ATOMICALLY upgrade lock!
                await upgradeLockToRecovery(journalRoots.map(\.canonicalPath))
                throw SaveVaultError.restoreDeferredVolumeMismatch(
                    restoreID: restoreID,
                    reason: error.localizedDescription
                )
            }
        }
    }

    // MARK: - One-Click Inverse-Write-Set Undo Restore (Consumed Durably, Newest Across Local & Vault!)

    /// Returns true if `gameID` has at least one unconsumed `preRestore` (local offline OR promoted in SQLite).
    public func hasUnconsumedUndo(for gameID: String) async -> Bool {
        (try? await selectNewestUnconsumedUndoCandidate(for: gameID)) != nil
    }

    private enum UndoCandidateSource {
        case localRecovery(LocalUndoBundle)
        case promotedVault(SaveSnapshotRecord, SaveUndoWriteSet)
    }

    private struct UndoCandidate {
        let createdAt: Date
        let sourceRestoreID: String
        let source: UndoCandidateSource
    }

    private func consumedRestoreIDs(for gameID: String) async throws -> Set<String> {
        let snapshots = try await repository.fetchSaveSnapshots(gameID: gameID)
        var consumed: Set<String> = []
        for snap in snapshots where snap.trigger == .undo {
            if let id = snap.decodedManifest?.undidRestoreID {
                consumed.insert(id)
            }
        }
        // Also scan durable local `.committingUndo` journals so a committed Undo whose SQLite insert
        // failed/crashed is STILL recognized as consumed and can NEVER be executed twice!
        let fm = FileManager.default
        let baseDir = paths.restoreRecoveryDirectory
        if fm.fileExists(atPath: baseDir.path),
           let entries = try? fm.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: nil) {
            for dir in entries {
                let jURL = dir.appendingPathComponent("restore-journal.json")
                if let jData = try? Data(contentsOf: jURL),
                   let journal = try? Self.decodeJournal(jData),
                   journal.phase == .committingUndo,
                   journal.gameID == gameID {
                    consumed.insert(journal.targetSnapshotID)
                }
            }
        }
        return consumed
    }

    private func selectNewestUnconsumedUndoCandidate(for gameID: String) async throws -> UndoCandidate? {
        let consumed = try await consumedRestoreIDs(for: gameID)
        var candidates: [UndoCandidate] = []

        for local in pendingLocalUndosInternal(for: gameID) {
            guard let undoSet = local.manifest.undoWriteSet,
                  !consumed.contains(undoSet.sourceRestoreID) else { continue }
            candidates.append(UndoCandidate(
                createdAt: local.manifest.createdAt,
                sourceRestoreID: undoSet.sourceRestoreID,
                source: .localRecovery(local)
            ))
        }

        let snapshots = try await repository.fetchSaveSnapshots(gameID: gameID)
        for snap in snapshots where snap.trigger == .preRestore {
            guard let undoSet = snap.decodedManifest?.undoWriteSet,
                  !consumed.contains(undoSet.sourceRestoreID) else { continue }
            candidates.append(UndoCandidate(
                createdAt: snap.createdAt,
                sourceRestoreID: undoSet.sourceRestoreID,
                source: .promotedVault(snap, undoSet)
            ))
        }

        return candidates.max(by: { $0.createdAt < $1.createdAt })
    }

    public func undoLastRestore(
        for gameID: String,
        gameTitle: String = "Game",
        approvedSavePlan: ResolvedSavePlan? = nil,
        faultInjection: RestoreFaultInjection = .none
    ) async throws -> UndoRestoreOutcome {
        await ensureStartupRecoveryCompleted()
        guard let candidate = try await selectNewestUnconsumedUndoCandidate(for: gameID) else {
            throw SaveVaultError.noUndoAvailable(gameTitle)
        }

        if let approvedSavePlan, approvedSavePlan.gameID != gameID {
            throw SaveVaultError.savePlanGameMismatch(
                snapshotGameID: gameID,
                planGameID: approvedSavePlan.gameID
            )
        }
        switch candidate.source {
        case let .localRecovery(local):
            guard let undoSet = local.manifest.undoWriteSet else {
                throw SaveVaultError.noUndoAvailable(gameTitle)
            }
            let outcome = try await executeInverseWriteSetUndo(
                gameID: gameID,
                undoSet: undoSet,
                approvedSavePlan: approvedSavePlan,
                blobSourceRoot: local.recoveryDir,
                usedLocalRecoveryCopy: true,
                faultInjection: faultInjection
            )
            // Only retire the local `promotingPreRestore` directory when Undo actually consumed it!
            if outcome.undoSnapshotID != nil {
                var finishedJournal = local.journal
                finishedJournal.phase = .committed
                try? writeJournalDurably(finishedJournal, to: local.recoveryDir.appendingPathComponent("restore-journal.json"))
                try? FileManager.default.removeItem(at: local.recoveryDir)
            }
            return outcome

        case let .promotedVault(_, undoSet):
            guard DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path) else {
                throw SaveVaultError.vaultUnavailable(vaultRootURL.path)
            }
            return try await executeInverseWriteSetUndo(
                gameID: gameID,
                undoSet: undoSet,
                approvedSavePlan: approvedSavePlan,
                blobSourceRoot: vaultRootURL,
                usedLocalRecoveryCopy: false,
                faultInjection: faultInjection
            )
        }
    }

    private func executeInverseWriteSetUndo(
        gameID: String,
        undoSet: SaveUndoWriteSet,
        approvedSavePlan: ResolvedSavePlan?,
        blobSourceRoot: URL,
        usedLocalRecoveryCopy: Bool,
        faultInjection: RestoreFaultInjection
    ) async throws -> UndoRestoreOutcome {
        let undoID = UUID().uuidString.lowercased()
        let lockOwner = "undo-\(undoID)"

        // Bind undo roots AND current approved globPatterns to approvedSavePlan when provided
        // so Undo can NEVER write or delete outside the current approved root or glob scope!
        var approvedByID: [String: SavePathSpec] = [:]
        for spec in (approvedSavePlan?.specs ?? []) {
            if approvedByID[spec.rootID] != nil {
                throw SaveVaultError.duplicateSaveRootID(rootID: spec.rootID)
            }
            approvedByID[spec.rootID] = spec
        }
        var seenUndoRootIDs: Set<String> = []
        for root in undoSet.roots {
            if !seenUndoRootIDs.insert(root.rootID).inserted {
                throw SaveVaultError.duplicateSaveRootID(rootID: root.rootID)
            }
        }
        let resolvedRoots: [(
            root: SaveUndoRootInfo,
            targetPath: String,
            expectedResolvedPath: String?,
            availabilityCheckPaths: [String],
            globPatterns: [String]
        )] = try undoSet.roots.map { root in
            if approvedSavePlan != nil {
                guard let spec = approvedByID[root.rootID] else {
                    throw SaveVaultError.unapprovedSaveRoot(rootID: root.rootID)
                }
                return (root, spec.path, spec.expectedResolvedPath, spec.availabilityCheckPaths, spec.globPatterns)
            }
            return (root, root.canonicalPath, nil, [], [])
        }

        try await sessionMonitor.acquireExternalLock(
            ownerID: lockOwner,
            gameID: gameID,
            protectedSaveRoots: resolvedRoots.map(\.targetPath)
        )
        var lockOwnerActive: String? = lockOwner

        func releaseUndoLockIfHeld() async {
            if let owner = lockOwnerActive {
                lockOwnerActive = nil
                await sessionMonitor.releaseExternalLock(ownerID: owner)
            }
        }

        func upgradeUndoLockToPendingRecovery(roots: [String]) async {
            if let owner = lockOwnerActive {
                lockOwnerActive = nil
                await sessionMonitor.upgradeExternalLockToPendingRecovery(
                    fromOwnerID: owner,
                    toOwnerID: "recovery-\(undoID)",
                    gameID: gameID,
                    protectedSaveRoots: roots
                )
            }
        }

        do {
            let outcome = try await performInverseWriteSetUndo(
                undoID: undoID,
                gameID: gameID,
                undoSet: undoSet,
                resolvedRoots: resolvedRoots,
                hasApprovedSavePlan: approvedSavePlan != nil,
                blobSourceRoot: blobSourceRoot,
                usedLocalRecoveryCopy: usedLocalRecoveryCopy,
                faultInjection: faultInjection,
                upgradeLockToRecovery: upgradeUndoLockToPendingRecovery
            )
            await releaseUndoLockIfHeld()
            return outcome
        } catch {
            await releaseUndoLockIfHeld()
            throw error
        }
    }

    private func performInverseWriteSetUndo(
        undoID: String,
        gameID: String,
        undoSet: SaveUndoWriteSet,
        resolvedRoots: [(
            root: SaveUndoRootInfo,
            targetPath: String,
            expectedResolvedPath: String?,
            availabilityCheckPaths: [String],
            globPatterns: [String]
        )],
        hasApprovedSavePlan: Bool,
        blobSourceRoot: URL,
        usedLocalRecoveryCopy: Bool,
        faultInjection: RestoreFaultInjection,
        upgradeLockToRecovery: ([String]) async -> Void
    ) async throws -> UndoRestoreOutcome {
        let fm = FileManager.default
        let filesToRestore = undoSet.overwrittenPaths + undoSet.prunedPaths
        let rootInfoByID = Dictionary(uniqueKeysWithValues: resolvedRoots.map { ($0.root.rootID, $0) })

        // Pre-flight BEFORE creating directories: resolve symlinks ONCE, validate volumes/aliases/targets,
        // paths, approved globs, and ALL blobs! Use the symlink-free resolved target for every later step.
        var effectiveTargetByRootID: [String: String] = [:]
        for item in resolvedRoots {
            if hasApprovedSavePlan {
                effectiveTargetByRootID[item.root.rootID] = try Self.resolveAndVerifyApprovedTarget(
                    path: item.targetPath,
                    rootID: item.root.rootID,
                    expectedResolvedPath: item.expectedResolvedPath,
                    availabilityCheckPaths: item.availabilityCheckPaths
                )
            } else {
                guard DurableFileIO.isTargetVolumeMounted(forPath: item.targetPath) else {
                    throw DurableIOError.volumeUnmounted(path: item.targetPath)
                }
                var targetStat = stat()
                if Darwin.lstat(item.targetPath, &targetStat) == 0,
                   (targetStat.st_mode & S_IFMT) == S_IFLNK {
                    throw DurableIOError.symlinkRejected(path: item.targetPath)
                }
                if DurableFileIO.resolveSymlinkComponentsOnly(item.targetPath) != item.targetPath {
                    throw DurableIOError.symlinkRejected(path: item.targetPath)
                }
                effectiveTargetByRootID[item.root.rootID] = item.targetPath
            }
        }
        func verifyAllowedByCurrentGlob(rootID: String, relativePath: String) throws {
            guard let item = rootInfoByID[rootID],
                  !item.globPatterns.isEmpty,
                  let effectiveTarget = effectiveTargetByRootID[rootID] else { return }
            let checkPath = fm.fileExists(atPath: effectiveTarget)
                ? effectiveTarget
                : URL(fileURLWithPath: effectiveTarget).deletingLastPathComponent().path
            let caseInsensitive = !DurableFileIO.isVolumeCaseSensitive(forPath: checkPath)
            let allowed = item.globPatterns.contains {
                Self.matchesGlob(relativePath, pattern: $0, caseInsensitive: caseInsensitive)
            }
            if !allowed {
                throw SaveVaultError.unapprovedSaveFile(rootID: rootID, relativePath: relativePath)
            }
        }
        var verifiedBlobs: [String: Data] = [:]
        for entry in filesToRestore {
            _ = try DurableFileIO.validatedRelativeComponents(entry.relativePath)
            try verifyAllowedByCurrentGlob(rootID: entry.rootID, relativePath: entry.relativePath)
            if verifiedBlobs[entry.blobSHA256] == nil {
                verifiedBlobs[entry.blobSHA256] = try loadAndVerifyBlob(sha256: entry.blobSHA256, fromRoot: blobSourceRoot)
            }
        }
        for created in undoSet.createdPaths {
            _ = try DurableFileIO.validatedRelativeComponents(created.relativePath)
            try verifyAllowedByCurrentGlob(rootID: created.rootID, relativePath: created.relativePath)
        }

        var heldDescriptors: [String: HeldDirectoryDescriptor] = [:]
        defer {
            for desc in heldDescriptors.values { desc.close() }
        }
        for item in resolvedRoots {
            guard let effectiveTarget = effectiveTargetByRootID[item.root.rootID] else { continue }
            // Atomically create any missing directories + open component-wise via `openat(..., O_NOFOLLOW)`
            // from `/`, enforcing original `volumeUUID` and `rootInode` when nil-plan Undo opens an
            // existing directory (never following any parent or leaf symlink!).
            let expectedInode: ino_t? = !hasApprovedSavePlan
                ? item.root.rootInode.map { ino_t($0) }
                : nil
            heldDescriptors[item.root.rootID] = try HeldDirectoryDescriptor(
                directoryPath: effectiveTarget,
                expectedVolumeUUID: item.root.volumeUUID,
                expectedInode: expectedInode,
                rejectSymlinks: true,
                createIfMissing: true,
                mode: 0o755
            )
        }

        // Journal Undo locally (`RestoreRecovery/<undoID>/`) AND back up current pre-undo state for `.undo` snapshot!
        let undoRecoveryDir = paths.restoreRecoveryDirectory.appendingPathComponent(undoID, isDirectory: true)
        try ensureRecoveryDirectory0700(undoRecoveryDir)

        var undoBackupOverwritten: [SaveManifestFileEntry] = []
        var undoBackupPruned: [SaveManifestFileEntry] = []
        var undoCreated: [SaveCreatedFileRecord] = []
        var eligibleOverwrittenRestores: [SaveManifestFileEntry] = []
        var eligiblePrunedRestores: [SaveManifestFileEntry] = []
        var eligibleDeletions: [SaveCreatedFileRecord] = []
        var preservedConflicts: [String] = []

        // 1. Check overwritten files: compare current live SHA-256 against `restoredSHA256` so user edits
        //    made AFTER the restore are preserved (not silently overwritten)!
        for entry in undoSet.overwrittenPaths {
            guard let desc = heldDescriptors[entry.rootID] else { continue }
            let liveSHA = try desc.sha256OfFile(relativePath: entry.relativePath)
            if let liveSHA, let expectedPostRestoreSHA = entry.restoredSHA256, liveSHA != expectedPostRestoreSHA {
                preservedConflicts.append(entry.relativePath)
                continue
            }
            if liveSHA != nil {
                let fileInfo = try desc.readRegularFileData(relativePath: entry.relativePath)
                let sha = DurableFileIO.sha256Data(fileInfo.data)
                try storeBlobDurably(data: fileInfo.data, sha256: sha, inRoot: undoRecoveryDir)
                undoBackupOverwritten.append(SaveManifestFileEntry(
                    rootID: entry.rootID,
                    relativePath: entry.relativePath,
                    blobSHA256: sha,
                    byteSize: Int64(fileInfo.data.count),
                    modifiedAt: fileInfo.modifiedAt,
                    posixPermissions: fileInfo.posixPermissions
                ))
            } else {
                undoCreated.append(SaveCreatedFileRecord(
                    rootID: entry.rootID,
                    relativePath: entry.relativePath,
                    restoredSHA256: entry.blobSHA256
                ))
            }
            eligibleOverwrittenRestores.append(entry)
        }

        // 2. Check pruned files: if a brand new file now exists at a pruned path with different content, preserve it!
        for entry in undoSet.prunedPaths {
            guard let desc = heldDescriptors[entry.rootID] else { continue }
            if let liveSHA = try desc.sha256OfFile(relativePath: entry.relativePath) {
                if liveSHA != entry.blobSHA256 {
                    preservedConflicts.append(entry.relativePath)
                    continue
                }
            } else {
                undoCreated.append(SaveCreatedFileRecord(
                    rootID: entry.rootID,
                    relativePath: entry.relativePath,
                    restoredSHA256: entry.blobSHA256
                ))
            }
            eligiblePrunedRestores.append(entry)
        }

        // 3. Check `createdPaths`: delete ONLY when live SHA-256 still matches `restoredSHA256`!
        for created in undoSet.createdPaths {
            guard let desc = heldDescriptors[created.rootID] else { continue }
            guard let currentHash = try desc.sha256OfFile(relativePath: created.relativePath) else { continue }
            if currentHash == created.restoredSHA256 {
                let fileInfo = try desc.readRegularFileData(relativePath: created.relativePath)
                try storeBlobDurably(data: fileInfo.data, sha256: currentHash, inRoot: undoRecoveryDir)
                undoBackupPruned.append(SaveManifestFileEntry(
                    rootID: created.rootID,
                    relativePath: created.relativePath,
                    blobSHA256: currentHash,
                    byteSize: Int64(fileInfo.data.count),
                    modifiedAt: fileInfo.modifiedAt,
                    posixPermissions: fileInfo.posixPermissions
                ))
                eligibleDeletions.append(created)
            } else {
                preservedConflicts.append(created.relativePath)
            }
        }

        // Zero-change Undo: if every file was modified by the user after the restore (so 0 files would
        // be restored and 0 created files deleted), do NOT write an empty `.undo` snapshot and do NOT
        // consume the Undo!
        let allEligibleRestores = eligibleOverwrittenRestores + eligiblePrunedRestores
        if allEligibleRestores.isEmpty && eligibleDeletions.isEmpty {
            try? fm.removeItem(at: undoRecoveryDir)
            return UndoRestoreOutcome(
                restoredFileCount: 0,
                deletedCreatedFileCount: 0,
                preservedConflictPaths: preservedConflicts,
                usedLocalRecoveryCopy: usedLocalRecoveryCopy,
                undoSnapshotID: nil
            )
        }

        try syncRecoveryBlobHierarchy(in: undoRecoveryDir)

        let undoJournalURL = undoRecoveryDir.appendingPathComponent("restore-journal.json")
        let undoRoots = resolvedRoots.compactMap { item -> RestoreJournalRootRecord? in
            guard let desc = heldDescriptors[item.root.rootID] else { return nil }
            return RestoreJournalRootRecord(
                rootID: item.root.rootID,
                canonicalPath: desc.canonicalPath,
                volumeUUID: desc.expectedVolumeUUID,
                isolation: item.root.isolation,
                hadPreExistingFiles: item.root.hadPreExistingFiles,
                rootDeviceID: UInt64(UInt32(bitPattern: desc.rootIdentity.dev)),
                rootInode: UInt64(desc.rootIdentity.ino)
            )
        }
        var undoJournal = RestoreJournalRecord(
            schemaVersion: 1,
            restoreID: undoID,
            gameID: gameID,
            targetSnapshotID: undoSet.sourceRestoreID,
            preRestoreSnapshotID: undoID,
            createdAt: nowProvider(),
            phase: .preparing,
            roots: undoRoots,
            overwrittenPaths: undoBackupOverwritten,
            prunedPaths: undoBackupPruned,
            createdPaths: undoCreated,
            unsupportedRegistryPaths: [],
            usesSteamCloud: false
        )
        try writeJournalDurably(undoJournal, to: undoJournalURL)

        var restoredCount = 0
        var deletedCreatedCount = 0

        do {
            undoJournal.phase = .applying
            try writeJournalDurably(undoJournal, to: undoJournalURL)

            for entry in allEligibleRestores {
                guard let desc = heldDescriptors[entry.rootID],
                      let data = verifiedBlobs[entry.blobSHA256] else { continue }
                let mode: mode_t = entry.posixPermissions.map { mode_t($0) } ?? 0o644
                try desc.writeFileAtomicallyDurable(relativePath: entry.relativePath, data: data, mode: mode)
                restoredCount += 1

                if (faultInjection == .failDuringApplyAfterFirstWrite || faultInjection == .failDuringApplyAndRollback) && restoredCount == 1 {
                    throw SaveVaultError.injectedFault("Simulated I/O failure mid-undo.")
                }
            }

            for created in eligibleDeletions {
                guard let desc = heldDescriptors[created.rootID] else { continue }
                if try desc.unlinkFileDurable(relativePath: created.relativePath) {
                    deletedCreatedCount += 1
                }
            }

            for desc in heldDescriptors.values {
                try desc.fullFsync()
            }

            if faultInjection == .failBeforeUndoCommit {
                throw SaveVaultError.injectedFault("Simulated I/O failure before undo commit point.")
            }

            // Prepare durable `.undo` audit record BEFORE crossing the commit point!
            let undoSnapID = UUID().uuidString.lowercased()
            let undoBackupFiles = (undoBackupOverwritten + undoBackupPruned).sorted { ($0.rootID, $0.relativePath) < ($1.rootID, $1.relativePath) }
            let vaultOnline = DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path)
            if vaultOnline {
                for entry in undoBackupFiles {
                    if let data = try? loadAndVerifyBlob(sha256: entry.blobSHA256, fromRoot: undoRecoveryDir) {
                        try? storeBlobDurably(data: data, sha256: entry.blobSHA256, inRoot: vaultRootURL)
                    }
                }
            }
            let undoManifestRoots = undoRoots.map { r in
                let filesInRoot = undoBackupFiles.filter { $0.rootID == r.rootID }
                return SaveManifestRootEntry(
                    rootID: r.rootID,
                    canonicalPath: r.canonicalPath,
                    isolation: r.isolation,
                    status: filesInRoot.isEmpty ? .empty : .captured,
                    fileCount: filesInRoot.count,
                    totalBytes: filesInRoot.reduce(Int64(0)) { $0 + $1.byteSize }
                )
            }
            let now = nowProvider()
            let undoManifest = SaveSnapshotManifest(
                gameID: gameID,
                createdAt: now,
                trigger: .undo,
                roots: undoManifestRoots,
                files: undoBackupFiles,
                undidRestoreID: undoSet.sourceRestoreID
            )
            let undoManifestData = try Self.encodeManifest(undoManifest)
            if vaultOnline,
               let undoManifestURL = try? validatedVaultManifestURL(gameID: gameID, snapshotID: undoSnapID, inRoot: vaultRootURL) {
                try? DurableFileIO.atomicWriteDurable(
                    undoManifestData,
                    to: undoManifestURL,
                    mode: 0o644
                )
            }
            let undoRecord = SaveSnapshotRecord(
                id: undoSnapID,
                gameID: gameID,
                deviceID: deviceID,
                createdAt: now,
                trigger: .undo,
                contentHash: Self.computeContentHash(roots: undoManifestRoots, files: undoBackupFiles),
                fileCount: undoBackupFiles.count,
                totalBytes: undoBackupFiles.reduce(Int64(0)) { $0 + $1.byteSize },
                manifestJSON: String(decoding: undoManifestData, as: UTF8.self),
                note: nil,
                updatedAt: now
            )

            // Write `undo-record.json` durably and cross the `.committingUndo` commit point BEFORE SQLite insert!
            // Any crash/error AFTER `.committingUndo` finishes forward on next startup and NEVER rolls back live files!
            let undoRecordData = try Self.encodeUndoRecord(undoRecord)
            try DurableFileIO.atomicWriteDurable(
                undoRecordData,
                to: undoRecoveryDir.appendingPathComponent("undo-record.json"),
                mode: 0o600
            )
            undoJournal.phase = .committingUndo
            try writeJournalDurably(undoJournal, to: undoJournalURL)

            if faultInjection == .crashDuringCommittingUndo {
                return UndoRestoreOutcome(
                    restoredFileCount: restoredCount,
                    deletedCreatedFileCount: deletedCreatedCount,
                    preservedConflictPaths: preservedConflicts,
                    usedLocalRecoveryCopy: usedLocalRecoveryCopy,
                    undoSnapshotID: undoSnapID
                )
            }

            try await repository.insertSaveSnapshot(undoRecord)

            // Transition undo journal to `committed` FIRST, THEN delete `RestoreRecovery/<undoID>/`!
            undoJournal.phase = .committed
            try writeJournalDurably(undoJournal, to: undoJournalURL)
            try? fm.removeItem(at: undoRecoveryDir)

            return UndoRestoreOutcome(
                restoredFileCount: restoredCount,
                deletedCreatedFileCount: deletedCreatedCount,
                preservedConflictPaths: preservedConflicts,
                usedLocalRecoveryCopy: usedLocalRecoveryCopy,
                undoSnapshotID: undoSnapID
            )
        } catch {
            // Guard: if `.committingUndo` or `.committed` already landed on disk, NEVER roll back!
            if let diskData = try? Data(contentsOf: undoJournalURL),
               let diskJournal = try? Self.decodeJournal(diskData),
               diskJournal.phase == .committingUndo || diskJournal.phase == .committed {
                for desc in heldDescriptors.values { desc.close() }
                heldDescriptors.removeAll()
                if let recData = try? Data(contentsOf: undoRecoveryDir.appendingPathComponent("undo-record.json")),
                   let rec = try? Self.decodeUndoRecord(recData) {
                    if (try? await repository.insertSaveSnapshot(rec)) != nil {
                        var done = diskJournal
                        done.phase = .committed
                        try? writeJournalDurably(done, to: undoJournalURL)
                        try? fm.removeItem(at: undoRecoveryDir)
                    }
                    return UndoRestoreOutcome(
                        restoredFileCount: restoredCount,
                        deletedCreatedFileCount: deletedCreatedCount,
                        preservedConflictPaths: preservedConflicts,
                        usedLocalRecoveryCopy: usedLocalRecoveryCopy,
                        undoSnapshotID: rec.id
                    )
                }
                return UndoRestoreOutcome(
                    restoredFileCount: restoredCount,
                    deletedCreatedFileCount: deletedCreatedCount,
                    preservedConflictPaths: preservedConflicts,
                    usedLocalRecoveryCopy: usedLocalRecoveryCopy,
                    undoSnapshotID: nil
                )
            }

            for desc in heldDescriptors.values { desc.close() }
            heldDescriptors.removeAll()

            if verifyAllJournalVolumesMatch(journal: undoJournal) {
                do {
                    try rollbackApplyingJournal(
                        journal: undoJournal,
                        recoveryDir: undoRecoveryDir,
                        injectFailure: faultInjection == .failDuringApplyAndRollback
                    )
                    undoJournal.phase = .rolledBack
                    try writeJournalDurably(undoJournal, to: undoJournalURL)
                    try? fm.removeItem(at: undoRecoveryDir)
                } catch let rollbackErr {
                    // Preserve journal + backup blobs AND atomically hold recovery lock!
                    await upgradeLockToRecovery(undoRoots.map(\.canonicalPath))
                    throw SaveVaultError.rollbackIncompleteRecoveryPending(
                        restoreID: undoID,
                        reason: rollbackErr.localizedDescription
                    )
                }
                throw SaveVaultError.restoreFailedAndRolledBack(underlying: error.localizedDescription)
            } else {
                // Volume mismatch during Undo -> keep journal in `.applying` & atomically upgrade lock!
                await upgradeLockToRecovery(undoRoots.map(\.canonicalPath))
                throw SaveVaultError.restoreDeferredVolumeMismatch(
                    restoreID: undoID,
                    reason: error.localizedDescription
                )
            }
        }
    }

    // MARK: - Phase-Safe Startup & Volume-Remount Crash Recovery

    public struct StartupRecoveryReport: Sendable, Equatable {
        public let discardedPreparingCount: Int
        public let rolledBackApplyingCount: Int
        public let deferredApplyingCount: Int
        public let promotedPendingCount: Int
        public let stillOfflinePromotionCount: Int
        public let cleanedTerminalCount: Int
        public let corruptedJournalCount: Int
    }

    /// Serialized, re-entrancy-safe startup & volume-remount crash recovery.
    /// Concurrent callers (e.g. overlapping `NSWorkspace.didMountNotification` events) coalesce cleanly
    /// into a follow-up pass so two callers can NEVER race on the same `RestoreRecovery/<id>/` directory!
    @discardableResult
    public func reconcilePendingRecoveriesOnStartup() async -> StartupRecoveryReport {
        if isReconcilingRecoveries {
            reconcilePendingAgain = true
            return await withCheckedContinuation { continuation in
                reconcileWaiters.append(continuation)
            }
        }

        isReconcilingRecoveries = true
        var lastReport = StartupRecoveryReport(
            discardedPreparingCount: 0,
            rolledBackApplyingCount: 0,
            deferredApplyingCount: 0,
            promotedPendingCount: 0,
            stillOfflinePromotionCount: 0,
            cleanedTerminalCount: 0,
            corruptedJournalCount: 0
        )

        repeat {
            reconcilePendingAgain = false
            lastReport = await performSingleReconcilePass()
        } while reconcilePendingAgain

        startupRecoveryCompleted = true
        isReconcilingRecoveries = false
        let waiters = reconcileWaiters
        reconcileWaiters.removeAll()
        for w in waiters { w.resume(returning: lastReport) }
        return lastReport
    }

    private func performSingleReconcilePass() async -> StartupRecoveryReport {
        // Snapshot held pending-recovery lock owners BEFORE reading `RestoreRecovery/` (with ZERO `await`
        // between this snapshot and the directory scan!). Because `restoreSnapshot`/`undoLastRestore` always
        // create `RestoreRecovery/<id>` synchronously BEFORE upgrading to `recovery-<id>`, a lock acquired
        // concurrently during an `await` inside this pass will NEVER appear in `heldPendingOwnersBeforeScan`
        // and can NEVER be falsely released as orphaned!
        let heldPendingOwnersBeforeScan = await sessionMonitor.pendingRecoveryLockOwners()

        let fm = FileManager.default
        let baseDir = paths.restoreRecoveryDirectory

        func isRecoveryDirectoryConfirmedAbsent(forOwner ownerID: String) -> Bool {
            let dirName: String
            if ownerID.hasPrefix("recovery-") {
                dirName = String(ownerID.dropFirst("recovery-".count))
            } else if ownerID.hasPrefix("corrupt-recovery-") {
                dirName = String(ownerID.dropFirst("corrupt-recovery-".count))
            } else {
                return false
            }
            guard !dirName.isEmpty, !dirName.contains("/") else { return false }
            var st = stat()
            return Darwin.lstat(baseDir.appendingPathComponent(dirName).path, &st) != 0 && errno == ENOENT
        }

        var baseStat = stat()
        if Darwin.lstat(baseDir.path, &baseStat) != 0 {
            let code = errno
            if code == ENOENT {
                lastCorruptedJournalCount = 0
                await sessionMonitor.setGlobalVaultRecoveryBarrier(nil)
                for staleOwner in activeCorruptLockOwners {
                    if isRecoveryDirectoryConfirmedAbsent(forOwner: staleOwner) {
                        await sessionMonitor.releaseExternalLock(ownerID: staleOwner)
                    }
                }
                activeCorruptLockOwners.removeAll()
                for orphanedOwner in heldPendingOwnersBeforeScan
                    where orphanedOwner.hasPrefix("recovery-") || orphanedOwner.hasPrefix("corrupt-recovery-") {
                    if isRecoveryDirectoryConfirmedAbsent(forOwner: orphanedOwner) {
                        await sessionMonitor.releaseExternalLock(ownerID: orphanedOwner)
                    }
                }
                return StartupRecoveryReport(
                    discardedPreparingCount: 0,
                    rolledBackApplyingCount: 0,
                    deferredApplyingCount: 0,
                    promotedPendingCount: 0,
                    stillOfflinePromotionCount: 0,
                    cleanedTerminalCount: 0,
                    corruptedJournalCount: 0
                )
            }
            // RestoreRecovery exists but cannot be stat'd (e.g. EACCES) -> FAIL CLOSED!
            lastCorruptedJournalCount = max(1, lastCorruptedJournalCount)
            await sessionMonitor.setGlobalVaultRecoveryBarrier(
                "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
            )
            return StartupRecoveryReport(
                discardedPreparingCount: 0,
                rolledBackApplyingCount: 0,
                deferredApplyingCount: 0,
                promotedPendingCount: 0,
                stillOfflinePromotionCount: 0,
                cleanedTerminalCount: 0,
                corruptedJournalCount: lastCorruptedJournalCount
            )
        }

        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: [.isDirectoryKey])
        } catch {
            // RestoreRecovery directory exists but cannot be read (e.g. chmod 000) -> FAIL CLOSED!
            lastCorruptedJournalCount = max(1, lastCorruptedJournalCount)
            await sessionMonitor.setGlobalVaultRecoveryBarrier(
                "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
            )
            return StartupRecoveryReport(
                discardedPreparingCount: 0,
                rolledBackApplyingCount: 0,
                deferredApplyingCount: 0,
                promotedPendingCount: 0,
                stillOfflinePromotionCount: 0,
                cleanedTerminalCount: 0,
                corruptedJournalCount: lastCorruptedJournalCount
            )
        }

        var discardedPreparing = 0
        var rolledBackApplying = 0
        var deferredApplying = 0
        var promotedPending = 0
        var stillOfflinePromotion = 0
        var cleanedTerminal = 0
        var corruptedJournal = 0
        var barrierReason: String?
        var seenCorruptLockOwners: Set<String> = []
        var seenActiveRecoveryOwners: Set<String> = []

        for recoveryDir in entries {
            var dirStat = stat()
            if Darwin.lstat(recoveryDir.path, &dirStat) != 0 {
                let code = errno
                if code == ENOENT { continue }
                corruptedJournal += 1
                barrierReason = "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
                continue
            }
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else { continue }
            let journalURL = recoveryDir.appendingPathComponent("restore-journal.json")

            // Discard ONLY when `lstat` confirms genuine `ENOENT`! Any permission/I/O error (e.g. `chmod 000`
            // on a recovery subdirectory) MUST preserve the backup and engage the global recovery barrier!
            var jStat = stat()
            if Darwin.lstat(journalURL.path, &jStat) != 0 {
                let code = errno
                if code == ENOENT {
                    try? fm.removeItem(at: recoveryDir)
                    discardedPreparing += 1
                } else {
                    corruptedJournal += 1
                    barrierReason = "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
                }
                continue
            }

            // If `restore-journal.json` EXISTS but fails to read or decode -> NEVER DELETE the backup directory,
            // AND preserve safety locks (game-specific ONLY if lock succeeds, else engage global barrier so we NEVER fail open)!
            let corruptOwner = "corrupt-recovery-\(recoveryDir.lastPathComponent)"
            guard let journalData = try? Data(contentsOf: journalURL),
                  var journal = try? Self.decodeJournal(journalData) else {
                corruptedJournal += 1
                let siblingManifestURL = recoveryDir.appendingPathComponent("pre-restore-manifest.json")
                if let mData = try? Data(contentsOf: siblingManifestURL),
                   let m = try? JSONDecoder().decode(SaveSnapshotManifest.self, from: mData) {
                    do {
                        try await sessionMonitor.acquireExternalLock(
                            ownerID: corruptOwner,
                            gameID: m.gameID,
                            protectedSaveRoots: m.roots.map(\.canonicalPath),
                            isPendingRecovery: true
                        )
                        seenCorruptLockOwners.insert(corruptOwner)
                    } catch {
                        // Could not lock game/shared container (e.g. another game currently holds it) -> fail CLOSED globally!
                        barrierReason = "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
                    }
                } else {
                    barrierReason = "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
                }
                continue
            }

            let holdsCorruptLock = activeCorruptLockOwners.contains(corruptOwner)
                || heldPendingOwnersBeforeScan.contains(corruptOwner)

            func releaseCorruptLockIfHeld() async {
                if holdsCorruptLock {
                    await sessionMonitor.releaseExternalLock(ownerID: corruptOwner)
                    activeCorruptLockOwners.remove(corruptOwner)
                }
            }

            switch journal.phase {
            case .preparing:
                try? fm.removeItem(at: recoveryDir)
                await releaseCorruptLockIfHeld()
                discardedPreparing += 1

            case .committed, .rolledBack:
                try? fm.removeItem(at: recoveryDir)
                await releaseCorruptLockIfHeld()
                cleanedTerminal += 1

            case .applying:
                let lockOwner = "recovery-\(journal.restoreID)"
                if holdsCorruptLock {
                    // Atomically transfer our own previously-held `corrupt-recovery-*` lock to `recovery-<id>`
                    // in a single actor turn (ZERO unlocked gap, and never self-blocks on Re-Check after repair!).
                    await sessionMonitor.upgradeExternalLockToPendingRecovery(
                        fromOwnerID: corruptOwner,
                        toOwnerID: lockOwner,
                        gameID: journal.gameID,
                        protectedSaveRoots: journal.roots.map(\.canonicalPath)
                    )
                    activeCorruptLockOwners.remove(corruptOwner)
                } else {
                    do {
                        try await sessionMonitor.acquireExternalLock(
                            ownerID: lockOwner,
                            gameID: journal.gameID,
                            protectedSaveRoots: journal.roots.map(\.canonicalPath),
                            isPendingRecovery: true
                        )
                    } catch {
                        // Could not acquire recovery lock -> engage global safety barrier instead of leaving unprotected!
                        deferredApplying += 1
                        barrierReason = "Save recovery is waiting for another game to finish. Launching games and Save Vault changes are paused to protect your saves."
                        continue
                    }
                }

                // Re-check via POSIX `lstat` after `await`: release lock ONLY on confirmed `ENOENT`!
                // If access failed mid-pass (e.g. `EACCES`), KEEP the recovery lock & engage the barrier!
                var postLockStat = stat()
                if Darwin.lstat(journalURL.path, &postLockStat) != 0 {
                    if errno == ENOENT {
                        await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
                    } else {
                        corruptedJournal += 1
                        seenActiveRecoveryOwners.insert(lockOwner)
                        barrierReason = "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
                    }
                    continue
                }

                if verifyAllJournalVolumesMatch(journal: journal) {
                    do {
                        try rollbackApplyingJournal(journal: journal, recoveryDir: recoveryDir)
                        journal.phase = .rolledBack
                        try writeJournalDurably(journal, to: journalURL)
                        try? fm.removeItem(at: recoveryDir)
                        await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
                        rolledBackApplying += 1
                    } catch {
                        // Rollback or terminal phase write failed -> keep recovery dir & lock intact!
                        seenActiveRecoveryOwners.insert(lockOwner)
                        deferredApplying += 1
                    }
                } else {
                    seenActiveRecoveryOwners.insert(lockOwner)
                    deferredApplying += 1
                }

            case .promotingPreRestore:
                // NEVER roll back! The restore ALREADY committed! Release any prior transient corrupt lock!
                await releaseCorruptLockIfHeld()
                let localManifestURL = recoveryDir.appendingPathComponent("pre-restore-manifest.json")
                if let manifestData = try? Data(contentsOf: localManifestURL),
                   let manifest = try? JSONDecoder().decode(SaveSnapshotManifest.self, from: manifestData) {
                    let promoted = await promotePreRestoreToVault(
                        recoveryDir: recoveryDir,
                        journal: journal,
                        preRestoreManifest: manifest,
                        preRestoreManifestData: manifestData
                    )
                    if promoted {
                        promotedPending += 1
                    } else {
                        stillOfflinePromotion += 1
                    }
                } else {
                    stillOfflinePromotion += 1
                }

            case .committingUndo:
                // NEVER roll back! The Undo live mutations ALREADY committed! Finish inserting `.undo` row forward!
                let undoRecURL = recoveryDir.appendingPathComponent("undo-record.json")
                if let recData = try? Data(contentsOf: undoRecURL),
                   let rec = try? Self.decodeUndoRecord(recData) {
                    await releaseCorruptLockIfHeld()
                    do {
                        try await repository.insertSaveSnapshot(rec)
                        journal.phase = .committed
                        try writeJournalDurably(journal, to: journalURL)
                        try? fm.removeItem(at: recoveryDir)
                        promotedPending += 1
                    } catch {
                        stillOfflinePromotion += 1
                    }
                } else {
                    corruptedJournal += 1
                    barrierReason = "Lar Games couldn't finish recovering your saves. Launching games and Save Vault changes are paused to protect your saves."
                }
            }
        }

        // Set/update global barrier BEFORE releasing any stale locks (zero window with neither barrier nor lock!).
        lastCorruptedJournalCount = corruptedJournal
        if let reason = barrierReason {
            await sessionMonitor.setGlobalVaultRecoveryBarrier(reason)
        } else {
            await sessionMonitor.setGlobalVaultRecoveryBarrier(nil)
        }

        // Release ONLY stale `corrupt-recovery-*` or orphaned `recovery-*` locks from BEFORE the scan
        // whose recovery directory is CONFIRMED ABSENT (`ENOENT`) on disk right now!
        // Keep tracking any still-held `corrupt-recovery-*` lock whose directory still exists so a later
        // repair pass can atomically hand it off or release it!
        var remainingCorruptOwners = seenCorruptLockOwners
        let staleCorruptOwners = activeCorruptLockOwners.subtracting(seenCorruptLockOwners)
        for staleOwner in staleCorruptOwners {
            if isRecoveryDirectoryConfirmedAbsent(forOwner: staleOwner) {
                await sessionMonitor.releaseExternalLock(ownerID: staleOwner)
            } else {
                remainingCorruptOwners.insert(staleOwner)
            }
        }
        activeCorruptLockOwners = remainingCorruptOwners

        let livePendingOwners = remainingCorruptOwners.union(seenActiveRecoveryOwners)
        for orphanedOwner in heldPendingOwnersBeforeScan.subtracting(livePendingOwners)
            where orphanedOwner.hasPrefix("recovery-") || orphanedOwner.hasPrefix("corrupt-recovery-") {
            if isRecoveryDirectoryConfirmedAbsent(forOwner: orphanedOwner) {
                await sessionMonitor.releaseExternalLock(ownerID: orphanedOwner)
            }
        }

        return StartupRecoveryReport(
            discardedPreparingCount: discardedPreparing,
            rolledBackApplyingCount: rolledBackApplying,
            deferredApplyingCount: deferredApplying,
            promotedPendingCount: promotedPending,
            stillOfflinePromotionCount: stillOfflinePromotion,
            cleanedTerminalCount: cleanedTerminal,
            corruptedJournalCount: corruptedJournal
        )
    }

    public func pendingLocalUndos(for gameID: String? = nil) -> [PendingLocalUndoInfo] {
        pendingLocalUndosInternal(for: gameID).map { item in
            PendingLocalUndoInfo(
                restoreID: item.journal.restoreID,
                gameID: item.journal.gameID,
                preRestoreSnapshotID: item.journal.preRestoreSnapshotID,
                createdAt: item.journal.createdAt,
                restoredFromSnapshotID: item.journal.targetSnapshotID
            )
        }.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - Internal Helpers

    private struct LocalUndoBundle {
        let recoveryDir: URL
        let journal: RestoreJournalRecord
        let manifest: SaveSnapshotManifest
    }

    private func pendingLocalUndosInternal(for gameID: String?) -> [LocalUndoBundle] {
        let fm = FileManager.default
        let baseDir = paths.restoreRecoveryDirectory
        guard fm.fileExists(atPath: baseDir.path),
              let entries = try? fm.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var results: [LocalUndoBundle] = []
        for dir in entries {
            let jURL = dir.appendingPathComponent("restore-journal.json")
            let mURL = dir.appendingPathComponent("pre-restore-manifest.json")
            guard let jData = try? Data(contentsOf: jURL),
                  let journal = try? Self.decodeJournal(jData),
                  journal.phase == .promotingPreRestore,
                  let mData = try? Data(contentsOf: mURL),
                  let manifest = try? JSONDecoder().decode(SaveSnapshotManifest.self, from: mData) else {
                continue
            }
            if let gameID, journal.gameID != gameID { continue }
            results.append(LocalUndoBundle(recoveryDir: dir, journal: journal, manifest: manifest))
        }
        return results
    }

    private func promotePreRestoreToVault(
        recoveryDir: URL,
        journal: RestoreJournalRecord,
        preRestoreManifest: SaveSnapshotManifest,
        preRestoreManifestData: Data
    ) async -> Bool {
        guard DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path) else {
            return false
        }
        do {
            try DurableFileIO.createDirectoryDurably(at: vaultRootURL, mode: 0o755)
            let neededHashes = Set(preRestoreManifest.files.map(\.blobSHA256))
            for sha in neededHashes {
                let blobData = try loadAndVerifyBlob(sha256: sha, fromRoot: recoveryDir)
                try storeBlobDurably(data: blobData, sha256: sha, inRoot: vaultRootURL)
                _ = try loadAndVerifyBlob(sha256: sha, fromRoot: vaultRootURL)
            }

            let vaultManifest = try validatedVaultManifestURL(
                gameID: journal.gameID,
                snapshotID: journal.preRestoreSnapshotID,
                inRoot: vaultRootURL
            )
            try DurableFileIO.atomicWriteDurable(preRestoreManifestData, to: vaultManifest, mode: 0o644)

            let contentHash = Self.computeContentHash(roots: preRestoreManifest.roots, files: preRestoreManifest.files)
            let totalBytes = preRestoreManifest.files.reduce(Int64(0)) { $0 + $1.byteSize }
            let record = SaveSnapshotRecord(
                id: journal.preRestoreSnapshotID,
                gameID: journal.gameID,
                deviceID: deviceID,
                createdAt: preRestoreManifest.createdAt,
                trigger: .preRestore,
                contentHash: contentHash,
                fileCount: preRestoreManifest.files.count,
                totalBytes: totalBytes,
                manifestJSON: String(decoding: preRestoreManifestData, as: UTF8.self),
                note: nil,
                updatedAt: nowProvider()
            )
            try await repository.insertSaveSnapshot(record)

            // Transition journal to `committed` FIRST (`F_FULLFSYNC`), THEN delete `RestoreRecovery/<restoreId>/`!
            var committedJournal = journal
            committedJournal.phase = .committed
            try writeJournalDurably(committedJournal, to: recoveryDir.appendingPathComponent("restore-journal.json"))
            try? FileManager.default.removeItem(at: recoveryDir)
            return true
        } catch {
            return false
        }
    }

    private func verifyAllJournalVolumesMatch(journal: RestoreJournalRecord) -> Bool {
        for root in journal.roots {
            guard DurableFileIO.isTargetVolumeMounted(forPath: root.canonicalPath),
                  let currentUUID = try? DurableFileIO.nonNilVolumeUUID(forExistingPath: root.canonicalPath),
                  currentUUID == root.volumeUUID else {
                return false
            }
            // Enforce original `volumeUUID` + `st_ino` (NEVER `st_dev`, which macOS reassigns dynamically
            // when an external APFS/ExFAT volume remounts!). Still detects same-volume replacement directories!
            if let expectedIno = root.rootInode {
                var st = stat()
                guard Darwin.lstat(root.canonicalPath, &st) == 0,
                      UInt64(st.st_ino) == expectedIno else {
                    return false
                }
            }
        }
        return true
    }

    /// Descriptor-bound rollback of ONLY the exact journaled write-set (`overwrittenPaths`, `prunedPaths`,
    /// and hash-matching `createdPaths`), continuing past individual entry errors and throwing if any failed.
    private func rollbackApplyingJournal(
        journal: RestoreJournalRecord,
        recoveryDir: URL,
        injectFailure: Bool = false
    ) throws {
        if injectFailure {
            throw SaveVaultError.injectedFault("Simulated I/O failure during rollback.")
        }

        // Open and hold descriptors verified against each root's exact recorded `volumeUUID` AND `st_ino`!
        var descriptors: [String: HeldDirectoryDescriptor] = [:]
        defer {
            for d in descriptors.values { d.close() }
        }
        for root in journal.roots {
            let expectedInode: ino_t? = root.rootInode.map { ino_t($0) }
            descriptors[root.rootID] = try HeldDirectoryDescriptor(
                directoryPath: root.canonicalPath,
                expectedVolumeUUID: root.volumeUUID,
                expectedInode: expectedInode,
                rejectSymlinks: true
            )
        }

        var errors: [String] = []

        for entry in (journal.overwrittenPaths + journal.prunedPaths) {
            guard let desc = descriptors[entry.rootID] else { continue }
            do {
                let blobData = try loadAndVerifyBlob(sha256: entry.blobSHA256, fromRoot: recoveryDir)
                let mode: mode_t = entry.posixPermissions.map { mode_t($0) } ?? 0o644
                try desc.writeFileAtomicallyDurable(relativePath: entry.relativePath, data: blobData, mode: mode)
            } catch {
                errors.append("\(entry.relativePath): \(error.localizedDescription)")
            }
        }

        // Delete `createdPaths` ONLY if their current on-disk SHA-256 matches `restoredSHA256`!
        for created in journal.createdPaths {
            guard let desc = descriptors[created.rootID] else { continue }
            do {
                if let actualHash = try desc.sha256OfFile(relativePath: created.relativePath),
                   actualHash == created.restoredSHA256 {
                    _ = try desc.unlinkFileDurable(relativePath: created.relativePath)
                }
            } catch {
                errors.append("\(created.relativePath): \(error.localizedDescription)")
            }
        }

        // Recursively sweep leftover `.lar-restore-tmp-*` temp files across every root & flush descriptors!
        for desc in descriptors.values {
            desc.sweepTempFilesRecursively()
            do {
                try desc.fullFsync()
            } catch {
                errors.append("\(desc.canonicalPath): \(error.localizedDescription)")
            }
        }

        if !errors.isEmpty {
            throw SaveVaultError.rollbackIncompleteRecoveryPending(
                restoreID: journal.restoreID,
                reason: errors.joined(separator: "; ")
            )
        }
    }

    private func waitForWriteSettle(specs: [SavePathSpec], settleMilliseconds: UInt64) async throws {
        func fingerprint() -> [String: (Int64, Double)] {
            var map: [String: (Int64, Double)] = [:]
            for spec in specs where Self.isRootTargetMounted(path: spec.path, availabilityCheckPaths: spec.availabilityCheckPaths) {
                let resolvedTarget = DurableFileIO.resolveSymlinkComponentsOnly(spec.path)
                if let expected = spec.expectedResolvedPath, resolvedTarget != expected { continue }
                guard let desc = try? HeldDirectoryDescriptor(directoryPath: resolvedTarget, rejectSymlinks: true) else {
                    continue
                }
                defer { desc.close() }
                if let files = try? desc.enumerateSafeFiles(globPatterns: spec.globPatterns, globMatcher: Self.matchesGlob) {
                    for relPath in files {
                        if let meta = try? desc.regularFileSizeAndMtime(relativePath: relPath) {
                            map["\(spec.rootID):\(relPath)"] = (meta.size, meta.modifiedAt)
                        }
                    }
                }
            }
            return map
        }

        var prev = fingerprint()
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(Int64(settleMilliseconds)))
            let next = fingerprint()
            if next.count == prev.count && next.allSatisfy({ k, v in prev[k]?.0 == v.0 && prev[k]?.1 == v.1 }) {
                return
            }
            prev = next
        }
    }

    private static func matchesGlob(_ value: String, pattern: String, caseInsensitive: Bool = false) -> Bool {
        let flags: Int32 = caseInsensitive ? FNM_CASEFOLD : 0
        let fileName = (value as NSString).lastPathComponent
        return fnmatch(pattern, value, flags) == 0 || fnmatch(pattern, fileName, flags) == 0
    }

    private func blobURL(sha256: String, inRoot root: URL) -> URL {
        let prefix = String(sha256.prefix(2))
        return root
            .appendingPathComponent("blobs", isDirectory: true)
            .appendingPathComponent(prefix, isDirectory: true)
            .appendingPathComponent(sha256, isDirectory: false)
    }

    private func validatedVaultManifestURL(gameID: String, snapshotID: String, inRoot root: URL) throws -> URL {
        let canonicalRoot = URL(fileURLWithPath: root.path).resolvingSymlinksInPath().standardizedFileURL.path
        return try DurableFileIO.validatedFileURL(
            relativePath: "manifests/\(gameID)/\(snapshotID).json",
            insideCanonicalRoot: canonicalRoot
        )
    }

    /// Stores a blob durably with symlink confinement and self-healing deduplication:
    /// refuses any symlinked `blobs/` or `blobs/<ab>/` parent directory, and if an existing
    /// blob fails SHA-256 verification, overwrites it atomically with the verified `data`.
    private func storeBlobDurably(data: Data, sha256: String, inRoot root: URL) throws {
        let canonicalRoot = URL(fileURLWithPath: root.path).resolvingSymlinksInPath().standardizedFileURL.path
        let dest = try DurableFileIO.validatedFileURL(
            relativePath: "blobs/\(String(sha256.prefix(2)))/\(sha256)",
            insideCanonicalRoot: canonicalRoot
        )
        if FileManager.default.fileExists(atPath: dest.path) {
            try DurableFileIO.assertLocalAndMaterialized(at: dest)
            if let existingSHA = try? DurableFileIO.sha256File(at: dest), existingSHA == sha256 {
                return
            }
        }
        try DurableFileIO.atomicWriteDurable(data, to: dest, mode: 0o644)
    }

    private func loadAndVerifyBlob(sha256: String, fromRoot root: URL) throws -> Data {
        let url = blobURL(sha256: sha256, inRoot: root)
        try DurableFileIO.assertLocalAndMaterialized(at: url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SaveVaultError.missingBlob(sha256: sha256)
        }
        let data = try Data(contentsOf: url)
        let actual = DurableFileIO.sha256Data(data)
        guard actual == sha256 else {
            throw SaveVaultError.corruptedBlob(sha256: sha256, actual: actual)
        }
        return data
    }

    private func ensureRecoveryDirectory0700(_ dir: URL) throws {
        try DurableFileIO.createDirectoryDurably(at: paths.restoreRecoveryDirectory, mode: 0o700)
        try DurableFileIO.createDirectoryDurably(at: dir, mode: 0o700)
    }

    private func syncRecoveryBlobHierarchy(in recoveryDir: URL) throws {
        let blobsDir = recoveryDir.appendingPathComponent("blobs", isDirectory: true)
        if FileManager.default.fileExists(atPath: blobsDir.path) {
            try DurableFileIO.syncDirectory(atPath: blobsDir.path)
        }
        try DurableFileIO.syncDirectory(atPath: recoveryDir.path)
    }

    private func writeJournalDurably(_ journal: RestoreJournalRecord, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .custom { date, encoder in
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(fmt.string(from: date))
        }
        let data = try enc.encode(journal)
        try DurableFileIO.atomicWriteDurable(data, to: url, mode: 0o600)
    }

    private static func decodeJournal(_ data: Data) throws -> RestoreJournalRecord {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let str = try container.decode(String.self)
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = frac.date(from: str) { return d }
            let whole = ISO8601DateFormatter()
            whole.formatOptions = [.withInternetDateTime]
            if let d = whole.date(from: str) { return d }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO-8601 date: \(str)")
        }
        return try dec.decode(RestoreJournalRecord.self, from: data)
    }

    private static func encodeUndoRecord(_ record: SaveSnapshotRecord) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(record)
    }

    private static func decodeUndoRecord(_ data: Data) throws -> SaveSnapshotRecord {
        try JSONDecoder().decode(SaveSnapshotRecord.self, from: data)
    }

    private static func encodeManifest(_ manifest: SaveSnapshotManifest) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(manifest)
    }

    public static func computeContentHash(roots: [SaveManifestRootEntry], files: [SaveManifestFileEntry]) -> String {
        var payload = ""
        for r in roots.sorted(by: { $0.rootID < $1.rootID }) {
            payload += "R:\(r.rootID):\(r.status.rawValue)\n"
        }
        for f in files.sorted(by: { ($0.rootID, $0.relativePath) < ($1.rootID, $1.relativePath) }) {
            payload += "F:\(f.rootID):\(f.relativePath):\(f.blobSHA256)\n"
        }
        return DurableFileIO.sha256Data(Data(payload.utf8))
    }
}

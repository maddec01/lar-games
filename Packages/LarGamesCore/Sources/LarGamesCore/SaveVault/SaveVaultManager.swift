import Darwin
import Foundation

public enum SaveVaultError: Error, LocalizedError, Sendable {
    case gameLocked(String)
    case noSaveRootsConfigured
    case missingManifest(String)
    case missingBlob(sha256: String)
    case corruptedBlob(sha256: String, actual: String)
    case noUndoAvailable(String)
    case vaultUnavailable(String)
    case restoreFailedAndRolledBack(underlying: String)
    case restoreDeferredVolumeMismatch(restoreID: String, reason: String)
    case injectedFault(String)

    public var errorDescription: String? {
        switch self {
        case let .gameLocked(msg): return msg
        case .noSaveRootsConfigured: return "No save locations are configured for this game."
        case let .missingManifest(id): return "Snapshot manifest could not be decoded for snapshot \(id)."
        case let .missingBlob(sha): return "Missing save data blob (\(sha.prefix(12))…) in Save Vault."
        case let .corruptedBlob(sha, actual): return "Save Vault integrity check failed: expected \(sha.prefix(12))…, got \(actual.prefix(12))…."
        case let .noUndoAvailable(title): return "No restore history is available to undo for \(title)."
        case let .vaultUnavailable(path): return "Save Vault location is currently unavailable: \(path)."
        case let .restoreFailedAndRolledBack(reason): return "Restore failed and was safely rolled back: \(reason)"
        case let .restoreDeferredVolumeMismatch(_, reason): return "Restore recovery paused because the save volume is unavailable or changed: \(reason)"
        case let .injectedFault(msg): return "Injected restore fault: \(msg)"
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

    public init(
        restoredFileCount: Int,
        deletedCreatedFileCount: Int,
        preservedConflictPaths: [String],
        usedLocalRecoveryCopy: Bool
    ) {
        self.restoredFileCount = restoredFileCount
        self.deletedCreatedFileCount = deletedCreatedFileCount
        self.preservedConflictPaths = preservedConflictPaths
        self.usedLocalRecoveryCopy = usedLocalRecoveryCopy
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

/// Deterministic fault injection hooks for automated crash-recovery & offline-vault verification tests.
public enum RestoreFaultInjection: Sendable, Equatable {
    case none
    case failDuringApplyAfterFirstWrite
    case crashDuringPromotingPreRestore
    case simulateVaultOfflineOnPromotion
}

public enum RestoreJournalPhase: String, Codable, Sendable {
    case preparing
    case applying
    case promotingPreRestore = "promoting_pre_restore"
    case committed
    case rolledBack = "rolled_back"
}

public struct RestoreJournalRootRecord: Codable, Sendable, Equatable {
    public let rootID: String
    public let canonicalPath: String
    public let volumeUUID: String
    public let isolation: SaveIsolationMode
    public let hadPreExistingFiles: Bool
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

/// Safe, crash-recoverable, content-addressed Unified Save Vault (`docs/ARCHITECTURE.md` §7).
///
/// Key safety invariants:
/// - **Strictly local recovery:** `RestoreRecovery/<restoreId>/` NEVER lives in iCloud Drive.
/// - **Held-FD + non-nil `volumeUUID` binding** on every target root before & during writes.
/// - **Durable flush order (`F_FULLFSYNC`, fallback `fsync`)**: live files -> ALL modified & pruned
///   directories -> local `preRestore` undo manifest -> `restore-journal.json` (`promotingPreRestore`).
/// - **Phase-safe startup recovery:** `preparing` discards; `applying` verifies volumes & rolls back
///   ONLY the journaled write-set with `createdPaths` SHA-256 provenance checks (or holds recovery
///   locks if volume is unmounted/swapped); `promotingPreRestore` NEVER rolls back and idempotently
///   promotes `preRestore` to `<vaultRoot>` while keeping local Undo usable offline.
public actor SaveVaultManager {
    private let repository: LibraryRepository
    private let sessionMonitor: ProcessSessionMonitor
    private let paths: LarGamesPaths
    private var vaultRootURL: URL
    private let deviceID: String
    private let nowProvider: @Sendable () -> Date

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

    public func setVaultRoot(_ newURL: URL) {
        vaultRootURL = newURL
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

    // MARK: - Snapshot Creation (Write Settling + Content-Addressed Deduplication)

    public func createSnapshot(
        gameID: String,
        savePlan: ResolvedSavePlan,
        trigger: SaveSnapshotTrigger,
        note: String? = nil,
        settleMilliseconds: UInt64 = 500
    ) async throws -> SnapshotOutcome {
        guard !savePlan.specs.isEmpty else {
            throw SaveVaultError.noSaveRootsConfigured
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

        let fm = FileManager.default
        var rootEntries: [SaveManifestRootEntry] = []
        var fileEntries: [SaveManifestFileEntry] = []

        for spec in savePlan.specs {
            if !DurableFileIO.isTargetVolumeMounted(forPath: spec.path) {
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

            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: spec.path, isDirectory: &isDir), isDir.boolValue else {
                rootEntries.append(SaveManifestRootEntry(
                    rootID: spec.rootID,
                    canonicalPath: spec.path,
                    isolation: spec.isolation,
                    status: .empty,
                    fileCount: 0,
                    totalBytes: 0,
                    globPatterns: spec.globPatterns
                ))
                continue
            }

            let canonicalRoot = URL(fileURLWithPath: spec.path).resolvingSymlinksInPath().standardizedFileURL.path
            let discovered = try enumerateSafeFiles(inCanonicalRoot: canonicalRoot, globPatterns: spec.globPatterns)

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
            for item in discovered {
                try DurableFileIO.assertLocalAndMaterialized(at: item.url)
                let data = try Data(contentsOf: item.url)
                let sha = DurableFileIO.sha256Data(data)
                try storeBlobDurably(data: data, sha256: sha, inRoot: vaultRootURL)
                let attrs = try fm.attributesOfItem(atPath: item.url.path)
                let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
                let entry = SaveManifestFileEntry(
                    rootID: spec.rootID,
                    relativePath: item.relativePath,
                    blobSHA256: sha,
                    byteSize: Int64(data.count),
                    modifiedAt: mtime,
                    posixPermissions: perms
                )
                fileEntries.append(entry)
                rootBytes += Int64(data.count)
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

        // Write manifest durably to `<vaultRoot>/manifests/<gameID>/<snapshotID>.json`
        let manifestURL = vaultManifestURL(gameID: gameID, snapshotID: snapshotID, inRoot: vaultRootURL)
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

    // MARK: - Journaled Multi-Root Restore (Exact 10-Step Protocol)

    public func restoreSnapshot(
        _ snapshot: SaveSnapshotRecord,
        faultInjection: RestoreFaultInjection = .none
    ) async throws -> RestoreOutcome {
        guard let manifest = snapshot.decodedManifest else {
            throw SaveVaultError.missingManifest(snapshot.id)
        }

        // Step 2 (pre-filter): restore ONLY `.captured` roots and `.gameScoped` `.empty` roots;
        // SKIP any root with snapshot `status == .unavailable`!
        let eligibleRoots = manifest.roots.filter { root in
            switch root.status {
            case .captured: return true
            case .empty: return root.isolation == .gameScoped
            case .unavailable: return false
            }
        }
        guard !eligibleRoots.isEmpty else {
            throw SaveVaultError.noSaveRootsConfigured
        }

        let restoreID = UUID().uuidString.lowercased()
        let lockOwner = "restore-\(restoreID)"

        // Step 1: Acquire game + shared-container locks!
        try await sessionMonitor.acquireExternalLock(
            ownerID: lockOwner,
            gameID: snapshot.gameID,
            protectedSaveRoots: eligibleRoots.map(\.canonicalPath)
        )
        var lockHeld = true
        func releaseRestoreLockIfHeld() async {
            if lockHeld {
                lockHeld = false
                await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
            }
        }

        do {
            return try await performRestoreSnapshot(
                snapshot: snapshot,
                manifest: manifest,
                eligibleRoots: eligibleRoots,
                restoreID: restoreID,
                faultInjection: faultInjection,
                releaseLockNow: releaseRestoreLockIfHeld
            )
        } catch {
            await releaseRestoreLockIfHeld()
            throw error
        }
    }

    private func performRestoreSnapshot(
        snapshot: SaveSnapshotRecord,
        manifest: SaveSnapshotManifest,
        eligibleRoots: [SaveManifestRootEntry],
        restoreID: String,
        faultInjection: RestoreFaultInjection,
        releaseLockNow: () async -> Void
    ) async throws -> RestoreOutcome {

        // Step 2: Verify every target root is mounted, create dir if needed, open held FD + non-nil volumeUUID!
        let fm = FileManager.default
        var heldDescriptors: [String: HeldDirectoryDescriptor] = [:]
        defer {
            for desc in heldDescriptors.values { desc.close() }
        }
        for root in eligibleRoots {
            guard DurableFileIO.isTargetVolumeMounted(forPath: root.canonicalPath) else {
                throw DurableIOError.volumeUnmounted(path: root.canonicalPath)
            }
            try fm.createDirectory(atPath: root.canonicalPath, withIntermediateDirectories: true)
            let desc = try HeldDirectoryDescriptor(directoryPath: root.canonicalPath)
            heldDescriptors[root.rootID] = desc
        }

        // Step 3 & Step 4: Validate EVERY manifest entry path confinement AND verify EVERY referenced blob
        // exists locally (not evicted `.icloud`) and passes SHA-256 BEFORE modifying any live file!
        let eligibleRootIDs = Set(eligibleRoots.map(\.rootID))
        let targetFiles = manifest.files.filter { eligibleRootIDs.contains($0.rootID) }
        var verifiedTargetBlobs: [String: Data] = [:]

        for file in targetFiles {
            guard let desc = heldDescriptors[file.rootID] else { continue }
            _ = try DurableFileIO.validatedFileURL(relativePath: file.relativePath, insideCanonicalRoot: desc.canonicalPath)
            if verifiedTargetBlobs[file.blobSHA256] == nil {
                let blobData = try loadAndVerifyBlob(sha256: file.blobSHA256, fromRoot: vaultRootURL)
                verifiedTargetBlobs[file.blobSHA256] = blobData
            }
        }

        // Step 5: Compute exact planned write-set (`overwrittenPaths`, `prunedPaths`, `createdPaths`)
        // and store durable local `preRestore` safety blobs inside strictly local `RestoreRecovery/<restoreId>/`!
        let recoveryDir = paths.restoreRecoveryDirectory.appendingPathComponent(restoreID, isDirectory: true)
        try ensureRecoveryDirectory0700(recoveryDir)

        var journalRoots: [RestoreJournalRootRecord] = []
        var overwrittenPaths: [SaveManifestFileEntry] = []
        var prunedPaths: [SaveManifestFileEntry] = []
        var createdPaths: [SaveCreatedFileRecord] = []
        var preRestoreRootEntries: [SaveManifestRootEntry] = []
        var preRestoreAllFiles: [SaveManifestFileEntry] = []

        for root in eligibleRoots {
            guard let desc = heldDescriptors[root.rootID] else { continue }
            let liveFiles = try enumerateSafeFiles(inCanonicalRoot: desc.canonicalPath, globPatterns: root.globPatterns)
            let liveByRel = Dictionary(uniqueKeysWithValues: liveFiles.map { ($0.relativePath, $0.url) })
            let rootTargetFiles = targetFiles.filter { $0.rootID == root.rootID }
            let targetRelSet = Set(rootTargetFiles.map(\.relativePath))

            var rootLiveEntries: [SaveManifestFileEntry] = []
            var rootLiveBytes: Int64 = 0

            // Backup every live file that will be overwritten OR pruned into local recovery storage!
            for (relPath, fileURL) in liveByRel.sorted(by: { $0.key < $1.key }) {
                let isOverwritten = targetRelSet.contains(relPath)
                let isPruned = !isOverwritten && root.isolation == .gameScoped
                guard isOverwritten || isPruned else { continue }

                try DurableFileIO.assertLocalAndMaterialized(at: fileURL)
                let data = try Data(contentsOf: fileURL)
                let sha = DurableFileIO.sha256Data(data)
                try storeBlobDurably(data: data, sha256: sha, inRoot: recoveryDir)

                let attrs = try fm.attributesOfItem(atPath: fileURL.path)
                let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value
                let entry = SaveManifestFileEntry(
                    rootID: root.rootID,
                    relativePath: relPath,
                    blobSHA256: sha,
                    byteSize: Int64(data.count),
                    modifiedAt: mtime,
                    posixPermissions: perms
                )
                if isOverwritten {
                    overwrittenPaths.append(entry)
                } else {
                    prunedPaths.append(entry)
                }
                rootLiveEntries.append(entry)
                preRestoreAllFiles.append(entry)
                rootLiveBytes += Int64(data.count)
            }

            // Record every file that will be newly created by this restore!
            for targetFile in rootTargetFiles where liveByRel[targetFile.relativePath] == nil {
                createdPaths.append(SaveCreatedFileRecord(
                    rootID: root.rootID,
                    relativePath: targetFile.relativePath,
                    restoredSHA256: targetFile.blobSHA256
                ))
            }

            journalRoots.append(RestoreJournalRootRecord(
                rootID: root.rootID,
                canonicalPath: desc.canonicalPath,
                volumeUUID: desc.expectedVolumeUUID,
                isolation: root.isolation,
                hadPreExistingFiles: !liveFiles.isEmpty
            ))

            preRestoreRootEntries.append(SaveManifestRootEntry(
                rootID: root.rootID,
                canonicalPath: desc.canonicalPath,
                isolation: root.isolation,
                status: rootLiveEntries.isEmpty ? .empty : .captured,
                fileCount: rootLiveEntries.count,
                totalBytes: rootLiveBytes
            ))
        }

        // Flush `RestoreRecovery/<restoreId>/blobs` dir hierarchy
        try DurableFileIO.syncDirectory(atPath: recoveryDir.path)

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

        // Step 7: Transition journal to `applying` (`F_FULLFSYNC`), re-verify every held FD's volumeUUID,
        // and apply writes & gameScoped prunes!
        journal.phase = .applying
        try writeJournalDurably(journal, to: journalURL)

        var writtenLiveFilePaths: [String] = []
        var modifiedDirectories: Set<String> = []

        do {
            for desc in heldDescriptors.values {
                try desc.verifyVolumeUnchanged()
            }

            var writeIndex = 0
            for file in targetFiles {
                guard let desc = heldDescriptors[file.rootID],
                      let blobData = verifiedTargetBlobs[file.blobSHA256] else { continue }
                try desc.verifyVolumeUnchanged()

                let destURL = try DurableFileIO.validatedFileURL(relativePath: file.relativePath, insideCanonicalRoot: desc.canonicalPath)
                let parentURL = destURL.deletingLastPathComponent()
                let createdParents = try createConfinedIntermediateDirectories(from: desc.canonicalPath, to: parentURL.path)
                for dir in createdParents { modifiedDirectories.insert(dir) }
                modifiedDirectories.insert(parentURL.path)

                let mode: mode_t = file.posixPermissions.map { mode_t($0) } ?? 0o644
                try writeTempAndRenameWithoutFinalSync(data: blobData, to: destURL, mode: mode)
                writtenLiveFilePaths.append(destURL.path)
                writeIndex += 1

                if faultInjection == .failDuringApplyAfterFirstWrite && writeIndex == 1 {
                    throw SaveVaultError.injectedFault("Simulated I/O failure mid-apply after first file write.")
                }
            }

            // Prune extra post-snapshot files strictly inside `.gameScoped` roots
            for pruned in prunedPaths {
                guard let desc = heldDescriptors[pruned.rootID] else { continue }
                try desc.verifyVolumeUnchanged()
                let targetURL = try DurableFileIO.validatedFileURL(relativePath: pruned.relativePath, insideCanonicalRoot: desc.canonicalPath)
                let parentPath = targetURL.deletingLastPathComponent().path
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                    modifiedDirectories.insert(parentPath)
                }
            }

            // Step 8 (DURABLE FLUSH ORDER & COMMIT POINT — `applying` -> `promotingPreRestore`):
            // 8a. Flush EVERY restored live file (`F_FULLFSYNC`, fallback `fsync`).
            for liveFilePath in writtenLiveFilePaths {
                try DurableFileIO.syncFile(atPath: liveFilePath)
            }
            // 8b. Flush EVERY directory whose entries changed — INCLUDING parent directories affected ONLY by unlinks!
            for dirPath in modifiedDirectories.sorted() {
                try DurableFileIO.syncDirectory(atPath: dirPath)
            }
            for desc in heldDescriptors.values {
                try desc.fullFsync()
            }

            // 8c. Write & flush the local `preRestore` undo manifest recording the exact inverse write-set!
            let undoWriteSet = SaveUndoWriteSet(
                sourceRestoreID: restoreID,
                restoredFromSnapshotID: snapshot.id,
                roots: journalRoots.map {
                    SaveUndoRootInfo(
                        rootID: $0.rootID,
                        canonicalPath: $0.canonicalPath,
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

            // 8d. Atomically replace + flush `restore-journal.json` to `promotingPreRestore`!
            // THIS IS THE DURABLE COMMIT POINT OF THE RESTORE!
            journal.phase = .promotingPreRestore
            try writeJournalDurably(journal, to: journalURL)

            // Close held descriptors & release game/container locks NOW that the restore is committed!
            for desc in heldDescriptors.values { desc.close() }
            heldDescriptors.removeAll()
            await releaseLockNow()

            // Fault injection: simulate hard process kill right after commit point before vault promotion!
            if faultInjection == .crashDuringPromotingPreRestore {
                return RestoreOutcome(
                    restoreID: restoreID,
                    preRestoreSnapshotID: preRestoreSnapshotID,
                    restoredFileCount: writtenLiveFilePaths.count,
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
                restoredFileCount: writtenLiveFilePaths.count,
                prunedFileCount: prunedPaths.count,
                promotedToVault: promoted
            )
        } catch {
            // Mid-apply failure -> check if ALL roots still match their journaled `volumeUUID`!
            let volumesMatch = verifyAllJournalVolumesMatch(journal: journal)
            if volumesMatch {
                // Safe to roll back ONLY the exact journaled write-set with `createdPaths` SHA-256 check!
                _ = try? rollbackApplyingJournal(journal: journal, recoveryDir: recoveryDir)
                journal.phase = .rolledBack
                try? writeJournalDurably(journal, to: journalURL)
                try? fm.removeItem(at: recoveryDir)
                throw SaveVaultError.restoreFailedAndRolledBack(underlying: error.localizedDescription)
            } else {
                // Volume unmounted/swapped mid-restore -> leave journal in `applying` AND keep recovery lock held!
                await releaseLockNow()
                try? await sessionMonitor.acquireExternalLock(
                    ownerID: "recovery-\(restoreID)",
                    gameID: snapshot.gameID,
                    protectedSaveRoots: journalRoots.map(\.canonicalPath),
                    isPendingRecovery: true
                )
                throw SaveVaultError.restoreDeferredVolumeMismatch(
                    restoreID: restoreID,
                    reason: error.localizedDescription
                )
            }
        }
    }

    // MARK: - One-Click Inverse-Write-Set Undo Restore (Works Even Offline!)

    public func undoLastRestore(for gameID: String, gameTitle: String = "Game") async throws -> UndoRestoreOutcome {
        // 1. Prefer any unpromoted local `promotingPreRestore` copy first (works even when `<vaultRoot>` is offline!)
        let localPending = pendingLocalUndosInternal(for: gameID).sorted { $0.journal.createdAt > $1.journal.createdAt }
        if let local = localPending.first,
           let undoSet = local.manifest.undoWriteSet {
            let outcome = try await executeInverseWriteSetUndo(
                gameID: gameID,
                undoSet: undoSet,
                blobSourceRoot: local.recoveryDir,
                usedLocalRecoveryCopy: true
            )
            // After a successful local undo, mark the local recovery dir committed and remove it so it isn't re-applied.
            var finishedJournal = local.journal
            finishedJournal.phase = .committed
            try? writeJournalDurably(finishedJournal, to: local.recoveryDir.appendingPathComponent("restore-journal.json"))
            try? FileManager.default.removeItem(at: local.recoveryDir)
            return outcome
        }

        // 2. Otherwise use the latest user-visible `.preRestore` snapshot promoted into SQLite + `<vaultRoot>`
        let snapshots = try await repository.fetchSaveSnapshots(gameID: gameID)
        guard let latestPreRestore = snapshots.first(where: { $0.trigger == .preRestore }),
              let manifest = latestPreRestore.decodedManifest,
              let undoSet = manifest.undoWriteSet else {
            throw SaveVaultError.noUndoAvailable(gameTitle)
        }

        guard DurableFileIO.isTargetVolumeMounted(forPath: vaultRootURL.path) else {
            throw SaveVaultError.vaultUnavailable(vaultRootURL.path)
        }

        return try await executeInverseWriteSetUndo(
            gameID: gameID,
            undoSet: undoSet,
            blobSourceRoot: vaultRootURL,
            usedLocalRecoveryCopy: false
        )
    }

    private func executeInverseWriteSetUndo(
        gameID: String,
        undoSet: SaveUndoWriteSet,
        blobSourceRoot: URL,
        usedLocalRecoveryCopy: Bool
    ) async throws -> UndoRestoreOutcome {
        let undoID = UUID().uuidString.lowercased()
        let lockOwner = "undo-\(undoID)"

        // Include ALL roots in `undoSet.roots` (even `.sharedDirectory` roots that were empty before the restore!)
        try await sessionMonitor.acquireExternalLock(
            ownerID: lockOwner,
            gameID: gameID,
            protectedSaveRoots: undoSet.roots.map(\.canonicalPath)
        )

        do {
            let outcome = try await performInverseWriteSetUndo(
                undoID: undoID,
                gameID: gameID,
                undoSet: undoSet,
                blobSourceRoot: blobSourceRoot,
                usedLocalRecoveryCopy: usedLocalRecoveryCopy
            )
            await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
            return outcome
        } catch {
            await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
            throw error
        }
    }

    private func performInverseWriteSetUndo(
        undoID: String,
        gameID: String,
        undoSet: SaveUndoWriteSet,
        blobSourceRoot: URL,
        usedLocalRecoveryCopy: Bool
    ) async throws -> UndoRestoreOutcome {
        let fm = FileManager.default
        var heldDescriptors: [String: HeldDirectoryDescriptor] = [:]
        defer {
            for desc in heldDescriptors.values { desc.close() }
        }

        for root in undoSet.roots {
            guard DurableFileIO.isTargetVolumeMounted(forPath: root.canonicalPath) else {
                throw DurableIOError.volumeUnmounted(path: root.canonicalPath)
            }
            try fm.createDirectory(atPath: root.canonicalPath, withIntermediateDirectories: true)
            heldDescriptors[root.rootID] = try HeldDirectoryDescriptor(directoryPath: root.canonicalPath)
        }

        // Pre-verify EVERY blob needed for `overwrittenPaths` + `prunedPaths` BEFORE touching any live file!
        let filesToRestore = undoSet.overwrittenPaths + undoSet.prunedPaths
        var verifiedBlobs: [String: Data] = [:]
        for entry in filesToRestore {
            guard let desc = heldDescriptors[entry.rootID] else { continue }
            _ = try DurableFileIO.validatedFileURL(relativePath: entry.relativePath, insideCanonicalRoot: desc.canonicalPath)
            if verifiedBlobs[entry.blobSHA256] == nil {
                verifiedBlobs[entry.blobSHA256] = try loadAndVerifyBlob(sha256: entry.blobSHA256, fromRoot: blobSourceRoot)
            }
        }
        for created in undoSet.createdPaths {
            guard let desc = heldDescriptors[created.rootID] else { continue }
            _ = try DurableFileIO.validatedFileURL(relativePath: created.relativePath, insideCanonicalRoot: desc.canonicalPath)
        }

        // Journal the Undo operation locally (`RestoreRecovery/<undoID>/`) so Undo itself is crash-safe!
        let undoRecoveryDir = paths.restoreRecoveryDirectory.appendingPathComponent(undoID, isDirectory: true)
        try ensureRecoveryDirectory0700(undoRecoveryDir)
        var undoBackupOverwritten: [SaveManifestFileEntry] = []
        var undoBackupPruned: [SaveManifestFileEntry] = []
        var undoCreated: [SaveCreatedFileRecord] = []

        for entry in filesToRestore {
            guard let desc = heldDescriptors[entry.rootID] else { continue }
            let liveURL = try DurableFileIO.validatedFileURL(relativePath: entry.relativePath, insideCanonicalRoot: desc.canonicalPath)
            if fm.fileExists(atPath: liveURL.path) {
                let liveData = try Data(contentsOf: liveURL)
                let liveSHA = DurableFileIO.sha256Data(liveData)
                try storeBlobDurably(data: liveData, sha256: liveSHA, inRoot: undoRecoveryDir)
                let attrs = try fm.attributesOfItem(atPath: liveURL.path)
                undoBackupOverwritten.append(SaveManifestFileEntry(
                    rootID: entry.rootID,
                    relativePath: entry.relativePath,
                    blobSHA256: liveSHA,
                    byteSize: Int64(liveData.count),
                    modifiedAt: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                    posixPermissions: (attrs[.posixPermissions] as? NSNumber)?.uint16Value
                ))
            } else {
                undoCreated.append(SaveCreatedFileRecord(
                    rootID: entry.rootID,
                    relativePath: entry.relativePath,
                    restoredSHA256: entry.blobSHA256
                ))
            }
        }

        // Inspect which `createdPaths` actually match their restored SHA-256 and will be deleted by Undo
        var eligibleDeletions: [(SaveCreatedFileRecord, URL)] = []
        var preservedConflicts: [String] = []
        for created in undoSet.createdPaths {
            guard let desc = heldDescriptors[created.rootID] else { continue }
            let fileURL = try DurableFileIO.validatedFileURL(relativePath: created.relativePath, insideCanonicalRoot: desc.canonicalPath)
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            let currentHash = try DurableFileIO.sha256File(at: fileURL)
            if currentHash == created.restoredSHA256 {
                let liveData = try Data(contentsOf: fileURL)
                try storeBlobDurably(data: liveData, sha256: currentHash, inRoot: undoRecoveryDir)
                let attrs = try fm.attributesOfItem(atPath: fileURL.path)
                undoBackupPruned.append(SaveManifestFileEntry(
                    rootID: created.rootID,
                    relativePath: created.relativePath,
                    blobSHA256: currentHash,
                    byteSize: Int64(liveData.count),
                    modifiedAt: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                    posixPermissions: (attrs[.posixPermissions] as? NSNumber)?.uint16Value
                ))
                eligibleDeletions.append((created, fileURL))
            } else {
                preservedConflicts.append(created.relativePath)
            }
        }

        let undoJournalURL = undoRecoveryDir.appendingPathComponent("restore-journal.json")
        var undoJournal = RestoreJournalRecord(
            schemaVersion: 1,
            restoreID: undoID,
            gameID: gameID,
            targetSnapshotID: undoSet.sourceRestoreID,
            preRestoreSnapshotID: undoID,
            createdAt: nowProvider(),
            phase: .applying,
            roots: undoSet.roots.compactMap { root -> RestoreJournalRootRecord? in
                guard let desc = heldDescriptors[root.rootID] else { return nil }
                return RestoreJournalRootRecord(
                    rootID: root.rootID,
                    canonicalPath: desc.canonicalPath,
                    volumeUUID: desc.expectedVolumeUUID,
                    isolation: root.isolation,
                    hadPreExistingFiles: root.hadPreExistingFiles
                )
            },
            overwrittenPaths: undoBackupOverwritten,
            prunedPaths: undoBackupPruned,
            createdPaths: undoCreated,
            unsupportedRegistryPaths: [],
            usesSteamCloud: false
        )
        try writeJournalDurably(undoJournal, to: undoJournalURL)

        var writtenFiles: [String] = []
        var modifiedDirs: Set<String> = []
        var deletedCreatedCount = 0

        do {
            // 1. Restore ONLY `overwrittenPaths` and `prunedPaths` (NEVER touching unrelated files in `.sharedDirectory`!)
            for entry in filesToRestore {
                guard let desc = heldDescriptors[entry.rootID],
                      let data = verifiedBlobs[entry.blobSHA256] else { continue }
                try desc.verifyVolumeUnchanged()
                let destURL = try DurableFileIO.validatedFileURL(relativePath: entry.relativePath, insideCanonicalRoot: desc.canonicalPath)
                let parentURL = destURL.deletingLastPathComponent()
                for dir in try createConfinedIntermediateDirectories(from: desc.canonicalPath, to: parentURL.path) {
                    modifiedDirs.insert(dir)
                }
                modifiedDirs.insert(parentURL.path)
                let mode: mode_t = entry.posixPermissions.map { mode_t($0) } ?? 0o644
                try writeTempAndRenameWithoutFinalSync(data: data, to: destURL, mode: mode)
                writtenFiles.append(destURL.path)
            }

            // 2. Delete ONLY verified hash-matching `createdPaths` (always including empty `.sharedDirectory` roots!)
            for (created, fileURL) in eligibleDeletions {
                guard let desc = heldDescriptors[created.rootID] else { continue }
                try desc.verifyVolumeUnchanged()
                if fm.fileExists(atPath: fileURL.path) {
                    try fm.removeItem(at: fileURL)
                    modifiedDirs.insert(fileURL.deletingLastPathComponent().path)
                    deletedCreatedCount += 1
                }
            }

            // 3. Flush restored files + ALL modified/pruned directories (`F_FULLFSYNC`, fallback `fsync`)!
            for filePath in writtenFiles {
                try DurableFileIO.syncFile(atPath: filePath)
            }
            for dirPath in modifiedDirs.sorted() {
                try DurableFileIO.syncDirectory(atPath: dirPath)
            }
            for desc in heldDescriptors.values {
                try desc.fullFsync()
            }

            // 4. Mark undo journal `committed` FIRST, then clean up `RestoreRecovery/<undoID>/`!
            undoJournal.phase = .committed
            try writeJournalDurably(undoJournal, to: undoJournalURL)
            try? fm.removeItem(at: undoRecoveryDir)

            return UndoRestoreOutcome(
                restoredFileCount: writtenFiles.count,
                deletedCreatedFileCount: deletedCreatedCount,
                preservedConflictPaths: preservedConflicts,
                usedLocalRecoveryCopy: usedLocalRecoveryCopy
            )
        } catch {
            if verifyAllJournalVolumesMatch(journal: undoJournal) {
                _ = try? rollbackApplyingJournal(journal: undoJournal, recoveryDir: undoRecoveryDir)
                undoJournal.phase = .rolledBack
                try? writeJournalDurably(undoJournal, to: undoJournalURL)
                try? fm.removeItem(at: undoRecoveryDir)
            }
            throw error
        }
    }

    // MARK: - Phase-Safe Startup Crash Recovery (Runs AFTER `ProcessSessionMonitor.startupReconcile`)

    public struct StartupRecoveryReport: Sendable, Equatable {
        public let discardedPreparingCount: Int
        public let rolledBackApplyingCount: Int
        public let deferredApplyingCount: Int
        public let promotedPendingCount: Int
        public let stillOfflinePromotionCount: Int
        public let cleanedTerminalCount: Int
    }

    @discardableResult
    public func reconcilePendingRecoveriesOnStartup() async -> StartupRecoveryReport {
        let fm = FileManager.default
        let baseDir = paths.restoreRecoveryDirectory
        guard fm.fileExists(atPath: baseDir.path),
              let entries = try? fm.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return StartupRecoveryReport(
                discardedPreparingCount: 0,
                rolledBackApplyingCount: 0,
                deferredApplyingCount: 0,
                promotedPendingCount: 0,
                stillOfflinePromotionCount: 0,
                cleanedTerminalCount: 0
            )
        }

        var discardedPreparing = 0
        var rolledBackApplying = 0
        var deferredApplying = 0
        var promotedPending = 0
        var stillOfflinePromotion = 0
        var cleanedTerminal = 0

        for recoveryDir in entries {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: recoveryDir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let journalURL = recoveryDir.appendingPathComponent("restore-journal.json")

            // Missing journal -> no live files modified -> discard!
            guard let journalData = try? Data(contentsOf: journalURL),
                  var journal = try? Self.decodeJournal(journalData) else {
                try? fm.removeItem(at: recoveryDir)
                discardedPreparing += 1
                continue
            }

            switch journal.phase {
            case .preparing:
                // No live files modified -> discard safely.
                try? fm.removeItem(at: recoveryDir)
                discardedPreparing += 1

            case .committed, .rolledBack:
                // Terminal journal left behind before directory removal -> clean up!
                try? fm.removeItem(at: recoveryDir)
                cleanedTerminal += 1

            case .applying:
                // Reacquire game + shared-container locks and verify EVERY recorded root's non-nil volumeUUID!
                let lockOwner = "recovery-\(journal.restoreID)"
                do {
                    try await sessionMonitor.acquireExternalLock(
                        ownerID: lockOwner,
                        gameID: journal.gameID,
                        protectedSaveRoots: journal.roots.map(\.canonicalPath),
                        isPendingRecovery: true
                    )
                } catch {
                    deferredApplying += 1
                    continue
                }

                if verifyAllJournalVolumesMatch(journal: journal) {
                    if (try? rollbackApplyingJournal(journal: journal, recoveryDir: recoveryDir)) != nil {
                        journal.phase = .rolledBack
                        try? writeJournalDurably(journal, to: journalURL)
                        try? fm.removeItem(at: recoveryDir)
                        await sessionMonitor.releaseExternalLock(ownerID: lockOwner)
                        rolledBackApplying += 1
                    } else {
                        deferredApplying += 1
                    }
                } else {
                    // Volume is unmounted or swapped -> keep recovery pending & hold locks blocking launches/restores!
                    deferredApplying += 1
                }

            case .promotingPreRestore:
                // NEVER roll back! The restore ALREADY committed!
                // Do NOT hold game locks; idempotently resume promotion to `<vaultRoot>` while keeping local Undo usable.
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
            }
        }

        return StartupRecoveryReport(
            discardedPreparingCount: discardedPreparing,
            rolledBackApplyingCount: rolledBackApplying,
            deferredApplyingCount: deferredApplying,
            promotedPendingCount: promotedPending,
            stillOfflinePromotionCount: stillOfflinePromotion,
            cleanedTerminalCount: cleanedTerminal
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
        // Also ensure `<vaultRoot>` parent exists or is creatable (an unavailable/read-only path fails cleanly)
        do {
            try FileManager.default.createDirectory(at: vaultRootURL, withIntermediateDirectories: true)
            // Copy, flush, and SHA-256 verify EVERY preRestore blob into `<vaultRoot>`
            let neededHashes = Set(preRestoreManifest.files.map(\.blobSHA256))
            for sha in neededHashes {
                let blobData = try loadAndVerifyBlob(sha256: sha, fromRoot: recoveryDir)
                try storeBlobDurably(data: blobData, sha256: sha, inRoot: vaultRootURL)
                // Re-read & verify SHA-256 in `<vaultRoot>`
                _ = try loadAndVerifyBlob(sha256: sha, fromRoot: vaultRootURL)
            }

            let vaultManifest = vaultManifestURL(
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
                createdAt: journal.createdAt,
                trigger: .preRestore,
                contentHash: contentHash,
                fileCount: preRestoreManifest.files.count,
                totalBytes: totalBytes,
                manifestJSON: String(decoding: preRestoreManifestData, as: UTF8.self),
                note: "Automatic pre-restore safety snapshot",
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
        }
        return true
    }

    /// Rolls back ONLY the exact journaled write-set (`overwrittenPaths`, `prunedPaths`, and hash-matching `createdPaths`)
    /// from strictly local `RestoreRecovery/<restoreId>/blobs/`.
    private func rollbackApplyingJournal(journal: RestoreJournalRecord, recoveryDir: URL) throws {
        let fm = FileManager.default
        let rootByID = Dictionary(uniqueKeysWithValues: journal.roots.map { ($0.rootID, $0) })
        var writtenFiles: [String] = []
        var modifiedDirs: Set<String> = []

        for entry in (journal.overwrittenPaths + journal.prunedPaths) {
            guard let root = rootByID[entry.rootID] else { continue }
            let blobData = try loadAndVerifyBlob(sha256: entry.blobSHA256, fromRoot: recoveryDir)
            let destURL = try DurableFileIO.validatedFileURL(relativePath: entry.relativePath, insideCanonicalRoot: root.canonicalPath)
            let parentURL = destURL.deletingLastPathComponent()
            for dir in try createConfinedIntermediateDirectories(from: root.canonicalPath, to: parentURL.path) {
                modifiedDirs.insert(dir)
            }
            modifiedDirs.insert(parentURL.path)
            let mode: mode_t = entry.posixPermissions.map { mode_t($0) } ?? 0o644
            try writeTempAndRenameWithoutFinalSync(data: blobData, to: destURL, mode: mode)
            writtenFiles.append(destURL.path)
        }

        // Apply the SAME SHA-256 provenance conflict check for `createdPaths`:
        // Delete ONLY if its current on-disk SHA-256 matches `restoredSHA256` (preserving externally written files!).
        for created in journal.createdPaths {
            guard let root = rootByID[created.rootID] else { continue }
            let fileURL = try DurableFileIO.validatedFileURL(relativePath: created.relativePath, insideCanonicalRoot: root.canonicalPath)
            guard fm.fileExists(atPath: fileURL.path) else { continue }
            if let actualHash = try? DurableFileIO.sha256File(at: fileURL),
               actualHash == created.restoredSHA256 {
                try fm.removeItem(at: fileURL)
                modifiedDirs.insert(fileURL.deletingLastPathComponent().path)
            }
        }

        // Clean up any leftover `.lar-restore-tmp-*` files written by this restore
        for root in journal.roots {
            if let items = try? fm.contentsOfDirectory(atPath: root.canonicalPath) {
                for name in items where name.hasPrefix(".lar-restore-tmp-") {
                    try? fm.removeItem(atPath: "\(root.canonicalPath)/\(name)")
                    modifiedDirs.insert(root.canonicalPath)
                }
            }
        }

        for filePath in writtenFiles {
            try DurableFileIO.syncFile(atPath: filePath)
        }
        for dirPath in modifiedDirs.sorted() {
            try DurableFileIO.syncDirectory(atPath: dirPath)
        }
    }

    private func waitForWriteSettle(specs: [SavePathSpec], settleMilliseconds: UInt64) async throws {
        func fingerprint() -> [String: (Int64, Double)] {
            var map: [String: (Int64, Double)] = [:]
            let fm = FileManager.default
            for spec in specs where DurableFileIO.isTargetVolumeMounted(forPath: spec.path) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: spec.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let canonical = URL(fileURLWithPath: spec.path).resolvingSymlinksInPath().standardizedFileURL.path
                if let files = try? enumerateSafeFiles(inCanonicalRoot: canonical, globPatterns: spec.globPatterns) {
                    for f in files {
                        if let attrs = try? fm.attributesOfItem(atPath: f.url.path) {
                            let sz = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                            let mt = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                            map[f.url.path] = (sz, mt)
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

    private func enumerateSafeFiles(
        inCanonicalRoot canonicalRoot: String,
        globPatterns: [String]
    ) throws -> [(relativePath: String, url: URL)] {
        let fm = FileManager.default
        var out: [(String, URL)] = []

        func walk(dirPath: String, relPrefix: String) throws {
            let names = try fm.contentsOfDirectory(atPath: dirPath)
            for name in names {
                if name == ".DS_Store" || name.hasPrefix(".lar-restore-tmp-") || name.hasPrefix(".lar-tmp-") {
                    continue
                }
                let childPath = dirPath.hasSuffix("/") ? "\(dirPath)\(name)" : "\(dirPath)/\(name)"
                let relPath = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"
                var st = stat()
                guard Darwin.lstat(childPath, &st) == 0 else { continue }
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    // Never follow symlinks inside save roots
                    continue
                }
                if fileType == S_IFDIR {
                    try walk(dirPath: childPath, relPrefix: relPath)
                } else if fileType == S_IFREG {
                    if !globPatterns.isEmpty, !globPatterns.contains(where: { Self.matchesGlob(relPath, pattern: $0) }) {
                        continue
                    }
                    out.append((relPath, URL(fileURLWithPath: childPath)))
                }
            }
        }

        try walk(dirPath: canonicalRoot, relPrefix: "")
        return out.sorted { $0.0 < $1.0 }
    }

    private static func matchesGlob(_ value: String, pattern: String) -> Bool {
        let fileName = (value as NSString).lastPathComponent
        return fnmatch(pattern, value, 0) == 0 || fnmatch(pattern, fileName, 0) == 0
    }

    private func createConfinedIntermediateDirectories(from canonicalRoot: String, to targetDir: String) throws -> [String] {
        if targetDir == canonicalRoot { return [] }
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard targetDir.hasPrefix(rootPrefix) else {
            throw DurableIOError.pathEscape(path: targetDir)
        }
        let rel = String(targetDir.dropFirst(rootPrefix.count))
        var cursor = URL(fileURLWithPath: canonicalRoot, isDirectory: true)
        var createdParents: [String] = []
        let fm = FileManager.default
        for comp in rel.split(separator: "/").map(String.init) {
            let parentBefore = cursor.path
            cursor.appendPathComponent(comp, isDirectory: true)
            var st = stat()
            if Darwin.lstat(cursor.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw DurableIOError.symlinkRejected(path: cursor.path)
                }
                continue
            }
            try fm.createDirectory(at: cursor, withIntermediateDirectories: false)
            createdParents.append(parentBefore)
            createdParents.append(cursor.path)
        }
        return createdParents
    }

    private func writeTempAndRenameWithoutFinalSync(data: Data, to destURL: URL, mode: mode_t) throws {
        let parentURL = destURL.deletingLastPathComponent()
        let tmpURL = parentURL.appendingPathComponent(".lar-restore-tmp-\(UUID().uuidString.lowercased())")
        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw DurableIOError.openFailed(path: tmpURL.path, errno: errno)
        }
        var closed = false
        defer { if !closed { Darwin.close(fd) } }
        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < rawBuf.count {
                    let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw DurableIOError.writeFailed(path: tmpURL.path, errno: errno)
                    }
                    written += n
                }
            }
            _ = Darwin.fchmod(fd, mode)
            Darwin.close(fd)
            closed = true
            if Darwin.rename(tmpURL.path, destURL.path) != 0 {
                let code = errno
                _ = Darwin.unlink(tmpURL.path)
                throw DurableIOError.renameFailed(from: tmpURL.path, to: destURL.path, errno: code)
            }
        } catch {
            _ = Darwin.unlink(tmpURL.path)
            throw error
        }
    }

    private func blobURL(sha256: String, inRoot root: URL) -> URL {
        let prefix = String(sha256.prefix(2))
        return root
            .appendingPathComponent("blobs", isDirectory: true)
            .appendingPathComponent(prefix, isDirectory: true)
            .appendingPathComponent(sha256, isDirectory: false)
    }

    private func vaultManifestURL(gameID: String, snapshotID: String, inRoot root: URL) -> URL {
        root
            .appendingPathComponent("manifests", isDirectory: true)
            .appendingPathComponent(gameID, isDirectory: true)
            .appendingPathComponent("\(snapshotID).json", isDirectory: false)
    }

    private func storeBlobDurably(data: Data, sha256: String, inRoot root: URL) throws {
        let dest = blobURL(sha256: sha256, inRoot: root)
        if FileManager.default.fileExists(atPath: dest.path) {
            // Content-addressed deduplication: verify existing blob isn't evicted before reusing!
            try DurableFileIO.assertLocalAndMaterialized(at: dest)
            return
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
        let fm = FileManager.default
        try fm.createDirectory(at: paths.restoreRecoveryDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func writeJournalDurably(_ journal: RestoreJournalRecord, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(journal)
        try DurableFileIO.atomicWriteDurable(data, to: url, mode: 0o600)
    }

    private static func decodeJournal(_ data: Data) throws -> RestoreJournalRecord {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(RestoreJournalRecord.self, from: data)
    }

    private static func encodeManifest(_ manifest: SaveSnapshotManifest) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(manifest)
    }

    /// Deterministic snapshot content hash over sorted `(rootID, status)` headers + `(rootID, relativePath, blobSHA256)`
    /// entries so `empty` and `unavailable` roots never collide.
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

import Foundation

public enum LibraryRepositoryError: Error, LocalizedError, Sendable, Equatable {
    case installationNotFound(String)

    public var errorDescription: String? {
        switch self {
        case let .installationNotFound(id):
            return "The selected installation (\(id)) is no longer present. Reopen Game Options to refresh."
        }
    }
}

/// Input unit produced by discovery scanners to reconcile into SQLite in a single transaction.
public struct DiscoveredGameItem: Sendable, Equatable {
    public let canonicalKey: String
    public let title: String
    public let source: GameSource
    public let platformSystem: PlatformSystem
    public let steamAppID: Int?
    public let buildVariant: BuildVariant
    public let installOwner: InstallOwner
    public let installPath: String
    public let executablePath: String?
    public let installedBuildID: String?
    public let updateRequired: Bool
    public let romHash: String?
    public let localArtworkHints: [ArtworkSlot: String]
    public let artworkDimensions: [ArtworkSlot: (width: Int, height: Int)]
    public let artworkFingerprints: [ArtworkSlot: String]
    public let isBuildResolved: Bool
    public let libraryFolderID: String?

    public init(
        canonicalKey: String,
        title: String,
        source: GameSource,
        platformSystem: PlatformSystem,
        steamAppID: Int? = nil,
        buildVariant: BuildVariant,
        installOwner: InstallOwner,
        installPath: String,
        executablePath: String? = nil,
        installedBuildID: String? = nil,
        updateRequired: Bool = false,
        romHash: String? = nil,
        localArtworkHints: [ArtworkSlot: String] = [:],
        artworkDimensions: [ArtworkSlot: (width: Int, height: Int)] = [:],
        artworkFingerprints: [ArtworkSlot: String] = [:],
        isBuildResolved: Bool = true,
        libraryFolderID: String? = nil
    ) {
        self.canonicalKey = canonicalKey
        self.title = title
        self.source = source
        self.platformSystem = platformSystem
        self.steamAppID = steamAppID
        self.buildVariant = buildVariant
        self.installOwner = installOwner
        self.installPath = URL(fileURLWithPath: installPath).standardizedFileURL.path
        self.executablePath = executablePath.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        self.installedBuildID = installedBuildID
        self.updateRequired = updateRequired
        self.romHash = romHash
        self.localArtworkHints = localArtworkHints
        self.artworkDimensions = artworkDimensions
        self.artworkFingerprints = artworkFingerprints
        self.isBuildResolved = isBuildResolved
        self.libraryFolderID = libraryFolderID
    }

    public static func == (lhs: DiscoveredGameItem, rhs: DiscoveredGameItem) -> Bool {
        lhs.canonicalKey == rhs.canonicalKey
            && lhs.title == rhs.title
            && lhs.source == rhs.source
            && lhs.platformSystem == rhs.platformSystem
            && lhs.steamAppID == rhs.steamAppID
            && lhs.buildVariant == rhs.buildVariant
            && lhs.installOwner == rhs.installOwner
            && lhs.installPath == rhs.installPath
            && lhs.executablePath == rhs.executablePath
            && lhs.installedBuildID == rhs.installedBuildID
            && lhs.updateRequired == rhs.updateRequired
            && lhs.romHash == rhs.romHash
            && lhs.localArtworkHints == rhs.localArtworkHints
            && lhs.isBuildResolved == rhs.isBuildResolved
            && lhs.libraryFolderID == rhs.libraryFolderID
    }
}

/// Identifies a root directory that was confirmed mounted and successfully enumerated during a scan.
/// Only installations under a successfully scanned scope (and NOT under `excludedSubtrees` or matching
/// `excludedSteamAppIDs`) are eligible for removal pruning.
public struct ScannedRootScope: Sendable, Equatable, Hashable {
    public let source: GameSource
    public let installOwner: InstallOwner
    public let rootPath: String
    public let libraryFolderID: String?
    public let excludedSubtrees: Set<String>
    public let excludedSteamAppIDs: Set<Int>

    public init(
        source: GameSource,
        installOwner: InstallOwner,
        rootPath: String,
        libraryFolderID: String? = nil,
        excludedSubtrees: Set<String> = [],
        excludedSteamAppIDs: Set<Int> = []
    ) {
        self.source = source
        self.installOwner = installOwner
        self.rootPath = URL(fileURLWithPath: rootPath).standardizedFileURL.path
        self.libraryFolderID = libraryFolderID
        self.excludedSubtrees = Set(excludedSubtrees.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        self.excludedSteamAppIDs = excludedSteamAppIDs
    }
}

/// High-level local-first repository over `SQLiteDatabase`.
public actor LibraryRepository {
    public let database: SQLiteDatabase
    public let deviceID: String

    public init(database: SQLiteDatabase, deviceID: String = LibraryRepository.defaultDeviceID()) {
        self.database = database
        self.deviceID = deviceID
    }

    public static func defaultDeviceID() -> String {
        let key = "works.lar.games.deviceID"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    // MARK: - Discovery Reconciliation

    /// Reconciles discovered games and installations in a single SQLite transaction.
    /// - Drops items/scopes whose user-configured `libraryFolderID` was removed concurrently mid-scan.
    /// - Preserves favorites, overrides, sessions, local custom paths, and user artwork overrides.
    /// - Computes final `(title, platform_system, supported_builds_json)` ONCE after pruning and ONLY bumps
    ///   synced `games` conflict metadata (`revision`, `updated_at`, `device_id`) when a synced field changed.
    /// - Respects tombstoned games (`deleted_at IS NOT NULL`) without silently reviving them.
    /// - Mount-safely prunes missing `game_installations` strictly under enumerated `scannedScopes`,
    ///   excluding unreadable subtrees and transiently unparseable Steam manifests.
    public func reconcileDiscoveredItems(
        _ items: [DiscoveredGameItem],
        scannedScopes: [ScannedRootScope] = [],
        now: Date = Date()
    ) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID

        // Precompute artwork fingerprints outside the SQLite write transaction when callers didn't pass them.
        var precomputedFingerprints: [String: String?] = [:]
        for item in items {
            for (slot, sourcePath) in item.localArtworkHints {
                if let provided = item.artworkFingerprints[slot] {
                    precomputedFingerprints[sourcePath] = provided
                } else if precomputedFingerprints[sourcePath] == nil {
                    precomputedFingerprints[sourcePath] = ImageHeaderProbe.fileFingerprint(atPath: sourcePath)
                }
            }
        }
        let artworkFingerprintsByPath = precomputedFingerprints

        try await database.inTransaction { tx in
            // Re-verify active library folders inside the write lock so a folder removed mid-scan
            // can never leave ghost installations behind.
            let activeFolderIDs = Set(
                try tx.query("SELECT id FROM library_folders;").compactMap { $0.string("id") }
            )
            let rawValidItems = items.filter { item in
                guard let folderID = item.libraryFolderID else { return true }
                return activeFolderIDs.contains(folderID)
            }

            // Deduplicate Steam-owned candidates AFTER validating active folders:
            // - Keep coexisting resolved builds of different variants (e.g. macOS + Windows).
            // - Drop unresolved candidates whenever any resolved candidate exists for the same AppID.
            // - Deduplicate identical `(appID, buildVariant)` resolved candidates and duplicate unresolved candidates.
            var resolvedSteamAppIDs: Set<Int> = []
            for item in rawValidItems where item.source == .steam && item.installOwner == .steam && item.isBuildResolved {
                if let appID = item.steamAppID {
                    resolvedSteamAppIDs.insert(appID)
                }
            }
            var seenResolvedVariant: Set<String> = []
            var seenUnresolvedAppID: Set<Int> = []
            var validItems: [DiscoveredGameItem] = []
            for item in rawValidItems {
                if item.source == .steam, item.installOwner == .steam, let appID = item.steamAppID {
                    if item.isBuildResolved {
                        let key = "\(appID):\(item.buildVariant.rawValue)"
                        guard seenResolvedVariant.insert(key).inserted else { continue }
                    } else {
                        guard !resolvedSteamAppIDs.contains(appID),
                              seenUnresolvedAppID.insert(appID).inserted
                        else { continue }
                    }
                }
                validItems.append(item)
            }

            // Keep every active scope's `excludedSteamAppIDs` intact: a resolved build in Library B
            // MUST NEVER strip a transient manifest/unresolved exclusion protecting a coexisting build
            // in Library A!
            let validScopes: [ScannedRootScope] = scannedScopes.filter { scope in
                guard let folderID = scope.libraryFolderID else { return true }
                return activeFolderIDs.contains(folderID)
            }

            struct DiscoveredGameUpdate {
                var title: String
                var resolvedBuilds: Set<BuildVariant>
                var fallbackSystem: PlatformSystem
            }

            var seenInstallationIDs: Set<String> = []
            var touchedGameIDs: Set<String> = []
            var pendingUpdates: [String: DiscoveredGameUpdate] = [:]

            for item in validItems {
                let isProvisionalROM = item.canonicalKey.hasPrefix("rom-provisional:")
                let existingRow = try Self.resolveExistingGameRow(for: item, isProvisionalROM: isProvisionalROM, tx: tx)

                let gameID: String
                if let existing = existingRow, let existingID = existing.string("id") {
                    gameID = existingID
                    touchedGameIDs.insert(gameID)

                    var update = pendingUpdates[gameID] ?? DiscoveredGameUpdate(
                        title: item.title,
                        resolvedBuilds: [],
                        fallbackSystem: item.platformSystem
                    )
                    update.title = item.title
                    if item.isBuildResolved {
                        update.resolvedBuilds.insert(item.buildVariant)
                    }
                    pendingUpdates[gameID] = update
                } else {
                    gameID = UUID().uuidString.lowercased()
                    touchedGameIDs.insert(gameID)
                    let syncID = SyncIDGenerator.uuidV5(for: item.canonicalKey)
                    let builds: [BuildVariant] = item.isBuildResolved ? [item.buildVariant] : []
                    try tx.execute(
                        """
                        INSERT INTO games (
                            id, sync_id, canonical_key, title, source, platform_system,
                            steam_app_id, supported_builds_json, is_favorite, preferred_build,
                            steam_playtime_seconds, updated_at, deleted_at, revision, device_id
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 'auto', NULL, ?, NULL, 1, ?);
                        """,
                        parameters: [
                            .text(gameID),
                            .text(syncID),
                            .text(item.canonicalKey),
                            .text(item.title),
                            .text(item.source.rawValue),
                            .text(item.platformSystem.rawValue),
                            item.steamAppID.map { .integer(Int64($0)) } ?? .null,
                            .text(Self.encodeJSON(builds)),
                            .real(ts),
                            .text(devID),
                        ]
                    )
                }

                // Upsert installation preserving local-only wine_prefix_path & custom_executable_path.
                // When build detection is unresolved (e.g. Steam mid-update or transiently unreadable folder)
                // and an existing installation already lives at this path/owner, keep the known installation
                // intact instead of overwriting or guessing a different variant.
                let installationID = try Self.upsertInstallation(
                    gameID: gameID,
                    item: item,
                    provisionalKey: isProvisionalROM ? item.canonicalKey : nil,
                    verifiedAt: ts,
                    tx: tx
                )
                seenInstallationIDs.insert(installationID)

                // Record durable ROM alias so promoted ROMs remain linked even if installations are
                // later pruned (e.g., folder removed and re-added).
                if isProvisionalROM {
                    try tx.execute(
                        """
                        INSERT INTO rom_aliases (provisional_key, game_id, install_path)
                        VALUES (?, ?, ?)
                        ON CONFLICT(provisional_key) DO UPDATE SET
                            game_id = excluded.game_id,
                            install_path = excluded.install_path;
                        """,
                        parameters: [.text(item.canonicalKey), .text(gameID), .text(item.installPath)]
                    )
                }

                // Upsert discovered local artwork references in `source_url` without ever clobbering
                // user overrides or scraped non-local provider rows (`steam_cdn`, `steamgriddb`, etc.).
                // When an existing `'local'` row changes on disk, clear `local_cache_path = NULL` together
                // with its metadata so the updated file renders immediately instead of a stale cached copy.
                for (slot, sourcePath) in item.localArtworkHints {
                    let dims = item.artworkDimensions[slot]
                    let fingerprint = item.artworkFingerprints[slot] ?? (artworkFingerprintsByPath[sourcePath] ?? nil)
                    let existingArt = try tx.query(
                        "SELECT id, provider_id, source_url, local_cache_path, width, height, is_user_override, updated_at, source_fingerprint FROM game_artwork WHERE game_id = ? AND slot = ?;",
                        parameters: [.text(gameID), .text(slot.rawValue)]
                    ).first
                    if let existingArt {
                        if existingArt.bool("is_user_override") { continue }
                        let existingProvider = existingArt.string("provider_id") ?? "local"
                        // Never let a passive local rescan clobber scraped remote artwork!
                        if existingProvider != "local" { continue }
                        let sameSource = existingArt.string("source_url") == sourcePath
                        let existingW = existingArt.int("width")
                        let existingH = existingArt.int("height")
                        let existingUpdatedAt = existingArt.double("updated_at") ?? 0
                        let existingFingerprint = existingArt.string("source_fingerprint")
                        let existingCachePath = existingArt.string("local_cache_path")
                        let newW = dims?.width
                        let newH = dims?.height
                        let dimsChanged = (newW != existingW) || (newH != existingH)
                        let contentChanged = fingerprint != existingFingerprint
                        // When a cached local file has the same source path & unchanged content fingerprint,
                        // keep the downsampled cached entry hot even though its cached pixel dims are smaller than source.
                        if sameSource && !contentChanged && (existingCachePath != nil && existingFingerprint != nil) {
                            continue
                        }
                        if sameSource && !dimsChanged && !contentChanged { continue }
                        if let artID = existingArt.string("id") {
                            let nextUpdatedAt = max(ts, existingUpdatedAt + 0.001)
                            try tx.execute(
                                """
                                UPDATE game_artwork
                                SET provider_id = 'local',
                                    source_url = ?,
                                    local_cache_path = NULL,
                                    width = ?,
                                    height = ?,
                                    source_fingerprint = ?,
                                    updated_at = ?
                                WHERE id = ?;
                                """,
                                parameters: [
                                    .text(sourcePath),
                                    newW.map { .integer(Int64($0)) } ?? .null,
                                    newH.map { .integer(Int64($0)) } ?? .null,
                                    fingerprint.map(SQLiteValue.text) ?? .null,
                                    .real(nextUpdatedAt),
                                    .text(artID),
                                ]
                            )
                        }
                    } else {
                        try tx.execute(
                            """
                            INSERT INTO game_artwork (
                                id, game_id, slot, provider_id, source_url, local_cache_path,
                                is_user_override, width, height, source_fingerprint, updated_at
                            ) VALUES (?, ?, ?, 'local', ?, NULL, 0, ?, ?, ?, ?);
                            """,
                            parameters: [
                                .text(UUID().uuidString.lowercased()),
                                .text(gameID),
                                .text(slot.rawValue),
                                .text(sourcePath),
                                dims.map { .integer(Int64($0.width)) } ?? .null,
                                dims.map { .integer(Int64($0.height)) } ?? .null,
                                fingerprint.map(SQLiteValue.text) ?? .null,
                                .real(ts),
                            ]
                        )
                    }
                }
            }

            // Mount-safe pruning: retire unseen installations strictly under enumerated scopes,
            // respecting unreadable subtrees and transiently unparseable Steam manifests.
            if !validScopes.isEmpty {
                let prunedGameIDs = try Self.pruneUnseenInstallations(
                    scannedScopes: validScopes,
                    seenInstallationIDs: seenInstallationIDs,
                    tx: tx
                )
                touchedGameIDs.formUnion(prunedGameIDs)
            }

            // Compute final synced fields ONCE per touched game after pruning, bumping revision ONLY if changed.
            for gameID in touchedGameIDs {
                guard let row = try tx.query(
                    "SELECT title, source, platform_system, supported_builds_json, deleted_at FROM games WHERE id = ?;",
                    parameters: [.text(gameID)]
                ).first,
                    row.double("deleted_at") == nil
                else { continue }

                let currentTitle = row.string("title") ?? ""
                let currentSystem = row.string("platform_system") ?? ""
                let currentBuilds = Self.decodeBuilds(row.string("supported_builds_json"))
                let source = row.string("source").flatMap(GameSource.init(rawValue:)) ?? .steam

                let desiredTitle = pendingUpdates[gameID]?.title ?? currentTitle
                var desiredBuilds = currentBuilds
                if let resolved = pendingUpdates[gameID]?.resolvedBuilds {
                    for variant in [BuildVariant.macOS, .windows, .rom] where resolved.contains(variant) && !desiredBuilds.contains(variant) {
                        desiredBuilds.append(variant)
                    }
                }

                let desiredSystem: String
                if source == .steam {
                    let installRows = try tx.query(
                        "SELECT DISTINCT build_variant FROM game_installations WHERE game_id = ?;",
                        parameters: [.text(gameID)]
                    )
                    let activeVariants = installRows.compactMap { $0.string("build_variant").flatMap(BuildVariant.init(rawValue:)) }
                    if !activeVariants.isEmpty {
                        desiredSystem = activeVariants.contains(.macOS) ? PlatformSystem.macOS.rawValue : PlatformSystem.windows.rawValue
                    } else {
                        desiredSystem = currentSystem
                    }
                } else {
                    desiredSystem = pendingUpdates[gameID]?.fallbackSystem.rawValue ?? currentSystem
                }

                let oldBuildsJSON = Self.encodeJSON(currentBuilds)
                let newBuildsJSON = Self.encodeJSON(desiredBuilds)

                if currentTitle != desiredTitle || currentSystem != desiredSystem || oldBuildsJSON != newBuildsJSON {
                    try tx.execute(
                        """
                        UPDATE games
                        SET title = ?, platform_system = ?, supported_builds_json = ?,
                            updated_at = ?, revision = revision + 1, device_id = ?
                        WHERE id = ?;
                        """,
                        parameters: [
                            .text(desiredTitle),
                            .text(desiredSystem),
                            .text(newBuildsJSON),
                            .real(ts),
                            .text(devID),
                            .text(gameID),
                        ]
                    )
                }
            }
        }
    }

    /// Promotes a provisional ROM game (`rom-provisional:...`) to its content-hashed key (`rom:<system>:<hash>`),
    /// preserving durable `rom_aliases` and merging installations, favorites, sessions, overrides, achievements,
    /// snapshots, and user artwork cleanly if the hashed title already exists.
    public func promoteProvisionalROM(gameID: String, system: PlatformSystem, contentHash: String, now: Date = Date()) async throws -> String {
        let targetKey = "rom:\(system.rawValue):\(contentHash)"
        let targetSyncID = SyncIDGenerator.uuidV5(for: targetKey)
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID

        return try await database.inTransaction { tx in
            // Ensure current game's provisional key + install paths are preserved in `rom_aliases`.
            if let srcGameRow = try tx.query("SELECT canonical_key FROM games WHERE id = ?;", parameters: [.text(gameID)]).first,
               let srcKey = srcGameRow.string("canonical_key"),
               srcKey.hasPrefix("rom-provisional:") {
                let instPath = try tx.query(
                    "SELECT install_path FROM game_installations WHERE game_id = ? LIMIT 1;",
                    parameters: [.text(gameID)]
                ).first?.string("install_path") ?? ""
                try tx.execute(
                    """
                    INSERT INTO rom_aliases (provisional_key, game_id, install_path)
                    VALUES (?, ?, ?)
                    ON CONFLICT(provisional_key) DO UPDATE SET
                        game_id = excluded.game_id,
                        install_path = CASE WHEN excluded.install_path != '' THEN excluded.install_path ELSE rom_aliases.install_path END;
                    """,
                    parameters: [.text(srcKey), .text(gameID), .text(instPath)]
                )
            }

            let existingTarget = try tx.query(
                "SELECT id, is_favorite FROM games WHERE canonical_key = ?;",
                parameters: [.text(targetKey)]
            )

            if let targetRow = existingTarget.first, let targetID = targetRow.string("id"), targetID != gameID {
                let sourceRows = try tx.query(
                    "SELECT is_favorite FROM games WHERE id = ?;",
                    parameters: [.text(gameID)]
                )
                let targetFav = targetRow.bool("is_favorite")
                let sourceFav = sourceRows.first?.bool("is_favorite") ?? false
                if sourceFav && !targetFav {
                    try tx.execute(
                        """
                        UPDATE games
                        SET is_favorite = 1, updated_at = ?, revision = revision + 1, device_id = ?
                        WHERE id = ?;
                        """,
                        parameters: [.real(ts), .text(devID), .text(targetID)]
                    )
                }

                // Re-point durable ROM aliases from source game to target game BEFORE deleting source.
                try tx.execute(
                    "UPDATE rom_aliases SET game_id = ? WHERE game_id = ?;",
                    parameters: [.text(targetID), .text(gameID)]
                )

                // Merge installations: preserve distinct ROM install paths; if a duplicate path already exists on
                // target, re-point any play_sessions referencing the discarded installation before deleting it.
                let sourceInstalls = try tx.query(
                    "SELECT id, build_variant, install_owner, install_path FROM game_installations WHERE game_id = ?;",
                    parameters: [.text(gameID)]
                )
                for srcInst in sourceInstalls {
                    guard let srcInstID = srcInst.string("id"),
                          let variant = srcInst.string("build_variant"),
                          let owner = srcInst.string("install_owner"),
                          let installPath = srcInst.string("install_path")
                    else { continue }

                    let existingTargetInst: [SQLiteRow]
                    if variant == BuildVariant.rom.rawValue {
                        existingTargetInst = try tx.query(
                            """
                            SELECT id FROM game_installations
                            WHERE game_id = ? AND build_variant = 'rom' AND install_owner = ? AND install_path = ?;
                            """,
                            parameters: [.text(targetID), .text(owner), .text(installPath)]
                        )
                    } else {
                        existingTargetInst = try tx.query(
                            """
                            SELECT id FROM game_installations
                            WHERE game_id = ? AND build_variant = ? AND install_owner = ?;
                            """,
                            parameters: [.text(targetID), .text(variant), .text(owner)]
                        )
                    }

                    if let survivingInstID = existingTargetInst.first?.string("id") {
                        try tx.execute(
                            "UPDATE play_sessions SET installation_id = ? WHERE installation_id = ?;",
                            parameters: [.text(survivingInstID), .text(srcInstID)]
                        )
                        try tx.execute(
                            "UPDATE game_installations SET rom_hash = COALESCE(rom_hash, ?) WHERE id = ?;",
                            parameters: [.text(contentHash), .text(survivingInstID)]
                        )
                        try tx.execute("DELETE FROM game_installations WHERE id = ?;", parameters: [.text(srcInstID)])
                    } else {
                        try tx.execute(
                            "UPDATE game_installations SET game_id = ?, rom_hash = ? WHERE id = ?;",
                            parameters: [.text(targetID), .text(contentHash), .text(srcInstID)]
                        )
                    }
                }

                // Move play sessions, achievements, snapshots
                try tx.execute("UPDATE play_sessions SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
                try tx.execute("UPDATE OR IGNORE achievements SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
                try tx.execute("UPDATE save_snapshots SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])

                // Merge artwork: source user overrides always win over non-override target slots; missing slots copy over.
                let sourceArtwork = try tx.query(
                    "SELECT id, slot, is_user_override FROM game_artwork WHERE game_id = ?;",
                    parameters: [.text(gameID)]
                )
                for srcArt in sourceArtwork {
                    guard let srcArtID = srcArt.string("id"), let slot = srcArt.string("slot") else { continue }
                    let srcIsOverride = srcArt.bool("is_user_override")
                    let targetArt = try tx.query(
                        "SELECT id, is_user_override FROM game_artwork WHERE game_id = ? AND slot = ?;",
                        parameters: [.text(targetID), .text(slot)]
                    ).first

                    if let targetArt, let targetArtID = targetArt.string("id") {
                        let targetIsOverride = targetArt.bool("is_user_override")
                        if srcIsOverride && !targetIsOverride {
                            try tx.execute("DELETE FROM game_artwork WHERE id = ?;", parameters: [.text(targetArtID)])
                            try tx.execute("UPDATE game_artwork SET game_id = ? WHERE id = ?;", parameters: [.text(targetID), .text(srcArtID)])
                        }
                    } else {
                        try tx.execute("UPDATE game_artwork SET game_id = ? WHERE id = ?;", parameters: [.text(targetID), .text(srcArtID)])
                    }
                }

                // Merge game_overrides: source's live override wins if target has no override OR only a tombstoned one.
                let sourceOverride = try tx.query(
                    "SELECT id, deleted_at FROM game_overrides WHERE game_id = ?;",
                    parameters: [.text(gameID)]
                ).first
                if let sourceOverride, let srcOvID = sourceOverride.string("id"), sourceOverride.double("deleted_at") == nil {
                    let targetOverride = try tx.query(
                        "SELECT id, deleted_at FROM game_overrides WHERE game_id = ?;",
                        parameters: [.text(targetID)]
                    ).first
                    if let targetOverride, let targetOvID = targetOverride.string("id") {
                        if targetOverride.double("deleted_at") != nil {
                            try tx.execute("DELETE FROM game_overrides WHERE id = ?;", parameters: [.text(targetOvID)])
                            try tx.execute("UPDATE game_overrides SET game_id = ? WHERE id = ?;", parameters: [.text(targetID), .text(srcOvID)])
                        }
                    } else {
                        try tx.execute("UPDATE game_overrides SET game_id = ? WHERE id = ?;", parameters: [.text(targetID), .text(srcOvID)])
                    }
                }

                try tx.execute("DELETE FROM games WHERE id = ?;", parameters: [.text(gameID)])
                return targetID
            } else {
                try tx.execute(
                    """
                    UPDATE games
                    SET canonical_key = ?, sync_id = ?, updated_at = ?, revision = revision + 1, device_id = ?
                    WHERE id = ?;
                    """,
                    parameters: [.text(targetKey), .text(targetSyncID), .real(ts), .text(devID), .text(gameID)]
                )
                try tx.execute(
                    "UPDATE game_installations SET rom_hash = ? WHERE game_id = ?;",
                    parameters: [.text(contentHash), .text(gameID)]
                )
                return gameID
            }
        }
    }

    // MARK: - Queries

    /// Reads games, installations, overrides, artwork, and derived playtime inside a single read snapshot transaction.
    public func fetchLibraryGames() async throws -> [LibraryGame] {
        try await database.inReadTransaction { tx in
            let gameRows = try tx.query(
                """
                SELECT g.*,
                       COALESCE(ps.total_seconds, 0) AS derived_playtime_seconds,
                       COALESCE(ps_post.post_seconds, 0) AS post_steam_sync_seconds,
                       ps.last_played_at AS derived_last_played_at
                FROM games g
                LEFT JOIN (
                    SELECT game_id,
                           SUM(duration_seconds) AS total_seconds,
                           MAX(CASE WHEN status IN ('running', 'completed') OR duration_seconds > 0 THEN COALESCE(ended_at, started_at) END) AS last_played_at
                    FROM play_sessions
                    WHERE deleted_at IS NULL
                    GROUP BY game_id
                ) ps ON ps.game_id = g.id
                LEFT JOIN (
                    SELECT s.game_id,
                           SUM(s.duration_seconds) AS post_seconds
                    FROM play_sessions s
                    JOIN games gg ON gg.id = s.game_id
                    WHERE s.deleted_at IS NULL
                      AND gg.steam_playtime_synced_at IS NOT NULL
                      AND COALESCE(s.ended_at, s.started_at) > gg.steam_playtime_synced_at
                    GROUP BY s.game_id
                ) ps_post ON ps_post.game_id = g.id
                WHERE g.deleted_at IS NULL
                ORDER BY g.title COLLATE NOCASE ASC;
                """
            )

            let installRows = try tx.query("SELECT * FROM game_installations;")
            let overrideRows = try tx.query("SELECT * FROM game_overrides WHERE deleted_at IS NULL;")
            let artworkRows = try tx.query("SELECT * FROM game_artwork;")

            var installsByGame: [String: [GameInstallation]] = [:]
            for row in installRows {
                guard let inst = Self.parseInstallation(row) else { continue }
                installsByGame[inst.gameID, default: []].append(inst)
            }

            var overridesByGame: [String: GameOverride] = [:]
            for row in overrideRows {
                guard let ov = Self.parseOverride(row) else { continue }
                overridesByGame[ov.gameID] = ov
            }

            var artworkByGame: [String: [ArtworkSlot: GameArtworkRecord]] = [:]
            for row in artworkRows {
                guard let art = Self.parseArtwork(row) else { continue }
                artworkByGame[art.gameID, default: [:]][art.slot] = art
            }

            return gameRows.compactMap { row -> LibraryGame? in
                guard let game = Self.parseGame(row) else { return nil }
                let playtime = row.int("derived_playtime_seconds") ?? 0
                let postSteamPlaytime = row.int("post_steam_sync_seconds") ?? 0
                let sessionLastPlayed = row.double("derived_last_played_at").map { Date(timeIntervalSince1970: $0) }
                let effectiveLastPlayed: Date? = {
                    switch (sessionLastPlayed, game.steamLastPlayedAt) {
                    case let (a?, b?): return max(a, b)
                    case let (a?, nil): return a
                    case let (nil, b?): return b
                    case (nil, nil): return nil
                    }
                }()
                return LibraryGame(
                    game: game,
                    installations: installsByGame[game.id] ?? [],
                    override: overridesByGame[game.id],
                    artwork: artworkByGame[game.id] ?? [:],
                    totalPlaytimeSeconds: playtime,
                    postSteamSyncPlaytimeSeconds: postSteamPlaytime,
                    lastPlayedAt: effectiveLastPlayed
                )
            }
        }
    }

    // MARK: - Mutations

    public func setFavorite(gameID: String, isFavorite: Bool, now: Date = Date()) async throws {
        try await database.execute(
            """
            UPDATE games
            SET is_favorite = ?, updated_at = ?, revision = revision + 1, device_id = ?
            WHERE id = ?;
            """,
            parameters: [
                .integer(isFavorite ? 1 : 0),
                .real(now.timeIntervalSince1970),
                .text(deviceID),
                .text(gameID),
            ]
        )
    }

    public func hideGame(gameID: String, now: Date = Date()) async throws {
        let ts = now.timeIntervalSince1970
        try await database.execute(
            """
            UPDATE games
            SET deleted_at = ?, updated_at = ?, revision = revision + 1, device_id = ?
            WHERE id = ? AND deleted_at IS NULL;
            """,
            parameters: [.real(ts), .real(ts), .text(deviceID), .text(gameID)]
        )
    }

    public func restoreTombstonedGame(gameID: String, now: Date = Date()) async throws {
        try await database.execute(
            """
            UPDATE games
            SET deleted_at = NULL, updated_at = ?, revision = revision + 1, device_id = ?
            WHERE id = ? AND deleted_at IS NOT NULL;
            """,
            parameters: [
                .real(now.timeIntervalSince1970),
                .text(deviceID),
                .text(gameID),
            ]
        )
    }

    public func saveOverride(_ override: GameOverride, now: Date = Date()) async throws {
        try await saveOverrideAndLocalPaths(
            override,
            installationID: nil,
            customExecutablePath: nil,
            winePrefixPath: nil,
            now: now
        )
    }

    /// Atomically persists per-game synced overrides and optional machine-local installation paths
    /// in a single SQLite transaction. Validates that `installationID` exists and belongs to `override.gameID`
    /// so stale installation edits roll back cleanly rather than silently succeeding.
    public func saveOverrideAndLocalPaths(
        _ override: GameOverride,
        installationID: String?,
        customExecutablePath: String?,
        winePrefixPath: String?,
        now: Date = Date()
    ) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            if let installationID {
                let exists = try tx.query(
                    "SELECT id FROM game_installations WHERE id = ? AND game_id = ?;",
                    parameters: [.text(installationID), .text(override.gameID)]
                )
                guard !exists.isEmpty else {
                    throw LibraryRepositoryError.installationNotFound(installationID)
                }
            }

            try tx.execute(
                """
                INSERT INTO game_overrides (
                    id, sync_id, game_id, preferred_build, runner_id, display_policy,
                    launch_args_json, env_vars_json, custom_save_paths_json,
                    updated_at, deleted_at, revision, device_id
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, 1, ?)
                ON CONFLICT(game_id) DO UPDATE SET
                    preferred_build = excluded.preferred_build,
                    runner_id = excluded.runner_id,
                    display_policy = excluded.display_policy,
                    launch_args_json = excluded.launch_args_json,
                    env_vars_json = excluded.env_vars_json,
                    custom_save_paths_json = excluded.custom_save_paths_json,
                    updated_at = excluded.updated_at,
                    deleted_at = NULL,
                    revision = game_overrides.revision + 1,
                    device_id = excluded.device_id;
                """,
                parameters: [
                    .text(override.id),
                    .text(override.syncID),
                    .text(override.gameID),
                    override.preferredBuild.map { .text($0.rawValue) } ?? .null,
                    override.runnerID.map { .text($0.rawValue) } ?? .null,
                    override.displayPolicy.map { .text($0.rawValue) } ?? .null,
                    .text(Self.encodeJSON(override.launchArgs)),
                    .text(Self.encodeJSON(override.envVars)),
                    .text(Self.encodeJSON(override.customSavePaths)),
                    .real(ts),
                    .text(devID),
                ]
            )

            if let installationID {
                try tx.execute(
                    """
                    UPDATE game_installations
                    SET custom_executable_path = ?, wine_prefix_path = ?
                    WHERE id = ? AND game_id = ?;
                    """,
                    parameters: [
                        customExecutablePath.flatMap { $0.isEmpty ? nil : SQLiteValue.text($0) } ?? .null,
                        winePrefixPath.flatMap { $0.isEmpty ? nil : SQLiteValue.text($0) } ?? .null,
                        .text(installationID),
                        .text(override.gameID),
                    ]
                )
            }
        }
    }

    public func clearOverride(gameID: String, now: Date = Date()) async throws {
        try await clearOverrideAndLocalPaths(gameID: gameID, installationID: nil, now: now)
    }

    /// Atomically tombstones a game's override and clears local installation path overrides in one transaction.
    public func clearOverrideAndLocalPaths(
        gameID: String,
        installationID: String?,
        now: Date = Date()
    ) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            if let installationID {
                let exists = try tx.query(
                    "SELECT id FROM game_installations WHERE id = ? AND game_id = ?;",
                    parameters: [.text(installationID), .text(gameID)]
                )
                guard !exists.isEmpty else {
                    throw LibraryRepositoryError.installationNotFound(installationID)
                }
            }

            try tx.execute(
                """
                UPDATE game_overrides
                SET deleted_at = ?, updated_at = ?, revision = revision + 1, device_id = ?
                WHERE game_id = ?;
                """,
                parameters: [
                    .real(ts),
                    .real(ts),
                    .text(devID),
                    .text(gameID),
                ]
            )

            if let installationID {
                try tx.execute(
                    """
                    UPDATE game_installations
                    SET custom_executable_path = NULL, wine_prefix_path = NULL
                    WHERE id = ? AND game_id = ?;
                    """,
                    parameters: [.text(installationID), .text(gameID)]
                )
            } else {
                try tx.execute(
                    """
                    UPDATE game_installations
                    SET custom_executable_path = NULL, wine_prefix_path = NULL
                    WHERE game_id = ?;
                    """,
                    parameters: [.text(gameID)]
                )
            }
        }
    }

    public func updateLocalInstallationPaths(
        installationID: String,
        customExecutablePath: String?,
        winePrefixPath: String?
    ) async throws {
        try await database.execute(
            """
            UPDATE game_installations
            SET custom_executable_path = ?, wine_prefix_path = ?
            WHERE id = ?;
            """,
            parameters: [
                customExecutablePath.flatMap { $0.isEmpty ? nil : SQLiteValue.text($0) } ?? .null,
                winePrefixPath.flatMap { $0.isEmpty ? nil : SQLiteValue.text($0) } ?? .null,
                .text(installationID),
            ]
        )
    }

    public func upsertArtwork(_ record: GameArtworkRecord, sourceFingerprint: String? = nil) async throws {
        try await database.execute(
            """
            INSERT INTO game_artwork (
                id, game_id, slot, provider_id, source_url, local_cache_path,
                is_user_override, width, height, source_fingerprint, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(game_id, slot) DO UPDATE SET
                provider_id = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.provider_id ELSE game_artwork.provider_id END,
                source_url = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.source_url ELSE game_artwork.source_url END,
                local_cache_path = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.local_cache_path ELSE game_artwork.local_cache_path END,
                is_user_override = CASE WHEN excluded.is_user_override = 1 THEN 1 ELSE game_artwork.is_user_override END,
                width = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.width ELSE game_artwork.width END,
                height = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.height ELSE game_artwork.height END,
                source_fingerprint = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.source_fingerprint ELSE game_artwork.source_fingerprint END,
                updated_at = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.updated_at ELSE game_artwork.updated_at END;
            """,
            parameters: [
                .text(record.id),
                .text(record.gameID),
                .text(record.slot.rawValue),
                .text(record.providerID),
                record.sourceURL.map(SQLiteValue.text) ?? .null,
                record.localCachePath.map(SQLiteValue.text) ?? .null,
                .integer(record.isUserOverride ? 1 : 0),
                record.width.map { .integer(Int64($0)) } ?? .null,
                record.height.map { .integer(Int64($0)) } ?? .null,
                sourceFingerprint.map(SQLiteValue.text) ?? .null,
                .real(record.updatedAt.timeIntervalSince1970),
            ]
        )
    }

    public func deleteArtwork(gameID: String, slot: ArtworkSlot) async throws {
        try await database.execute(
            "DELETE FROM game_artwork WHERE game_id = ? AND slot = ?;",
            parameters: [.text(gameID), .text(slot.rawValue)]
        )
    }

    public func fetchArtworkCachePath(gameID: String, slot: ArtworkSlot) async throws -> String? {
        let rows = try await database.query(
            "SELECT local_cache_path FROM game_artwork WHERE game_id = ? AND slot = ?;",
            parameters: [.text(gameID), .text(slot.rawValue)]
        )
        return rows.first?.string("local_cache_path")
    }

    public func fetchReferencedArtworkCachePaths() async throws -> Set<String> {
        let rows = try await database.query(
            "SELECT local_cache_path FROM game_artwork WHERE local_cache_path IS NOT NULL AND local_cache_path != '';"
        )
        return Set(rows.compactMap { $0.string("local_cache_path") })
    }

    public func fetchReferencedCustomArtworkCachePaths() async throws -> Set<String> {
        let rows = try await database.query(
            "SELECT local_cache_path FROM game_artwork WHERE is_user_override = 1 AND local_cache_path IS NOT NULL AND local_cache_path != '';"
        )
        return Set(rows.compactMap { $0.string("local_cache_path") })
    }

    public func clearArtworkCachePaths(_ relativePaths: Set<String>) async throws {
        guard !relativePaths.isEmpty else { return }
        let ts = Date().timeIntervalSince1970
        try await database.inTransaction { tx in
            for rel in relativePaths {
                try tx.execute(
                    """
                    UPDATE game_artwork
                    SET local_cache_path = NULL, updated_at = ?
                    WHERE local_cache_path = ? AND is_user_override = 0;
                    """,
                    parameters: [.real(ts), .text(rel)]
                )
            }
        }
    }

    public func fetchUnhydratedRemoteArtwork() async throws -> [GameArtworkRecord] {
        let rows = try await database.query(
            """
            SELECT id, game_id, slot, provider_id, source_url, local_cache_path,
                   is_user_override, width, height, updated_at
            FROM game_artwork
            WHERE is_user_override = 0
              AND (local_cache_path IS NULL OR local_cache_path = '')
              AND (source_url LIKE 'https://%' OR source_url LIKE 'embedded://%');
            """
        )
        return rows.compactMap { row in
            guard let id = row.string("id"),
                  let gameID = row.string("game_id"),
                  let slotRaw = row.string("slot"),
                  let slot = ArtworkSlot(rawValue: slotRaw),
                  let providerID = row.string("provider_id")
            else { return nil }
            return GameArtworkRecord(
                id: id,
                gameID: gameID,
                slot: slot,
                providerID: providerID,
                sourceURL: row.string("source_url"),
                localCachePath: row.string("local_cache_path"),
                isUserOverride: row.bool("is_user_override"),
                width: row.int("width"),
                height: row.int("height"),
                updatedAt: Date(timeIntervalSince1970: row.double("updated_at") ?? 0)
            )
        }
    }

    public func clearNonOverrideArtworkCachePaths() async throws {
        let ts = Date().timeIntervalSince1970
        try await database.execute(
            """
            UPDATE game_artwork
            SET local_cache_path = NULL, updated_at = ?
            WHERE is_user_override = 0 AND local_cache_path IS NOT NULL;
            """,
            parameters: [.real(ts)]
        )
    }

    public func insertPlaySession(_ session: PlaySessionRecord) async throws {
        try await database.execute(
            """
            INSERT INTO play_sessions (
                id, sync_id, game_id, installation_id, runner_id, device_id,
                started_at, ended_at, sleep_excluded_seconds, duration_seconds,
                exit_code, status, launch_strategy, tracked_pid, tracked_pid_start_time,
                tracked_bundle_id, tracked_executable_path, tracked_wine_prefix,
                pinned_runtime_path, protected_save_roots_json, updated_at, deleted_at, revision
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?);
            """,
            parameters: [
                .text(session.id),
                .text(session.syncID),
                .text(session.gameID),
                session.installationID.map(SQLiteValue.text) ?? .null,
                .text(session.runnerID.rawValue),
                .text(session.deviceID),
                .real(session.startedAt.timeIntervalSince1970),
                session.endedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
                .integer(Int64(session.sleepExcludedSeconds)),
                .integer(Int64(session.durationSeconds)),
                session.exitCode.map { .integer(Int64($0)) } ?? .null,
                .text(session.status.rawValue),
                .text(session.launchStrategy.rawValue),
                session.trackedPID.map { .integer(Int64($0)) } ?? .null,
                session.trackedPIDStartTime.map(SQLiteValue.real) ?? .null,
                session.trackedBundleID.map(SQLiteValue.text) ?? .null,
                session.trackedExecutablePath.map(SQLiteValue.text) ?? .null,
                session.trackedWinePrefix.map(SQLiteValue.text) ?? .null,
                session.pinnedRuntimePath.map(SQLiteValue.text) ?? .null,
                .text(Self.encodeJSON(session.protectedSaveRoots)),
                .real(session.updatedAt.timeIntervalSince1970),
                .integer(Int64(session.revision)),
            ]
        )
    }

    public func updatePlaySessionProcess(
        sessionID: String,
        status: PlaySessionStatus,
        pid: Int32?,
        pidStartTime: Double?,
        now: Date = Date()
    ) async throws {
        try await database.execute(
            """
            UPDATE play_sessions
            SET status = ?, tracked_pid = ?, tracked_pid_start_time = ?,
                updated_at = ?, revision = revision + 1
            WHERE id = ?;
            """,
            parameters: [
                .text(status.rawValue),
                pid.map { .integer(Int64($0)) } ?? .null,
                pidStartTime.map(SQLiteValue.real) ?? .null,
                .real(now.timeIntervalSince1970),
                .text(sessionID),
            ]
        )
    }

    public func updatePlaySessionSleep(
        sessionID: String,
        sleepExcludedSeconds: Int,
        now: Date = Date()
    ) async throws {
        try await database.execute(
            """
            UPDATE play_sessions
            SET sleep_excluded_seconds = ?, updated_at = ?, revision = revision + 1
            WHERE id = ?;
            """,
            parameters: [
                .integer(Int64(max(0, sleepExcludedSeconds))),
                .real(now.timeIntervalSince1970),
                .text(sessionID),
            ]
        )
    }

    public func finalizePlaySession(
        sessionID: String,
        status: PlaySessionStatus,
        endedAt: Date,
        sleepExcludedSeconds: Int,
        durationSeconds: Int,
        exitCode: Int?,
        now: Date = Date()
    ) async throws {
        try await database.execute(
            """
            UPDATE play_sessions
            SET status = ?, ended_at = ?, sleep_excluded_seconds = ?,
                duration_seconds = ?, exit_code = ?, updated_at = ?, revision = revision + 1
            WHERE id = ?;
            """,
            parameters: [
                .text(status.rawValue),
                .real(endedAt.timeIntervalSince1970),
                .integer(Int64(max(0, sleepExcludedSeconds))),
                .integer(Int64(max(0, durationSeconds))),
                exitCode.map { .integer(Int64($0)) } ?? .null,
                .real(now.timeIntervalSince1970),
                .text(sessionID),
            ]
        )
    }

    public func fetchUnfinishedPlaySessions() async throws -> [PlaySessionRecord] {
        let rows = try await database.query(
            """
            SELECT id, sync_id, game_id, installation_id, runner_id, device_id,
                   started_at, ended_at, sleep_excluded_seconds, duration_seconds,
                   exit_code, status, launch_strategy, tracked_pid, tracked_pid_start_time,
                   tracked_bundle_id, tracked_executable_path, tracked_wine_prefix,
                   pinned_runtime_path, protected_save_roots_json, updated_at, deleted_at, revision
            FROM play_sessions
            WHERE deleted_at IS NULL AND status IN ('launching', 'running')
            ORDER BY started_at ASC;
            """
        )
        return rows.compactMap(Self.parsePlaySession)
    }

    public func fetchPlaySessions(gameID: String) async throws -> [PlaySessionRecord] {
        let rows = try await database.query(
            """
            SELECT id, sync_id, game_id, installation_id, runner_id, device_id,
                   started_at, ended_at, sleep_excluded_seconds, duration_seconds,
                   exit_code, status, launch_strategy, tracked_pid, tracked_pid_start_time,
                   tracked_bundle_id, tracked_executable_path, tracked_wine_prefix,
                   pinned_runtime_path, protected_save_roots_json, updated_at, deleted_at, revision
            FROM play_sessions
            WHERE deleted_at IS NULL AND game_id = ?
            ORDER BY started_at DESC;
            """,
            parameters: [.text(gameID)]
        )
        return rows.compactMap(Self.parsePlaySession)
    }

    public func setCustomExecutablePath(installationID: String, path: String?) async throws {
        try await database.execute(
            """
            UPDATE game_installations
            SET custom_executable_path = ?, last_verified_at = ?
            WHERE id = ?;
            """,
            parameters: [
                path.map(SQLiteValue.text) ?? .null,
                .real(Date().timeIntervalSince1970),
                .text(installationID),
            ]
        )
    }

    private static func parsePlaySession(_ row: SQLiteRow) -> PlaySessionRecord? {
        guard let id = row.string("id"),
              let syncID = row.string("sync_id"),
              let gameID = row.string("game_id"),
              let runnerRaw = row.string("runner_id"),
              let runnerID = RunnerID(rawValue: runnerRaw),
              let statusRaw = row.string("status"),
              let status = PlaySessionStatus(rawValue: statusRaw),
              let strategyRaw = row.string("launch_strategy"),
              let strategy = LaunchStrategyKind(rawValue: strategyRaw)
        else { return nil }

        let roots: [String] = {
            guard let json = row.string("protected_save_roots_json"),
                  let data = json.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String].self, from: data)
            else { return [] }
            return decoded
        }()

        return PlaySessionRecord(
            id: id,
            syncID: syncID,
            gameID: gameID,
            installationID: row.string("installation_id"),
            runnerID: runnerID,
            deviceID: row.string("device_id") ?? "local",
            startedAt: Date(timeIntervalSince1970: row.double("started_at") ?? 0),
            endedAt: row.double("ended_at").map { Date(timeIntervalSince1970: $0) },
            sleepExcludedSeconds: row.int("sleep_excluded_seconds") ?? 0,
            durationSeconds: row.int("duration_seconds") ?? 0,
            exitCode: row.int("exit_code"),
            status: status,
            launchStrategy: strategy,
            trackedPID: row.int("tracked_pid").map(Int32.init),
            trackedPIDStartTime: row.double("tracked_pid_start_time"),
            trackedBundleID: row.string("tracked_bundle_id"),
            trackedExecutablePath: row.string("tracked_executable_path"),
            trackedWinePrefix: row.string("tracked_wine_prefix"),
            pinnedRuntimePath: row.string("pinned_runtime_path"),
            protectedSaveRoots: roots,
            updatedAt: Date(timeIntervalSince1970: row.double("updated_at") ?? 0),
            deletedAt: row.double("deleted_at").map { Date(timeIntervalSince1970: $0) },
            revision: row.int("revision") ?? 1
        )
    }

    /// Upserts owned Steam games from `IPlayerService/GetOwnedGames` for `accountID`, persisting
    /// Steam playtime baselines, `rtime_last_played`, and account ownership without overwriting
    /// local installations, favorites, or user overrides. When switching accounts, prunes uninstalled
    /// Steam catalog entries that belonged strictly to a different Steam account.
    public func upsertOwnedSteamGames(
        _ ownedGames: [SteamOwnedGame],
        accountID: String? = nil,
        now: Date = Date()
    ) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        let normalizedAccount = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeAccount: String? = (normalizedAccount?.isEmpty == false) ? normalizedAccount : nil
        let syncedAppIDs = Set(ownedGames.map(\.appID))

        try await database.inTransaction { tx in
            // If we know the active Steam account, prune uninstalled Steam catalog entries owned by a
            // different account (or removed from this account's owned list) ONLY when they have zero
            // durable user data (installations, favorites, sessions, overrides, custom artwork, or save snapshots).
            if let activeAccount {
                let candidateRows = try tx.query(
                    """
                    SELECT g.id, g.steam_app_id, g.steam_owner_account_id
                    FROM games g
                    WHERE g.source = 'steam'
                      AND g.deleted_at IS NULL
                      AND g.is_favorite = 0
                      AND NOT EXISTS (SELECT 1 FROM game_installations gi WHERE gi.game_id = g.id)
                      AND NOT EXISTS (SELECT 1 FROM play_sessions ps WHERE ps.game_id = g.id AND ps.deleted_at IS NULL)
                      AND NOT EXISTS (SELECT 1 FROM game_overrides go WHERE go.game_id = g.id AND go.deleted_at IS NULL)
                      AND NOT EXISTS (SELECT 1 FROM game_artwork ga WHERE ga.game_id = g.id AND ga.is_user_override = 1)
                      AND NOT EXISTS (SELECT 1 FROM save_snapshots ss WHERE ss.game_id = g.id AND ss.deleted_at IS NULL);
                    """
                )
                for row in candidateRows {
                    guard let gid = row.string("id") else { continue }
                    let owner = row.string("steam_owner_account_id")
                    let appID = row.int("steam_app_id")
                    if let owner, owner != activeAccount {
                        try tx.execute("DELETE FROM games WHERE id = ?;", parameters: [.text(gid)])
                    } else if let appID, !ownedGames.isEmpty, !syncedAppIDs.contains(appID), owner == activeAccount {
                        try tx.execute("DELETE FROM games WHERE id = ?;", parameters: [.text(gid)])
                    }
                }
                // For preserved Steam games (installed/favorited/snapshots/custom art) previously linked
                // to a DIFFERENT Steam account, clear that other account's remote playtime & last-played metadata
                // while preserving all local sessions, artwork, and snapshots intact!
                try tx.execute(
                    """
                    UPDATE games
                    SET steam_playtime_seconds = NULL,
                        steam_last_played_at = NULL,
                        steam_owner_account_id = NULL,
                        steam_playtime_synced_at = NULL,
                        updated_at = ?, revision = revision + 1, device_id = ?
                    WHERE source = 'steam'
                      AND steam_owner_account_id IS NOT NULL
                      AND steam_owner_account_id != ?;
                    """,
                    parameters: [.real(ts), .text(devID), .text(activeAccount)]
                )
            }

            for item in ownedGames {
                let canonicalKey = "steam:\(item.appID)"
                let incomingLastPlayed = item.lastPlayedAt?.timeIntervalSince1970
                let existing = try tx.query(
                    """
                    SELECT id, steam_playtime_seconds, steam_last_played_at, steam_owner_account_id, steam_playtime_synced_at
                    FROM games WHERE canonical_key = ?;
                    """,
                    parameters: [.text(canonicalKey)]
                ).first
                if let existing, let gameID = existing.string("id") {
                    let prevPlaytime = existing.int("steam_playtime_seconds")
                    let prevLastPlayed = existing.double("steam_last_played_at")
                    let prevOwner = existing.string("steam_owner_account_id")
                    let prevSyncedAt = existing.double("steam_playtime_synced_at")
                    let sameOwner = (activeAccount == nil || prevOwner == nil || prevOwner == activeAccount)
                    let effectiveLastPlayed: Double? = {
                        if !sameOwner {
                            return incomingLastPlayed
                        }
                        switch (prevLastPlayed, incomingLastPlayed) {
                        case let (a?, b?): return max(a, b)
                        case let (nil, b?): return b
                        case let (a?, nil): return a
                        case (nil, nil): return nil
                        }
                    }()
                    // Only advance `steam_playtime_seconds` & `steam_playtime_synced_at` when:
                    //   (a) this is the first Steam playtime sync or an account switch, OR
                    //   (b) Steam playtime strictly increased AND has caught up to all local sessions
                    //       recorded since `prevSyncedAt` (`item.playtimeSeconds >= prevPlaytime + postSyncLocal`).
                    // On unchanged syncs OR partial catch-ups (`prevPlaytime < item < prevPlaytime + postSyncLocal`),
                    // keep the existing baseline & watermark so displayed total neither regresses nor double-counts!
                    let effectiveSteamPlaytime: Int
                    let effectiveSyncedAt: Double
                    if sameOwner, let prevPlaytime, let prevSyncedAt {
                        let postSyncLocal = try tx.query(
                            """
                            SELECT COALESCE(SUM(duration_seconds), 0) AS post_seconds
                            FROM play_sessions
                            WHERE game_id = ?
                              AND deleted_at IS NULL
                              AND COALESCE(ended_at, started_at) > ?;
                            """,
                            parameters: [.text(gameID), .real(prevSyncedAt)]
                        ).first?.int("post_seconds") ?? 0
                        if item.playtimeSeconds > prevPlaytime && item.playtimeSeconds >= prevPlaytime + postSyncLocal {
                            effectiveSteamPlaytime = item.playtimeSeconds
                            effectiveSyncedAt = ts
                        } else {
                            effectiveSteamPlaytime = prevPlaytime
                            effectiveSyncedAt = prevSyncedAt
                        }
                    } else {
                        effectiveSteamPlaytime = item.playtimeSeconds
                        effectiveSyncedAt = ts
                    }
                    let changed = prevPlaytime != effectiveSteamPlaytime
                        || prevLastPlayed != effectiveLastPlayed
                        || (activeAccount != nil && prevOwner != activeAccount)
                        || prevSyncedAt != effectiveSyncedAt
                    if changed {
                        try tx.execute(
                            """
                            UPDATE games
                            SET steam_playtime_seconds = ?,
                                steam_last_played_at = ?,
                                steam_owner_account_id = COALESCE(?, steam_owner_account_id),
                                steam_playtime_synced_at = ?,
                                updated_at = ?, revision = revision + 1, device_id = ?
                            WHERE id = ?;
                            """,
                            parameters: [
                                .integer(Int64(effectiveSteamPlaytime)),
                                effectiveLastPlayed.map(SQLiteValue.real) ?? .null,
                                activeAccount.map(SQLiteValue.text) ?? .null,
                                .real(effectiveSyncedAt),
                                .real(ts),
                                .text(devID),
                                .text(gameID),
                            ]
                        )
                    }
                } else {
                    let syncID = SyncIDGenerator.uuidV5(for: canonicalKey)
                    try tx.execute(
                        """
                        INSERT INTO games (
                            id, sync_id, canonical_key, title, source, platform_system,
                            steam_app_id, supported_builds_json, is_favorite, preferred_build,
                            steam_playtime_seconds, steam_last_played_at, steam_owner_account_id,
                            steam_playtime_synced_at, updated_at, deleted_at, revision, device_id
                        ) VALUES (?, ?, ?, ?, 'steam', 'windows', ?, '[]', 0, 'auto', ?, ?, ?, ?, ?, NULL, 1, ?);
                        """,
                        parameters: [
                            .text(UUID().uuidString.lowercased()),
                            .text(syncID),
                            .text(canonicalKey),
                            .text(item.title),
                            .integer(Int64(item.appID)),
                            .integer(Int64(item.playtimeSeconds)),
                            incomingLastPlayed.map(SQLiteValue.real) ?? .null,
                            activeAccount.map(SQLiteValue.text) ?? .null,
                            .real(ts),
                            .real(ts),
                            .text(devID),
                        ]
                    )
                }
            }
        }
    }

    /// Removes uninstalled Steam catalog rows with zero durable user data (installations, favorites,
    /// sessions, overrides, custom artwork, or Save Vault snapshots) after signing out of Steam, and clears
    /// remote Steam account playtime/last-played metadata from preserved titles so no private account data remains.
    public func clearUninstalledOwnedSteamGames(forAccountID accountID: String? = nil, now: Date = Date()) async throws {
        let trimmed = accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            if let trimmed, !trimmed.isEmpty {
                try tx.execute(
                    """
                    DELETE FROM games
                    WHERE source = 'steam'
                      AND deleted_at IS NULL
                      AND (steam_owner_account_id = ? OR steam_owner_account_id IS NULL)
                      AND is_favorite = 0
                      AND NOT EXISTS (SELECT 1 FROM game_installations gi WHERE gi.game_id = games.id)
                      AND NOT EXISTS (SELECT 1 FROM play_sessions ps WHERE ps.game_id = games.id AND ps.deleted_at IS NULL)
                      AND NOT EXISTS (SELECT 1 FROM game_overrides go WHERE go.game_id = games.id AND go.deleted_at IS NULL)
                      AND NOT EXISTS (SELECT 1 FROM game_artwork ga WHERE ga.game_id = games.id AND ga.is_user_override = 1)
                      AND NOT EXISTS (SELECT 1 FROM save_snapshots ss WHERE ss.game_id = games.id AND ss.deleted_at IS NULL);
                    """,
                    parameters: [.text(trimmed)]
                )
                try tx.execute(
                    """
                    UPDATE games
                    SET steam_playtime_seconds = NULL,
                        steam_last_played_at = NULL,
                        steam_owner_account_id = NULL,
                        steam_playtime_synced_at = NULL,
                        updated_at = ?, revision = revision + 1, device_id = ?
                    WHERE source = 'steam'
                      AND (steam_owner_account_id = ? OR steam_owner_account_id IS NULL);
                    """,
                    parameters: [.real(ts), .text(devID), .text(trimmed)]
                )
            } else {
                try tx.execute(
                    """
                    DELETE FROM games
                    WHERE source = 'steam'
                      AND deleted_at IS NULL
                      AND is_favorite = 0
                      AND NOT EXISTS (SELECT 1 FROM game_installations gi WHERE gi.game_id = games.id)
                      AND NOT EXISTS (SELECT 1 FROM play_sessions ps WHERE ps.game_id = games.id AND ps.deleted_at IS NULL)
                      AND NOT EXISTS (SELECT 1 FROM game_overrides go WHERE go.game_id = games.id AND go.deleted_at IS NULL)
                      AND NOT EXISTS (SELECT 1 FROM game_artwork ga WHERE ga.game_id = games.id AND ga.is_user_override = 1)
                      AND NOT EXISTS (SELECT 1 FROM save_snapshots ss WHERE ss.game_id = games.id AND ss.deleted_at IS NULL);
                    """
                )
                try tx.execute(
                    """
                    UPDATE games
                    SET steam_playtime_seconds = NULL,
                        steam_last_played_at = NULL,
                        steam_owner_account_id = NULL,
                        steam_playtime_synced_at = NULL,
                        updated_at = ?, revision = revision + 1, device_id = ?
                    WHERE source = 'steam';
                    """,
                    parameters: [.real(ts), .text(devID)]
                )
            }
        }
    }

    public func updateSupportedBuilds(gameID: String, builds: [BuildVariant], now: Date = Date()) async throws {
        let json = Self.encodeJSON(builds.map(\.rawValue))
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            try tx.execute(
                """
                UPDATE games
                SET supported_builds_json = ?, updated_at = ?, revision = revision + 1, device_id = ?
                WHERE id = ?;
                """,
                parameters: [.text(json), .real(ts), .text(devID), .text(gameID)]
            )
            // Keep uninstalled Steam game platform classification accurate when macOS support is discovered.
            if builds.contains(.macOS) {
                try tx.execute(
                    """
                    UPDATE games
                    SET platform_system = 'macos', updated_at = ?, revision = revision + 1, device_id = ?
                    WHERE id = ? AND source = 'steam'
                      AND NOT EXISTS (SELECT 1 FROM game_installations WHERE game_id = ? AND build_variant = 'windows');
                    """,
                    parameters: [.real(ts), .text(devID), .text(gameID), .text(gameID)]
                )
            }
        }
    }

    public func upsertManagedInstallation(_ installation: GameInstallation) async throws {
        let ts = Date().timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            try tx.execute(
                """
                INSERT INTO game_installations (
                    id, game_id, build_variant, install_owner, install_path, executable_path,
                    installed_build_id, update_required, wine_prefix_path, custom_executable_path,
                    rom_hash, provisional_key, last_verified_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(game_id, build_variant, install_owner) WHERE build_variant != 'rom' DO UPDATE SET
                    install_path = excluded.install_path,
                    executable_path = COALESCE(excluded.executable_path, game_installations.executable_path),
                    installed_build_id = excluded.installed_build_id,
                    update_required = excluded.update_required,
                    last_verified_at = excluded.last_verified_at;
                """,
                parameters: [
                    .text(installation.id),
                    .text(installation.gameID),
                    .text(installation.buildVariant.rawValue),
                    .text(installation.installOwner.rawValue),
                    .text(installation.installPath),
                    installation.executablePath.map(SQLiteValue.text) ?? .null,
                    installation.installedBuildID.map(SQLiteValue.text) ?? .null,
                    .integer(installation.updateRequired ? 1 : 0),
                    installation.winePrefixPath.map(SQLiteValue.text) ?? .null,
                    installation.customExecutablePath.map(SQLiteValue.text) ?? .null,
                    installation.romHash.map(SQLiteValue.text) ?? .null,
                    installation.provisionalKey.map(SQLiteValue.text) ?? .null,
                    installation.lastVerifiedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
                ]
            )
            if installation.buildVariant == .macOS || installation.buildVariant == .windows {
                try Self.syncSteamPlatformIfRemaining(gameID: installation.gameID, timestamp: ts, deviceID: devID, tx: tx)
            }
        }
    }

    // MARK: - Library Folders

    public func fetchLibraryFolders() async throws -> [LibraryFolder] {
        let rows = try await database.query("SELECT * FROM library_folders ORDER BY created_at ASC;")
        return rows.compactMap { row in
            guard
                let id = row.string("id"),
                let path = row.string("path"),
                let kindRaw = row.string("kind"),
                let kind = LibraryFolderKind(rawValue: kindRaw),
                let createdAt = row.double("created_at")
            else { return nil }
            let hint = row.string("system_hint").flatMap(PlatformSystem.init(rawValue:))
            return LibraryFolder(
                id: id,
                path: path,
                kind: kind,
                systemHint: hint,
                createdAt: Date(timeIntervalSince1970: createdAt)
            )
        }
    }

    public func addLibraryFolder(_ folder: LibraryFolder) async throws {
        try await database.execute(
            """
            INSERT INTO library_folders (id, path, kind, system_hint, created_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(path) DO UPDATE SET
                kind = excluded.kind,
                system_hint = excluded.system_hint;
            """,
            parameters: [
                .text(folder.id),
                .text(folder.path),
                .text(folder.kind.rawValue),
                folder.systemHint.map { .text($0.rawValue) } ?? .null,
                .real(folder.createdAt.timeIntervalSince1970),
            ]
        )
    }

    /// Removes a library folder and retires `game_installations` under that folder while preserving `games`
    /// history, durable `rom_aliases`, and any installations still covered by remaining configured or
    /// auto-detected library roots (`protectedRoots`).
    public func removeLibraryFolder(
        id: String,
        protectedRoots: [String] = [],
        now: Date = Date()
    ) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            let rows = try tx.query("SELECT path, kind FROM library_folders WHERE id = ?;", parameters: [.text(id)])
            try tx.execute("DELETE FROM library_folders WHERE id = ?;", parameters: [.text(id)])

            guard let row = rows.first,
                  let path = row.string("path"),
                  let kindRaw = row.string("kind"),
                  let kind = LibraryFolderKind(rawValue: kindRaw)
            else { return }

            func expandedRoots(for folderPath: String, kind: LibraryFolderKind) -> [String] {
                if kind == .steam {
                    return SteamLibraryScanner.normalizedSteamCommonPaths(for: folderPath)
                }
                let rootURL = URL(fileURLWithPath: folderPath, isDirectory: true)
                let standardizedRoot = rootURL.standardizedFileURL.path
                let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
                var list = [standardizedRoot]
                if resolvedRoot != standardizedRoot {
                    list.append(resolvedRoot)
                }
                return list
            }

            let removedRoots = expandedRoots(for: path, kind: kind)

            // Collect all remaining configured folders of the same kind + caller-supplied auto-detected roots
            // so removing an overlapping folder NEVER deletes valid installations still covered elsewhere!
            let remainingRows = try tx.query(
                "SELECT path FROM library_folders WHERE kind = ?;",
                parameters: [.text(kind.rawValue)]
            )
            var coveredRoots: Set<String> = []
            for p in protectedRoots {
                for expanded in expandedRoots(for: p, kind: kind) {
                    coveredRoots.insert(expanded)
                }
            }
            for rem in remainingRows {
                guard let remPath = rem.string("path") else { continue }
                for r in expandedRoots(for: remPath, kind: kind) {
                    coveredRoots.insert(r)
                }
            }

            let scopeSource: GameSource
            let scopeOwner: InstallOwner
            switch kind {
            case .steam:
                scopeSource = .steam
                scopeOwner = .steam
            case .roms:
                scopeSource = .rom
                scopeOwner = .user
            case .standaloneApps:
                scopeSource = .standalone
                scopeOwner = .user
            }

            let scopes = removedRoots.map {
                ScannedRootScope(
                    source: scopeSource,
                    installOwner: scopeOwner,
                    rootPath: $0,
                    excludedSubtrees: coveredRoots
                )
            }
            let prunedGameIDs = try Self.pruneUnseenInstallations(scannedScopes: scopes, seenInstallationIDs: [], tx: tx)
            for gameID in prunedGameIDs {
                try Self.syncSteamPlatformIfRemaining(gameID: gameID, timestamp: ts, deviceID: devID, tx: tx)
            }
        }
    }

    // MARK: - Internal Reconciliation Helpers

    private static func resolveExistingGameRow(
        for item: DiscoveredGameItem,
        isProvisionalROM: Bool,
        tx: TransactionConnection
    ) throws -> SQLiteRow? {
        let byKey = try tx.query(
            "SELECT id, title, platform_system, supported_builds_json, deleted_at FROM games WHERE canonical_key = ?;",
            parameters: [.text(item.canonicalKey)]
        )
        if let row = byKey.first {
            return row
        }

        // For promoted ROMs whose `canonical_key` changed to `rom:<system>:<hash>`, check durable
        // `rom_aliases` first (survives folder removal/pruning!) and then active `game_installations`.
        if isProvisionalROM {
            let byAlias = try tx.query(
                """
                SELECT g.id, g.title, g.platform_system, g.supported_builds_json, g.deleted_at
                FROM rom_aliases ra
                JOIN games g ON g.id = ra.game_id
                WHERE ra.provisional_key = ? OR ra.install_path = ?
                LIMIT 1;
                """,
                parameters: [.text(item.canonicalKey), .text(item.installPath)]
            )
            if let row = byAlias.first {
                return row
            }

            let byInstall = try tx.query(
                """
                SELECT g.id, g.title, g.platform_system, g.supported_builds_json, g.deleted_at
                FROM game_installations gi
                JOIN games g ON g.id = gi.game_id
                WHERE gi.build_variant = 'rom'
                  AND (gi.install_path = ? OR gi.provisional_key = ?)
                LIMIT 1;
                """,
                parameters: [.text(item.installPath), .text(item.canonicalKey)]
            )
            if let row = byInstall.first {
                return row
            }
        }
        return nil
    }

    private static func upsertInstallation(
        gameID: String,
        item: DiscoveredGameItem,
        provisionalKey: String?,
        verifiedAt: Double,
        tx: TransactionConnection
    ) throws -> String {
        // When build classification is unresolved (e.g. Steam mid-update, incomplete second library, or
        // transiently unreadable dir):
        // - If an existing installation lives at the SAME path, update only its build/update flags.
        // - If an existing installation lives at a DIFFERENT path, preserve it completely untouched
        //   (do NOT copy another library's installed_build_id or update_required onto it!).
        if !item.isBuildResolved, item.buildVariant != .rom {
            if let preservedAtPath = try tx.query(
                """
                SELECT id FROM game_installations
                WHERE game_id = ? AND install_owner = ? AND install_path = ?
                LIMIT 1;
                """,
                parameters: [.text(gameID), .text(item.installOwner.rawValue), .text(item.installPath)]
            ).first, let preservedID = preservedAtPath.string("id") {
                try tx.execute(
                    """
                    UPDATE game_installations
                    SET installed_build_id = COALESCE(?, installed_build_id),
                        update_required = ?,
                        last_verified_at = ?
                    WHERE id = ?;
                    """,
                    parameters: [
                        item.installedBuildID.map(SQLiteValue.text) ?? .null,
                        .integer(item.updateRequired ? 1 : 0),
                        .real(verifiedAt),
                        .text(preservedID),
                    ]
                )
                return preservedID
            }

            if let preservedOtherPath = try tx.query(
                """
                SELECT id FROM game_installations
                WHERE game_id = ? AND install_owner = ?
                ORDER BY last_verified_at DESC
                LIMIT 1;
                """,
                parameters: [.text(gameID), .text(item.installOwner.rawValue)]
            ).first, let preservedID = preservedOtherPath.string("id") {
                return preservedID
            }
        }

        let existing: SQLiteRow?
        if item.buildVariant == .rom {
            existing = try tx.query(
                """
                SELECT id FROM game_installations
                WHERE game_id = ? AND build_variant = 'rom' AND install_owner = ? AND install_path = ?
                LIMIT 1;
                """,
                parameters: [.text(gameID), .text(item.installOwner.rawValue), .text(item.installPath)]
            ).first
        } else {
            existing = try tx.query(
                """
                SELECT id FROM game_installations
                WHERE game_id = ? AND build_variant = ? AND install_owner = ?
                LIMIT 1;
                """,
                parameters: [.text(gameID), .text(item.buildVariant.rawValue), .text(item.installOwner.rawValue)]
            ).first
        }

        if let existing, let existingID = existing.string("id") {
            try tx.execute(
                """
                UPDATE game_installations
                SET install_path = ?,
                    executable_path = ?,
                    installed_build_id = ?,
                    update_required = ?,
                    rom_hash = COALESCE(?, rom_hash),
                    provisional_key = COALESCE(?, provisional_key),
                    last_verified_at = ?
                WHERE id = ?;
                """,
                parameters: [
                    .text(item.installPath),
                    item.executablePath.map(SQLiteValue.text) ?? .null,
                    item.installedBuildID.map(SQLiteValue.text) ?? .null,
                    .integer(item.updateRequired ? 1 : 0),
                    item.romHash.map(SQLiteValue.text) ?? .null,
                    provisionalKey.map(SQLiteValue.text) ?? .null,
                    .real(verifiedAt),
                    .text(existingID),
                ]
            )
            return existingID
        } else {
            let newID = UUID().uuidString.lowercased()
            try tx.execute(
                """
                INSERT INTO game_installations (
                    id, game_id, build_variant, install_owner, install_path,
                    executable_path, installed_build_id, update_required,
                    wine_prefix_path, custom_executable_path, rom_hash, provisional_key, last_verified_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?);
                """,
                parameters: [
                    .text(newID),
                    .text(gameID),
                    .text(item.buildVariant.rawValue),
                    .text(item.installOwner.rawValue),
                    .text(item.installPath),
                    item.executablePath.map(SQLiteValue.text) ?? .null,
                    item.installedBuildID.map(SQLiteValue.text) ?? .null,
                    .integer(item.updateRequired ? 1 : 0),
                    item.romHash.map(SQLiteValue.text) ?? .null,
                    provisionalKey.map(SQLiteValue.text) ?? .null,
                    .real(verifiedAt),
                ]
            )
            return newID
        }
    }

    private static func pruneUnseenInstallations(
        scannedScopes: [ScannedRootScope],
        seenInstallationIDs: Set<String>,
        tx: TransactionConnection
    ) throws -> Set<String> {
        let rows = try tx.query(
            """
            SELECT gi.id, gi.game_id, gi.install_owner, gi.install_path, g.source, g.steam_app_id
            FROM game_installations gi
            JOIN games g ON g.id = gi.game_id;
            """
        )

        var prunedGameIDs: Set<String> = []
        for row in rows {
            guard let instID = row.string("id"),
                  !seenInstallationIDs.contains(instID),
                  let gameID = row.string("game_id"),
                  let ownerRaw = row.string("install_owner"),
                  let owner = InstallOwner(rawValue: ownerRaw),
                  let sourceRaw = row.string("source"),
                  let source = GameSource(rawValue: sourceRaw),
                  let installPath = row.string("install_path")
            else { continue }

            let steamAppID = row.int("steam_app_id")
            let normalizedInstall = URL(fileURLWithPath: installPath).standardizedFileURL.path

            let inScannedScope = scannedScopes.contains { scope in
                guard scope.source == source && scope.installOwner == owner else { return false }
                let root = scope.rootPath
                guard normalizedInstall == root || normalizedInstall.hasPrefix(root + "/") else {
                    return false
                }
                // Never prune installations inside a subtree that failed directory enumeration.
                for excluded in scope.excludedSubtrees {
                    if normalizedInstall == excluded || normalizedInstall.hasPrefix(excluded + "/") {
                        return false
                    }
                }
                // Never prune a Steam installation whose manifest file existed but failed to read/parse.
                if let steamAppID, scope.excludedSteamAppIDs.contains(steamAppID) {
                    return false
                }
                return true
            }

            if inScannedScope {
                try tx.execute("DELETE FROM game_installations WHERE id = ?;", parameters: [.text(instID)])
                prunedGameIDs.insert(gameID)
            }
        }
        return prunedGameIDs
    }

    private static func syncSteamPlatformIfRemaining(
        gameID: String,
        timestamp: Double,
        deviceID: String,
        tx: TransactionConnection
    ) throws {
        guard let gameRow = try tx.query(
            "SELECT source, platform_system, deleted_at FROM games WHERE id = ?;",
            parameters: [.text(gameID)]
        ).first,
            gameRow.double("deleted_at") == nil,
            gameRow.string("source") == GameSource.steam.rawValue
        else { return }

        let installRows = try tx.query(
            "SELECT DISTINCT build_variant FROM game_installations WHERE game_id = ?;",
            parameters: [.text(gameID)]
        )
        let activeVariants = installRows.compactMap { $0.string("build_variant").flatMap(BuildVariant.init(rawValue:)) }
        guard !activeVariants.isEmpty else { return }

        let desiredSystem: PlatformSystem = activeVariants.contains(.macOS) ? .macOS : .windows
        if gameRow.string("platform_system") != desiredSystem.rawValue {
            try tx.execute(
                """
                UPDATE games
                SET platform_system = ?, updated_at = ?, revision = revision + 1, device_id = ?
                WHERE id = ?;
                """,
                parameters: [.text(desiredSystem.rawValue), .real(timestamp), .text(deviceID), .text(gameID)]
            )
        }
    }

    // MARK: - Row Parsing

    private static func parseGame(_ row: SQLiteRow) -> GameRecord? {
        guard
            let id = row.string("id"),
            let syncID = row.string("sync_id"),
            let canonicalKey = row.string("canonical_key"),
            let title = row.string("title"),
            let sourceRaw = row.string("source"),
            let source = GameSource(rawValue: sourceRaw),
            let systemRaw = row.string("platform_system"),
            let system = PlatformSystem(rawValue: systemRaw),
            let updatedAt = row.double("updated_at"),
            let deviceID = row.string("device_id")
        else { return nil }

        return GameRecord(
            id: id,
            syncID: syncID,
            canonicalKey: canonicalKey,
            title: title,
            source: source,
            platformSystem: system,
            steamAppID: row.int("steam_app_id"),
            supportedBuilds: decodeBuilds(row.string("supported_builds_json")),
            isFavorite: row.bool("is_favorite"),
            preferredBuild: row.string("preferred_build").flatMap(PreferredBuild.init(rawValue:)) ?? .auto,
            steamPlaytimeSeconds: row.int("steam_playtime_seconds"),
            steamLastPlayedAt: row.double("steam_last_played_at").map { Date(timeIntervalSince1970: $0) },
            steamOwnerAccountID: row.string("steam_owner_account_id"),
            steamPlaytimeSyncedAt: row.double("steam_playtime_synced_at").map { Date(timeIntervalSince1970: $0) },
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            deletedAt: row.double("deleted_at").map { Date(timeIntervalSince1970: $0) },
            revision: row.int("revision") ?? 1,
            deviceID: deviceID
        )
    }

    private static func parseInstallation(_ row: SQLiteRow) -> GameInstallation? {
        guard
            let id = row.string("id"),
            let gameID = row.string("game_id"),
            let variantRaw = row.string("build_variant"),
            let variant = BuildVariant(rawValue: variantRaw),
            let ownerRaw = row.string("install_owner"),
            let owner = InstallOwner(rawValue: ownerRaw),
            let installPath = row.string("install_path")
        else { return nil }

        return GameInstallation(
            id: id,
            gameID: gameID,
            buildVariant: variant,
            installOwner: owner,
            installPath: installPath,
            executablePath: row.string("executable_path"),
            installedBuildID: row.string("installed_build_id"),
            updateRequired: row.bool("update_required"),
            winePrefixPath: row.string("wine_prefix_path"),
            customExecutablePath: row.string("custom_executable_path"),
            romHash: row.string("rom_hash"),
            provisionalKey: row.string("provisional_key"),
            lastVerifiedAt: row.double("last_verified_at").map { Date(timeIntervalSince1970: $0) }
        )
    }

    private static func parseOverride(_ row: SQLiteRow) -> GameOverride? {
        guard
            let id = row.string("id"),
            let syncID = row.string("sync_id"),
            let gameID = row.string("game_id"),
            let updatedAt = row.double("updated_at"),
            let deviceID = row.string("device_id")
        else { return nil }

        return GameOverride(
            id: id,
            syncID: syncID,
            gameID: gameID,
            preferredBuild: row.string("preferred_build").flatMap(PreferredBuild.init(rawValue:)),
            runnerID: row.string("runner_id").flatMap(RunnerID.init(rawValue:)),
            displayPolicy: row.string("display_policy").flatMap(DisplayPolicy.init(rawValue:)),
            launchArgs: decodeJSON([String].self, from: row.string("launch_args_json")) ?? [],
            envVars: decodeJSON([String: String].self, from: row.string("env_vars_json")) ?? [:],
            customSavePaths: decodeJSON([String].self, from: row.string("custom_save_paths_json")) ?? [],
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            deletedAt: row.double("deleted_at").map { Date(timeIntervalSince1970: $0) },
            revision: row.int("revision") ?? 1,
            deviceID: deviceID
        )
    }

    private static func parseArtwork(_ row: SQLiteRow) -> GameArtworkRecord? {
        guard
            let id = row.string("id"),
            let gameID = row.string("game_id"),
            let slotRaw = row.string("slot"),
            let slot = ArtworkSlot(rawValue: slotRaw),
            let providerID = row.string("provider_id"),
            let updatedAt = row.double("updated_at")
        else { return nil }

        return GameArtworkRecord(
            id: id,
            gameID: gameID,
            slot: slot,
            providerID: providerID,
            sourceURL: row.string("source_url"),
            localCachePath: row.string("local_cache_path"),
            isUserOverride: row.bool("is_user_override"),
            width: row.int("width"),
            height: row.int("height"),
            updatedAt: Date(timeIntervalSince1970: updatedAt)
        )
    }

    // MARK: - Unified Achievements & Save Vault Persistence

    public func upsertAchievements(_ records: [AchievementRecord], now: Date = Date()) async throws {
        guard !records.isEmpty else { return }
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.inTransaction { tx in
            for rec in records {
                let existing = try tx.query(
                    """
                    SELECT id, title, description, icon_url, points, unlocked_at, hardcore_unlocked_at, deleted_at
                    FROM achievements
                    WHERE game_id = ? AND provider = ? AND account_id = ? AND external_id = ?;
                    """,
                    parameters: [
                        .text(rec.gameID),
                        .text(rec.provider.rawValue),
                        .text(rec.accountID),
                        .text(rec.externalID),
                    ]
                ).first

                if let existing, let existingID = existing.string("id") {
                    let prevUnlocked = existing.double("unlocked_at")
                    let prevHardcore = existing.double("hardcore_unlocked_at")
                    func mergeTimestamp(previous: Double?, incoming: Double?) -> Double? {
                        guard let incoming else { return previous }
                        // Never overwrite an accurate prior earn timestamp (> 1000) with a token-only sentinel (<= 1000).
                        if let previous, previous > 1000, incoming <= 1000 {
                            return previous
                        }
                        return incoming
                    }
                    let newUnlocked = mergeTimestamp(previous: prevUnlocked, incoming: rec.unlockedAt?.timeIntervalSince1970)
                    let newHardcore = mergeTimestamp(previous: prevHardcore, incoming: rec.hardcoreUnlockedAt?.timeIntervalSince1970)
                    let changed = existing.string("title") != rec.title
                        || existing.string("description") != rec.description
                        || existing.string("icon_url") != rec.iconURL
                        || (existing.int("points") ?? 0) != rec.points
                        || prevUnlocked != newUnlocked
                        || prevHardcore != newHardcore
                        || existing.double("deleted_at") != nil
                    if changed {
                        try tx.execute(
                            """
                            UPDATE achievements
                            SET title = ?, description = ?, icon_url = ?, points = ?,
                                unlocked_at = ?, hardcore_unlocked_at = ?,
                                updated_at = ?, deleted_at = NULL, revision = revision + 1, device_id = ?
                            WHERE id = ?;
                            """,
                            parameters: [
                                .text(rec.title),
                                rec.description.map(SQLiteValue.text) ?? .null,
                                rec.iconURL.map(SQLiteValue.text) ?? .null,
                                .integer(Int64(rec.points)),
                                newUnlocked.map(SQLiteValue.real) ?? .null,
                                newHardcore.map(SQLiteValue.real) ?? .null,
                                .real(ts),
                                .text(devID),
                                .text(existingID),
                            ]
                        )
                    }
                } else {
                    try tx.execute(
                        """
                        INSERT INTO achievements (
                            id, sync_id, game_id, provider, account_id, external_id,
                            title, description, icon_url, points,
                            unlocked_at, hardcore_unlocked_at,
                            updated_at, deleted_at, revision, device_id
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, 1, ?);
                        """,
                        parameters: [
                            .text(rec.id),
                            .text(rec.syncID),
                            .text(rec.gameID),
                            .text(rec.provider.rawValue),
                            .text(rec.accountID),
                            .text(rec.externalID),
                            .text(rec.title),
                            rec.description.map(SQLiteValue.text) ?? .null,
                            rec.iconURL.map(SQLiteValue.text) ?? .null,
                            .integer(Int64(rec.points)),
                            rec.unlockedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
                            rec.hardcoreUnlockedAt.map { .real($0.timeIntervalSince1970) } ?? .null,
                            .real(ts),
                            .text(devID),
                        ]
                    )
                }
            }
        }
    }

    public func fetchAchievements(gameID: String? = nil) async throws -> [AchievementRecord] {
        let rows: [SQLiteRow]
        if let gameID {
            rows = try await database.query(
                """
                SELECT * FROM achievements
                WHERE game_id = ? AND deleted_at IS NULL
                ORDER BY COALESCE(hardcore_unlocked_at, unlocked_at, 0) DESC, title ASC;
                """,
                parameters: [.text(gameID)]
            )
        } else {
            rows = try await database.query(
                """
                SELECT * FROM achievements
                WHERE deleted_at IS NULL
                ORDER BY COALESCE(hardcore_unlocked_at, unlocked_at, 0) DESC, title ASC;
                """
            )
        }
        return rows.compactMap(Self.parseAchievement)
    }

    private static func buildAccountScopeClause(
        alias: String,
        steamAccountID: String?,
        raAccountID: String?
    ) -> (clause: String, params: [SQLiteValue]) {
        let trimmedSteam = steamAccountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRA = raAccountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSteam = (trimmedSteam?.isEmpty == false)
        let hasRA = (trimmedRA?.isEmpty == false)
        guard hasSteam || hasRA else {
            // Fail closed: when no provider account is active/connected, never expose historical accounts' data.
            return (" AND 1 = 0", [])
        }
        var parts: [String] = []
        var params: [SQLiteValue] = []
        if let s = trimmedSteam, !s.isEmpty {
            parts.append("(\(alias)provider = 'steam' AND \(alias)account_id = ?)")
            params.append(.text(s))
        }
        if let r = trimmedRA, !r.isEmpty {
            parts.append("(\(alias)provider = 'retroachievements' AND \(alias)account_id = ?)")
            params.append(.text(r))
        }
        return (" AND (" + parts.joined(separator: " OR ") + ")", params)
    }

    public func fetchAchievements(
        forGameID gameID: String,
        steamAccountID: String? = nil,
        raAccountID: String? = nil
    ) async throws -> [AchievementRecord] {
        let scope = Self.buildAccountScopeClause(alias: "", steamAccountID: steamAccountID, raAccountID: raAccountID)
        let rows = try await database.query(
            """
            SELECT *
            FROM achievements
            WHERE game_id = ? AND deleted_at IS NULL\(scope.clause)
            ORDER BY
                CASE WHEN hardcore_unlocked_at IS NOT NULL THEN 0 WHEN unlocked_at IS NOT NULL THEN 1 ELSE 2 END ASC,
                MAX(COALESCE(hardcore_unlocked_at, 0), COALESCE(unlocked_at, 0)) DESC,
                title ASC;
            """,
            parameters: [.text(gameID)] + scope.params
        )
        return rows.compactMap(Self.parseAchievement)
    }

    public func fetchUnifiedAchievementFeed(
        limit: Int = 500,
        steamAccountID: String? = nil,
        raAccountID: String? = nil
    ) async throws -> [UnifiedAchievementFeedItem] {
        let scope = Self.buildAccountScopeClause(alias: "a.", steamAccountID: steamAccountID, raAccountID: raAccountID)
        let rows = try await database.query(
            """
            SELECT a.*, g.title AS game_title, g.platform_system AS game_platform
            FROM achievements a
            JOIN games g ON g.id = a.game_id
            WHERE a.deleted_at IS NULL AND g.deleted_at IS NULL\(scope.clause)
            ORDER BY MAX(COALESCE(a.hardcore_unlocked_at, 0), COALESCE(a.unlocked_at, 0)) DESC, g.title ASC, a.title ASC
            LIMIT ?;
            """,
            parameters: scope.params + [.integer(Int64(max(1, limit)))]
        )
        return rows.compactMap { row in
            guard let ach = Self.parseAchievement(row),
                  let gameTitle = row.string("game_title"),
                  let platRaw = row.string("game_platform"),
                  let platform = PlatformSystem(rawValue: platRaw)
            else { return nil }
            return UnifiedAchievementFeedItem(achievement: ach, gameTitle: gameTitle, platformSystem: platform)
        }
    }

    public func fetchAchievementKPIs(
        steamAccountID: String? = nil,
        raAccountID: String? = nil
    ) async throws -> AchievementKPIs {
        let scope = Self.buildAccountScopeClause(alias: "a.", steamAccountID: steamAccountID, raAccountID: raAccountID)
        let rows = try await database.query(
            """
            SELECT COUNT(*) AS total_count,
                   SUM(CASE WHEN a.unlocked_at IS NOT NULL OR a.hardcore_unlocked_at IS NOT NULL THEN 1 ELSE 0 END) AS unlocked_count,
                   SUM(CASE WHEN a.hardcore_unlocked_at IS NOT NULL THEN 1 ELSE 0 END) AS hardcore_count,
                   SUM(CASE WHEN a.unlocked_at IS NOT NULL OR a.hardcore_unlocked_at IS NOT NULL THEN a.points ELSE 0 END) AS earned_points
            FROM achievements a
            JOIN games g ON g.id = a.game_id
            WHERE a.deleted_at IS NULL AND g.deleted_at IS NULL\(scope.clause);
            """,
            parameters: scope.params
        )
        guard let row = rows.first else { return AchievementKPIs() }
        return AchievementKPIs(
            totalTracked: row.int("total_count") ?? 0,
            unlockedCount: row.int("unlocked_count") ?? 0,
            hardcoreCount: row.int("hardcore_count") ?? 0,
            earnedPoints: row.int("earned_points") ?? 0
        )
    }

    public func fetchAchievementSummariesByGameID(
        steamAccountID: String? = nil,
        raAccountID: String? = nil
    ) async throws -> [String: AchievementSummary] {
        let scope = Self.buildAccountScopeClause(alias: "", steamAccountID: steamAccountID, raAccountID: raAccountID)
        let rows = try await database.query(
            """
            SELECT game_id,
                   COUNT(*) AS total_count,
                   SUM(CASE WHEN unlocked_at IS NOT NULL OR hardcore_unlocked_at IS NOT NULL THEN 1 ELSE 0 END) AS unlocked_count,
                   SUM(CASE WHEN hardcore_unlocked_at IS NOT NULL THEN 1 ELSE 0 END) AS hardcore_count,
                   SUM(CASE WHEN unlocked_at IS NOT NULL OR hardcore_unlocked_at IS NOT NULL THEN points ELSE 0 END) AS earned_points,
                   SUM(points) AS total_points
            FROM achievements
            WHERE deleted_at IS NULL\(scope.clause)
            GROUP BY game_id;
            """,
            parameters: scope.params
        )
        var out: [String: AchievementSummary] = [:]
        for row in rows {
            guard let gameID = row.string("game_id") else { continue }
            out[gameID] = AchievementSummary(
                unlockedCount: row.int("unlocked_count") ?? 0,
                hardcoreCount: row.int("hardcore_count") ?? 0,
                totalCount: row.int("total_count") ?? 0,
                earnedPoints: row.int("earned_points") ?? 0,
                totalPoints: row.int("total_points") ?? 0
            )
        }
        return out
    }

    /// Idempotently inserts a Save Vault snapshot row (`INSERT OR IGNORE` on primary key `id` so
    /// retrying `promotingPreRestore` recovery on startup never duplicates rows).
    public func insertSaveSnapshot(_ snapshot: SaveSnapshotRecord) async throws {
        try await database.inTransaction { tx in
            try tx.execute(
                """
                INSERT OR IGNORE INTO save_snapshots (
                    id, sync_id, game_id, device_id, created_at, trigger,
                    content_hash, file_count, total_bytes, manifest_json,
                    note, updated_at, deleted_at, revision
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?);
                """,
                parameters: [
                    .text(snapshot.id),
                    .text(snapshot.syncID),
                    .text(snapshot.gameID),
                    .text(snapshot.deviceID),
                    .real(snapshot.createdAt.timeIntervalSince1970),
                    .text(snapshot.trigger.rawValue),
                    .text(snapshot.contentHash),
                    .integer(Int64(snapshot.fileCount)),
                    .integer(snapshot.totalBytes),
                    .text(snapshot.manifestJSON),
                    snapshot.note.map(SQLiteValue.text) ?? .null,
                    .real(snapshot.updatedAt.timeIntervalSince1970),
                    .integer(Int64(snapshot.revision)),
                ]
            )
        }
    }

    public func fetchSaveSnapshots(gameID: String? = nil) async throws -> [SaveSnapshotRecord] {
        let rows: [SQLiteRow]
        if let gameID {
            rows = try await database.query(
                """
                SELECT * FROM save_snapshots
                WHERE game_id = ? AND deleted_at IS NULL
                ORDER BY created_at DESC, rowid DESC;
                """,
                parameters: [.text(gameID)]
            )
        } else {
            rows = try await database.query(
                """
                SELECT * FROM save_snapshots
                WHERE deleted_at IS NULL
                ORDER BY created_at DESC, rowid DESC;
                """
            )
        }
        return rows.compactMap(Self.parseSaveSnapshot)
    }

    public func fetchLatestSaveSnapshot(gameID: String) async throws -> SaveSnapshotRecord? {
        let rows = try await database.query(
            """
            SELECT * FROM save_snapshots
            WHERE game_id = ? AND deleted_at IS NULL
            ORDER BY created_at DESC, rowid DESC
            LIMIT 1;
            """,
            parameters: [.text(gameID)]
        )
        return rows.first.flatMap(Self.parseSaveSnapshot)
    }

    public func fetchSaveSnapshotCountsByGameID() async throws -> [String: SaveSnapshotCountSummary] {
        let rows = try await database.query(
            """
            SELECT game_id, COUNT(*) AS cnt, MAX(created_at) AS latest_at
            FROM save_snapshots
            WHERE deleted_at IS NULL
            GROUP BY game_id;
            """
        )
        var out: [String: SaveSnapshotCountSummary] = [:]
        for row in rows {
            guard let gameID = row.string("game_id") else { continue }
            out[gameID] = SaveSnapshotCountSummary(
                count: row.int("cnt") ?? 0,
                latestAt: row.double("latest_at").map { Date(timeIntervalSince1970: $0) }
            )
        }
        return out
    }

    public func updateSyncState(providerID: String, cursor: String? = nil, syncedAt: Date = Date()) async throws {
        try await database.inTransaction { tx in
            try tx.execute(
                """
                INSERT INTO sync_state (provider_id, last_cursor, last_synced_at)
                VALUES (?, ?, ?)
                ON CONFLICT(provider_id) DO UPDATE SET
                    last_cursor = excluded.last_cursor,
                    last_synced_at = excluded.last_synced_at;
                """,
                parameters: [
                    .text(providerID),
                    cursor.map(SQLiteValue.text) ?? .null,
                    .real(syncedAt.timeIntervalSince1970),
                ]
            )
        }
    }

    public func fetchLastSyncedAt(providerID: String) async throws -> Date? {
        let rows = try await database.query(
            "SELECT last_synced_at FROM sync_state WHERE provider_id = ?;",
            parameters: [.text(providerID)]
        )
        return rows.first?.double("last_synced_at").map { Date(timeIntervalSince1970: $0) }
    }

    private static func parseAchievement(_ row: SQLiteRow) -> AchievementRecord? {
        guard
            let id = row.string("id"),
            let syncID = row.string("sync_id"),
            let gameID = row.string("game_id"),
            let providerRaw = row.string("provider"),
            let provider = AchievementProvider(rawValue: providerRaw),
            let accountID = row.string("account_id"),
            let externalID = row.string("external_id"),
            let title = row.string("title"),
            let updatedAt = row.double("updated_at"),
            let deviceID = row.string("device_id")
        else { return nil }

        return AchievementRecord(
            id: id,
            syncID: syncID,
            gameID: gameID,
            provider: provider,
            accountID: accountID,
            externalID: externalID,
            title: title,
            description: row.string("description"),
            iconURL: row.string("icon_url"),
            points: row.int("points") ?? 0,
            unlockedAt: row.double("unlocked_at").map { Date(timeIntervalSince1970: $0) },
            hardcoreUnlockedAt: row.double("hardcore_unlocked_at").map { Date(timeIntervalSince1970: $0) },
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            deletedAt: row.double("deleted_at").map { Date(timeIntervalSince1970: $0) },
            revision: row.int("revision") ?? 1,
            deviceID: deviceID
        )
    }

    private static func parseSaveSnapshot(_ row: SQLiteRow) -> SaveSnapshotRecord? {
        guard
            let id = row.string("id"),
            let syncID = row.string("sync_id"),
            let gameID = row.string("game_id"),
            let deviceID = row.string("device_id"),
            let createdAt = row.double("created_at"),
            let triggerRaw = row.string("trigger"),
            let trigger = SaveSnapshotTrigger(rawValue: triggerRaw),
            let contentHash = row.string("content_hash"),
            let manifestJSON = row.string("manifest_json"),
            let updatedAt = row.double("updated_at")
        else { return nil }

        return SaveSnapshotRecord(
            id: id,
            syncID: syncID,
            gameID: gameID,
            deviceID: deviceID,
            createdAt: Date(timeIntervalSince1970: createdAt),
            trigger: trigger,
            contentHash: contentHash,
            fileCount: row.int("file_count") ?? 0,
            totalBytes: Int64(row.int("total_bytes") ?? 0),
            manifestJSON: manifestJSON,
            note: row.string("note"),
            updatedAt: Date(timeIntervalSince1970: updatedAt),
            deletedAt: row.double("deleted_at").map { Date(timeIntervalSince1970: $0) },
            revision: row.int("revision") ?? 1
        )
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String?) -> T? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func decodeBuilds(_ raw: String?) -> [BuildVariant] {
        decodeJSON([BuildVariant].self, from: raw) ?? []
    }
}

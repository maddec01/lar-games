import Foundation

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
        localArtworkHints: [ArtworkSlot: String] = [:]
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
    }
}

/// Identifies a root directory that was confirmed mounted and successfully enumerated during a scan.
/// Only installations under a successfully scanned scope are eligible for removal pruning.
public struct ScannedRootScope: Sendable, Equatable, Hashable {
    public let source: GameSource
    public let installOwner: InstallOwner
    public let rootPath: String

    public init(source: GameSource, installOwner: InstallOwner, rootPath: String) {
        self.source = source
        self.installOwner = installOwner
        self.rootPath = URL(fileURLWithPath: rootPath).standardizedFileURL.path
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
    /// - Preserves favorites, overrides, sessions, local custom paths, and user artwork overrides.
    /// - Only bumps synced `games` conflict metadata (`revision`, `updated_at`, `device_id`) when a synced field changes.
    /// - Respects tombstoned games (`deleted_at IS NOT NULL`) without silently reviving them.
    /// - Mount-safely prunes missing `game_installations` strictly under `scannedScopes` (never pruning unmounted drives),
    ///   while keeping `games` rows and user history intact.
    public func reconcileDiscoveredItems(
        _ items: [DiscoveredGameItem],
        scannedScopes: [ScannedRootScope] = [],
        now: Date = Date()
    ) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID

        try await database.inTransaction { tx in
            var seenInstallationIDs: Set<String> = []
            var touchedGameIDs: Set<String> = []

            for item in items {
                let isProvisionalROM = item.canonicalKey.hasPrefix("rom-provisional:")
                let existingRow = try Self.resolveExistingGameRow(for: item, isProvisionalROM: isProvisionalROM, tx: tx)

                let gameID: String
                if let existing = existingRow, let existingID = existing.string("id") {
                    gameID = existingID
                    touchedGameIDs.insert(gameID)

                    // Respect user-tombstoned games: do not revive or mutate synced metadata automatically.
                    let isTombstoned = existing.double("deleted_at") != nil
                    if !isTombstoned {
                        let existingTitle = existing.string("title") ?? ""
                        let existingSystem = existing.string("platform_system") ?? ""
                        var builds = Self.decodeBuilds(existing.string("supported_builds_json"))
                        if !builds.contains(item.buildVariant) {
                            builds.append(item.buildVariant)
                        }
                        let newBuildsJSON = Self.encodeJSON(builds)
                        let oldBuildsJSON = Self.encodeJSON(Self.decodeBuilds(existing.string("supported_builds_json")))

                        // Only update synced metadata if a synced field genuinely changed.
                        let desiredSystem = Self.reconciledPlatformSystem(
                            currentRaw: existingSystem,
                            source: item.source,
                            discoveredSystem: item.platformSystem,
                            supportedBuilds: builds
                        )
                        if existingTitle != item.title || existingSystem != desiredSystem.rawValue || oldBuildsJSON != newBuildsJSON {
                            try tx.execute(
                                """
                                UPDATE games
                                SET title = ?, platform_system = ?, supported_builds_json = ?,
                                    updated_at = ?, revision = revision + 1, device_id = ?
                                WHERE id = ?;
                                """,
                                parameters: [
                                    .text(item.title),
                                    .text(desiredSystem.rawValue),
                                    .text(newBuildsJSON),
                                    .real(ts),
                                    .text(devID),
                                    .text(gameID),
                                ]
                            )
                        }
                    }
                } else {
                    gameID = UUID().uuidString.lowercased()
                    touchedGameIDs.insert(gameID)
                    let syncID = SyncIDGenerator.uuidV5(for: item.canonicalKey)
                    let builds = [item.buildVariant]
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

                // Upsert installation preserving local-only wine_prefix_path & custom_executable_path
                let installationID = try Self.upsertInstallation(
                    gameID: gameID,
                    item: item,
                    provisionalKey: isProvisionalROM ? item.canonicalKey : nil,
                    verifiedAt: ts,
                    tx: tx
                )
                seenInstallationIDs.insert(installationID)

                // Upsert discovered local artwork references in `source_url` (`local_cache_path` stays NULL
                // until cached inside `ArtworkCache/` in PR 3), never overwriting user overrides.
                for (slot, sourcePath) in item.localArtworkHints {
                    try tx.execute(
                        """
                        INSERT INTO game_artwork (
                            id, game_id, slot, provider_id, source_url, local_cache_path,
                            is_user_override, width, height, updated_at
                        ) VALUES (?, ?, ?, 'local', ?, NULL, 0, NULL, NULL, ?)
                        ON CONFLICT(game_id, slot) DO UPDATE SET
                            provider_id = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.provider_id ELSE excluded.provider_id END,
                            source_url = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.source_url ELSE excluded.source_url END,
                            updated_at = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.updated_at ELSE excluded.updated_at END;
                        """,
                        parameters: [
                            .text(UUID().uuidString.lowercased()),
                            .text(gameID),
                            .text(slot.rawValue),
                            .text(sourcePath),
                            .real(ts),
                        ]
                    )
                }
            }

            // Mount-safe pruning: retire installations not seen during this scan strictly under roots
            // that were verified mounted and successfully enumerated. Keep `games` rows & history intact.
            if !scannedScopes.isEmpty {
                let prunedGameIDs = try Self.pruneUnseenInstallations(
                    scannedScopes: scannedScopes,
                    seenInstallationIDs: seenInstallationIDs,
                    tx: tx
                )
                touchedGameIDs.formUnion(prunedGameIDs)
            }

            // Refresh Steam `platform_system` & `supported_builds_json` when a Steam install switched builds
            // (e.g., Windows uninstalled and replaced by macOS native).
            for gameID in touchedGameIDs {
                try Self.syncGamePlatformWithRemainingInstallations(
                    gameID: gameID,
                    timestamp: ts,
                    deviceID: devID,
                    tx: tx
                )
            }
        }
    }

    /// Promotes a provisional ROM game (`rom-provisional:...`) to its content-hashed key (`rom:<system>:<hash>`),
    /// merging installations, favorites, sessions, overrides, achievements, snapshots, and user artwork cleanly
    /// if the hashed title already exists.
    public func promoteProvisionalROM(gameID: String, system: PlatformSystem, contentHash: String, now: Date = Date()) async throws -> String {
        let targetKey = "rom:\(system.rawValue):\(contentHash)"
        let targetSyncID = SyncIDGenerator.uuidV5(for: targetKey)
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID

        return try await database.inTransaction { tx in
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
                       ps.last_played_at AS derived_last_played_at
                FROM games g
                LEFT JOIN (
                    SELECT game_id,
                           SUM(duration_seconds) AS total_seconds,
                           MAX(COALESCE(ended_at, started_at)) AS last_played_at
                    FROM play_sessions
                    WHERE deleted_at IS NULL
                    GROUP BY game_id
                ) ps ON ps.game_id = g.id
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
                let lastPlayed = row.double("derived_last_played_at").map { Date(timeIntervalSince1970: $0) }
                return LibraryGame(
                    game: game,
                    installations: installsByGame[game.id] ?? [],
                    override: overridesByGame[game.id],
                    artwork: artworkByGame[game.id] ?? [:],
                    totalPlaytimeSeconds: playtime,
                    lastPlayedAt: lastPlayed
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
    /// in a single SQLite transaction.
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
                    WHERE id = ?;
                    """,
                    parameters: [
                        customExecutablePath.flatMap { $0.isEmpty ? nil : SQLiteValue.text($0) } ?? .null,
                        winePrefixPath.flatMap { $0.isEmpty ? nil : SQLiteValue.text($0) } ?? .null,
                        .text(installationID),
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
                    WHERE id = ?;
                    """,
                    parameters: [.text(installationID)]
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

    public func upsertArtwork(_ record: GameArtworkRecord) async throws {
        try await database.execute(
            """
            INSERT INTO game_artwork (
                id, game_id, slot, provider_id, source_url, local_cache_path,
                is_user_override, width, height, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(game_id, slot) DO UPDATE SET
                provider_id = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.provider_id ELSE game_artwork.provider_id END,
                source_url = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.source_url ELSE game_artwork.source_url END,
                local_cache_path = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.local_cache_path ELSE game_artwork.local_cache_path END,
                is_user_override = CASE WHEN excluded.is_user_override = 1 THEN 1 ELSE game_artwork.is_user_override END,
                width = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.width ELSE game_artwork.width END,
                height = CASE WHEN excluded.is_user_override = 1 OR game_artwork.is_user_override = 0 THEN excluded.height ELSE game_artwork.height END,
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
                .real(record.updatedAt.timeIntervalSince1970),
            ]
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

    /// Removes a library folder and retires `game_installations` under that folder while preserving `games` history.
    public func removeLibraryFolder(id: String) async throws {
        try await database.inTransaction { tx in
            let rows = try tx.query("SELECT path, kind FROM library_folders WHERE id = ?;", parameters: [.text(id)])
            try tx.execute("DELETE FROM library_folders WHERE id = ?;", parameters: [.text(id)])

            guard let row = rows.first,
                  let path = row.string("path"),
                  let kindRaw = row.string("kind"),
                  let kind = LibraryFolderKind(rawValue: kindRaw)
            else { return }

            let rootURL = URL(fileURLWithPath: path, isDirectory: true)
            let standardizedRoot = rootURL.standardizedFileURL.path
            let resolvedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
            var roots = [standardizedRoot]
            if resolvedRoot != standardizedRoot {
                roots.append(resolvedRoot)
            }
            if kind == .steam {
                for r in roots {
                    let common = URL(fileURLWithPath: r, isDirectory: true)
                        .appendingPathComponent("steamapps/common", isDirectory: true)
                        .standardizedFileURL.path
                    roots.append(common)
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

            let scopes = roots.map { ScannedRootScope(source: scopeSource, installOwner: scopeOwner, rootPath: $0) }
            _ = try Self.pruneUnseenInstallations(scannedScopes: scopes, seenInstallationIDs: [], tx: tx)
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

        // For promoted ROMs whose `canonical_key` changed to `rom:<system>:<hash>`, match by existing
        // ROM installation path or recorded provisional_key so rescans never recreate duplicates.
        if isProvisionalROM {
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
            SELECT gi.id, gi.game_id, gi.install_owner, gi.install_path, g.source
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

            let normalizedInstall = URL(fileURLWithPath: installPath).standardizedFileURL.path
            let inScannedScope = scannedScopes.contains { scope in
                guard scope.source == source && scope.installOwner == owner else { return false }
                let root = scope.rootPath
                return normalizedInstall == root || normalizedInstall.hasPrefix(root + "/")
            }

            if inScannedScope {
                try tx.execute("DELETE FROM game_installations WHERE id = ?;", parameters: [.text(instID)])
                prunedGameIDs.insert(gameID)
            }
        }
        return prunedGameIDs
    }

    private static func reconciledPlatformSystem(
        currentRaw: String,
        source: GameSource,
        discoveredSystem: PlatformSystem,
        supportedBuilds: [BuildVariant]
    ) -> PlatformSystem {
        guard source == .steam else { return discoveredSystem }
        if supportedBuilds.contains(.macOS) {
            return .macOS
        }
        return discoveredSystem
    }

    private static func syncGamePlatformWithRemainingInstallations(
        gameID: String,
        timestamp: Double,
        deviceID: String,
        tx: TransactionConnection
    ) throws {
        guard let gameRow = try tx.query(
            "SELECT source, platform_system, supported_builds_json, deleted_at FROM games WHERE id = ?;",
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
        let currentSystem = gameRow.string("platform_system") ?? ""
        if currentSystem != desiredSystem.rawValue {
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

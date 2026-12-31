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
        self.installPath = installPath
        self.executablePath = executablePath
        self.installedBuildID = installedBuildID
        self.updateRequired = updateRequired
        self.romHash = romHash
        self.localArtworkHints = localArtworkHints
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

    /// Reconciles discovered games and installations in a single SQLite transaction,
    /// preserving favorites, overrides, sessions, local custom paths, and user artwork overrides.
    public func reconcileDiscoveredItems(_ items: [DiscoveredGameItem], now: Date = Date()) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID

        try await database.inTransaction { tx in
            for item in items {
                let existingRows = try tx.query(
                    "SELECT id, supported_builds_json FROM games WHERE canonical_key = ?;",
                    parameters: [.text(item.canonicalKey)]
                )

                let gameID: String
                if let existing = existingRows.first, let existingID = existing.string("id") {
                    gameID = existingID
                    var builds = Self.decodeBuilds(existing.string("supported_builds_json"))
                    if !builds.contains(item.buildVariant) {
                        builds.append(item.buildVariant)
                    }
                    try tx.execute(
                        """
                        UPDATE games
                        SET title = ?, supported_builds_json = ?, deleted_at = NULL, updated_at = ?, revision = revision + 1, device_id = ?
                        WHERE id = ?;
                        """,
                        parameters: [
                            .text(item.title),
                            .text(Self.encodeJSON(builds)),
                            .real(ts),
                            .text(devID),
                            .text(gameID),
                        ]
                    )
                } else {
                    gameID = UUID().uuidString.lowercased()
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
                try tx.execute(
                    """
                    INSERT INTO game_installations (
                        id, game_id, build_variant, install_owner, install_path,
                        executable_path, installed_build_id, update_required,
                        wine_prefix_path, custom_executable_path, rom_hash, last_verified_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?)
                    ON CONFLICT(game_id, build_variant, install_owner) DO UPDATE SET
                        install_path = excluded.install_path,
                        executable_path = excluded.executable_path,
                        installed_build_id = excluded.installed_build_id,
                        update_required = excluded.update_required,
                        rom_hash = COALESCE(excluded.rom_hash, game_installations.rom_hash),
                        last_verified_at = excluded.last_verified_at;
                    """,
                    parameters: [
                        .text(UUID().uuidString.lowercased()),
                        .text(gameID),
                        .text(item.buildVariant.rawValue),
                        .text(item.installOwner.rawValue),
                        .text(item.installPath),
                        item.executablePath.map(SQLiteValue.text) ?? .null,
                        item.installedBuildID.map(SQLiteValue.text) ?? .null,
                        .integer(item.updateRequired ? 1 : 0),
                        item.romHash.map(SQLiteValue.text) ?? .null,
                        .real(ts),
                    ]
                )

                // Upsert discovered local artwork hints without ever overwriting user overrides
                for (slot, sourcePath) in item.localArtworkHints {
                    try tx.execute(
                        """
                        INSERT INTO game_artwork (
                            id, game_id, slot, provider_id, source_url, local_cache_path,
                            is_user_override, width, height, updated_at
                        ) VALUES (?, ?, ?, 'local', ?, ?, 0, NULL, NULL, ?)
                        ON CONFLICT(game_id, slot) DO UPDATE SET
                            provider_id = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.provider_id ELSE excluded.provider_id END,
                            source_url = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.source_url ELSE excluded.source_url END,
                            local_cache_path = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.local_cache_path ELSE excluded.local_cache_path END,
                            updated_at = CASE WHEN game_artwork.is_user_override = 1 THEN game_artwork.updated_at ELSE excluded.updated_at END;
                        """,
                        parameters: [
                            .text(UUID().uuidString.lowercased()),
                            .text(gameID),
                            .text(slot.rawValue),
                            .text(sourcePath),
                            .text(sourcePath),
                            .real(ts),
                        ]
                    )
                }
            }
        }
    }

    /// Promotes a provisional ROM game (`rom-provisional:...`) to its content-hashed key (`rom:<system>:<hash>`),
    /// merging installations, sessions, overrides, and artwork cleanly if the hashed title already exists.
    public func promoteProvisionalROM(gameID: String, system: PlatformSystem, contentHash: String, now: Date = Date()) async throws -> String {
        let targetKey = "rom:\(system.rawValue):\(contentHash)"
        let targetSyncID = SyncIDGenerator.uuidV5(for: targetKey)
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID

        return try await database.inTransaction { tx in
            let existingTarget = try tx.query(
                "SELECT id FROM games WHERE canonical_key = ?;",
                parameters: [.text(targetKey)]
            )

            if let targetID = existingTarget.first?.string("id"), targetID != gameID {
                // Re-point installations (replacing duplicates cleanly), sessions, achievements, snapshots, artwork
                try tx.execute(
                    "UPDATE OR IGNORE game_installations SET game_id = ?, rom_hash = ? WHERE game_id = ?;",
                    parameters: [.text(targetID), .text(contentHash), .text(gameID)]
                )
                try tx.execute("DELETE FROM game_installations WHERE game_id = ?;", parameters: [.text(gameID)])
                try tx.execute("UPDATE play_sessions SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
                try tx.execute("UPDATE OR IGNORE achievements SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
                try tx.execute("UPDATE save_snapshots SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
                try tx.execute("UPDATE OR IGNORE game_artwork SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
                try tx.execute("UPDATE OR IGNORE game_overrides SET game_id = ? WHERE game_id = ?;", parameters: [.text(targetID), .text(gameID)])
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

    public func fetchLibraryGames() async throws -> [LibraryGame] {
        let gameRows = try await database.query(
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

        let installRows = try await database.query("SELECT * FROM game_installations;")
        let overrideRows = try await database.query("SELECT * FROM game_overrides WHERE deleted_at IS NULL;")
        let artworkRows = try await database.query("SELECT * FROM game_artwork;")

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

    public func saveOverride(_ override: GameOverride, now: Date = Date()) async throws {
        let ts = now.timeIntervalSince1970
        let devID = self.deviceID
        try await database.execute(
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
    }

    public func clearOverride(gameID: String, now: Date = Date()) async throws {
        try await database.execute(
            """
            UPDATE game_overrides
            SET deleted_at = ?, updated_at = ?, revision = revision + 1, device_id = ?
            WHERE game_id = ?;
            """,
            parameters: [
                .real(now.timeIntervalSince1970),
                .real(now.timeIntervalSince1970),
                .text(deviceID),
                .text(gameID),
            ]
        )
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

    public func removeLibraryFolder(id: String) async throws {
        try await database.execute("DELETE FROM library_folders WHERE id = ?;", parameters: [.text(id)])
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

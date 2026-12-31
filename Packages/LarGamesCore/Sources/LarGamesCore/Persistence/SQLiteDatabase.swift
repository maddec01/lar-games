import Foundation
import SQLite3

public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

public struct SQLiteRow: Sendable {
    private let values: [String: SQLiteValue]

    init(values: [String: SQLiteValue]) {
        self.values = values
    }

    public func string(_ column: String) -> String? {
        guard case let .text(s) = values[column] else { return nil }
        return s
    }

    public func int(_ column: String) -> Int? {
        guard case let .integer(i) = values[column] else { return nil }
        return Int(i)
    }

    public func int64(_ column: String) -> Int64? {
        guard case let .integer(i) = values[column] else { return nil }
        return i
    }

    public func double(_ column: String) -> Double? {
        switch values[column] {
        case let .real(d): return d
        case let .integer(i): return Double(i)
        default: return nil
        }
    }

    public func bool(_ column: String) -> Bool {
        (int64(column) ?? 0) != 0
    }
}

public enum SQLiteError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case migrationFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(msg): return "SQLite open failed: \(msg)"
        case let .prepareFailed(msg): return "SQLite prepare failed: \(msg)"
        case let .stepFailed(msg): return "SQLite execution failed: \(msg)"
        case let .migrationFailed(msg): return "SQLite migration failed: \(msg)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thread-safe actor over Apple's system libsqlite3 with WAL mode, foreign keys,
/// single-transaction boundaries, and forward-only schema migrations.
public actor SQLiteDatabase {
    private nonisolated(unsafe) var db: OpaquePointer?
    public let path: String

    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw SQLiteError.openFailed(msg)
        }
        self.db = opened

        try Self.execUnchecked(opened, sql: "PRAGMA journal_mode = WAL;")
        try Self.execUnchecked(opened, sql: "PRAGMA foreign_keys = ON;")
        try Self.execUnchecked(opened, sql: "PRAGMA busy_timeout = 5000;")
        try Self.runMigrations(on: opened)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func execute(_ sql: String, parameters: [SQLiteValue] = []) throws {
        guard let db else { throw SQLiteError.stepFailed("Database closed") }
        let stmt = try Self.prepare(db, sql: sql, parameters: parameters)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func query(_ sql: String, parameters: [SQLiteValue] = []) throws -> [SQLiteRow] {
        guard let db else { throw SQLiteError.stepFailed("Database closed") }
        let stmt = try Self.prepare(db, sql: sql, parameters: parameters)
        defer { sqlite3_finalize(stmt) }

        var rows: [SQLiteRow] = []
        let columnCount = sqlite3_column_count(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var dict: [String: SQLiteValue] = [:]
                dict.reserveCapacity(Int(columnCount))
                for idx in 0..<columnCount {
                    guard let namePtr = sqlite3_column_name(stmt, idx) else { continue }
                    let name = String(cString: namePtr)
                    switch sqlite3_column_type(stmt, idx) {
                    case SQLITE_NULL:
                        dict[name] = .null
                    case SQLITE_INTEGER:
                        dict[name] = .integer(sqlite3_column_int64(stmt, idx))
                    case SQLITE_FLOAT:
                        dict[name] = .real(sqlite3_column_double(stmt, idx))
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(stmt, idx) {
                            dict[name] = .text(String(cString: ptr))
                        } else {
                            dict[name] = .text("")
                        }
                    case SQLITE_BLOB:
                        let length = Int(sqlite3_column_bytes(stmt, idx))
                        if let ptr = sqlite3_column_blob(stmt, idx), length > 0 {
                            dict[name] = .blob(Data(bytes: ptr, count: length))
                        } else {
                            dict[name] = .blob(Data())
                        }
                    default:
                        dict[name] = .null
                    }
                }
                rows.append(SQLiteRow(values: dict))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return rows
    }

    /// Runs a synchronous SQLite batch inside a single `BEGIN IMMEDIATE ... COMMIT` transaction.
    public func inTransaction<T: Sendable>(_ body: @Sendable (TransactionConnection) throws -> T) throws -> T {
        guard let db else { throw SQLiteError.stepFailed("Database closed") }
        try Self.execUnchecked(db, sql: "BEGIN IMMEDIATE;")
        do {
            let tx = TransactionConnection(db: db)
            let result = try body(tx)
            try Self.execUnchecked(db, sql: "COMMIT;")
            return result
        } catch {
            _ = try? Self.execUnchecked(db, sql: "ROLLBACK;")
            throw error
        }
    }

    public func currentSchemaVersion() throws -> Int {
        let rows = try query("SELECT MAX(version) AS v FROM schema_migrations;")
        return rows.first?.int("v") ?? 0
    }

    // MARK: - Internal helpers

    fileprivate static func execUnchecked(_ db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw SQLiteError.stepFailed(message)
        }
    }

    fileprivate static func prepare(_ db: OpaquePointer, sql: String, parameters: [SQLiteValue]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw SQLiteError.prepareFailed("\(String(cString: sqlite3_errmsg(db))) [SQL: \(sql)]")
        }

        for (index, param) in parameters.enumerated() {
            let bindIndex = Int32(index + 1)
            let bindRC: Int32
            switch param {
            case .null:
                bindRC = sqlite3_bind_null(prepared, bindIndex)
            case let .integer(value):
                bindRC = sqlite3_bind_int64(prepared, bindIndex, value)
            case let .real(value):
                bindRC = sqlite3_bind_double(prepared, bindIndex, value)
            case let .text(value):
                bindRC = sqlite3_bind_text(prepared, bindIndex, value, -1, sqliteTransient)
            case let .blob(data):
                bindRC = data.withUnsafeBytes { raw in
                    sqlite3_bind_blob(prepared, bindIndex, raw.baseAddress, Int32(data.count), sqliteTransient)
                }
            }
            if bindRC != SQLITE_OK {
                sqlite3_finalize(prepared)
                throw SQLiteError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return prepared
    }

    private static func runMigrations(on db: OpaquePointer) throws {
        try execUnchecked(db, sql: """
            CREATE TABLE IF NOT EXISTS schema_migrations (
                version INTEGER PRIMARY KEY,
                applied_at REAL NOT NULL
            );
        """)

        let appliedVersions = try queryUnchecked(db, sql: "SELECT version FROM schema_migrations;")
            .compactMap { $0.int("version") }
        let appliedSet = Set(appliedVersions)

        for migration in SchemaMigrations.all where !appliedSet.contains(migration.version) {
            try execUnchecked(db, sql: "BEGIN IMMEDIATE;")
            do {
                try execUnchecked(db, sql: migration.sql)
                let stmt = try prepare(
                    db,
                    sql: "INSERT INTO schema_migrations (version, applied_at) VALUES (?, ?);",
                    parameters: [.integer(Int64(migration.version)), .real(Date().timeIntervalSince1970)]
                )
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw SQLiteError.migrationFailed(String(cString: sqlite3_errmsg(db)))
                }
                try execUnchecked(db, sql: "COMMIT;")
            } catch {
                _ = try? execUnchecked(db, sql: "ROLLBACK;")
                throw SQLiteError.migrationFailed("v\(migration.version): \(error.localizedDescription)")
            }
        }
    }

    fileprivate static func queryUnchecked(_ db: OpaquePointer, sql: String, parameters: [SQLiteValue] = []) throws -> [SQLiteRow] {
        let stmt = try prepare(db, sql: sql, parameters: parameters)
        defer { sqlite3_finalize(stmt) }
        var rows: [SQLiteRow] = []
        let columnCount = sqlite3_column_count(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var dict: [String: SQLiteValue] = [:]
                for idx in 0..<columnCount {
                    guard let namePtr = sqlite3_column_name(stmt, idx) else { continue }
                    let name = String(cString: namePtr)
                    switch sqlite3_column_type(stmt, idx) {
                    case SQLITE_NULL: dict[name] = .null
                    case SQLITE_INTEGER: dict[name] = .integer(sqlite3_column_int64(stmt, idx))
                    case SQLITE_FLOAT: dict[name] = .real(sqlite3_column_double(stmt, idx))
                    case SQLITE_TEXT:
                        dict[name] = .text(sqlite3_column_text(stmt, idx).map { String(cString: $0) } ?? "")
                    case SQLITE_BLOB:
                        let len = Int(sqlite3_column_bytes(stmt, idx))
                        let data = sqlite3_column_blob(stmt, idx).map { Data(bytes: $0, count: len) } ?? Data()
                        dict[name] = .blob(data)
                    default: dict[name] = .null
                    }
                }
                rows.append(SQLiteRow(values: dict))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
        return rows
    }
}

public struct TransactionConnection: @unchecked Sendable {
    fileprivate let db: OpaquePointer

    public func execute(_ sql: String, parameters: [SQLiteValue] = []) throws {
        let stmt = try SQLiteDatabase.prepare(db, sql: sql, parameters: parameters)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func query(_ sql: String, parameters: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try SQLiteDatabase.queryUnchecked(db, sql: sql, parameters: parameters)
    }
}

private struct Migration: Sendable {
    let version: Int
    let sql: String
}

private enum SchemaMigrations {
    static let all: [Migration] = [
        Migration(version: 1, sql: """
            CREATE TABLE games (
                id TEXT PRIMARY KEY,
                sync_id TEXT UNIQUE NOT NULL,
                canonical_key TEXT UNIQUE NOT NULL,
                title TEXT NOT NULL,
                source TEXT NOT NULL,
                platform_system TEXT NOT NULL,
                steam_app_id INTEGER,
                supported_builds_json TEXT NOT NULL DEFAULT '[]',
                is_favorite INTEGER NOT NULL DEFAULT 0,
                preferred_build TEXT NOT NULL DEFAULT 'auto',
                steam_playtime_seconds INTEGER,
                updated_at REAL NOT NULL,
                deleted_at REAL,
                revision INTEGER NOT NULL DEFAULT 1,
                device_id TEXT NOT NULL
            );

            CREATE TABLE game_artwork (
                id TEXT PRIMARY KEY,
                game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                slot TEXT NOT NULL,
                provider_id TEXT NOT NULL,
                source_url TEXT,
                local_cache_path TEXT,
                is_user_override INTEGER NOT NULL DEFAULT 0,
                width INTEGER,
                height INTEGER,
                updated_at REAL NOT NULL,
                UNIQUE(game_id, slot)
            );

            CREATE TABLE game_installations (
                id TEXT PRIMARY KEY,
                game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                build_variant TEXT NOT NULL,
                install_owner TEXT NOT NULL,
                install_path TEXT NOT NULL,
                executable_path TEXT,
                installed_build_id TEXT,
                update_required INTEGER NOT NULL DEFAULT 0,
                wine_prefix_path TEXT,
                custom_executable_path TEXT,
                rom_hash TEXT,
                last_verified_at REAL,
                UNIQUE(game_id, build_variant, install_owner)
            );

            CREATE TABLE game_overrides (
                id TEXT PRIMARY KEY,
                sync_id TEXT UNIQUE NOT NULL,
                game_id TEXT UNIQUE NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                preferred_build TEXT,
                runner_id TEXT,
                display_policy TEXT,
                launch_args_json TEXT NOT NULL DEFAULT '[]',
                env_vars_json TEXT NOT NULL DEFAULT '{}',
                custom_save_paths_json TEXT NOT NULL DEFAULT '[]',
                updated_at REAL NOT NULL,
                deleted_at REAL,
                revision INTEGER NOT NULL DEFAULT 1,
                device_id TEXT NOT NULL
            );

            CREATE TABLE play_sessions (
                id TEXT PRIMARY KEY,
                sync_id TEXT UNIQUE NOT NULL,
                game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                installation_id TEXT REFERENCES game_installations(id) ON DELETE SET NULL,
                runner_id TEXT NOT NULL,
                device_id TEXT NOT NULL,
                started_at REAL NOT NULL,
                ended_at REAL,
                sleep_excluded_seconds INTEGER NOT NULL DEFAULT 0,
                duration_seconds INTEGER NOT NULL DEFAULT 0,
                exit_code INTEGER,
                status TEXT NOT NULL,
                launch_strategy TEXT NOT NULL,
                tracked_pid INTEGER,
                tracked_pid_start_time REAL,
                tracked_bundle_id TEXT,
                tracked_executable_path TEXT,
                tracked_wine_prefix TEXT,
                pinned_runtime_path TEXT,
                protected_save_roots_json TEXT NOT NULL DEFAULT '[]',
                updated_at REAL NOT NULL,
                deleted_at REAL,
                revision INTEGER NOT NULL DEFAULT 1
            );

            CREATE TABLE achievements (
                id TEXT PRIMARY KEY,
                sync_id TEXT UNIQUE NOT NULL,
                game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                provider TEXT NOT NULL,
                account_id TEXT NOT NULL,
                external_id TEXT NOT NULL,
                title TEXT NOT NULL,
                description TEXT,
                icon_url TEXT,
                points INTEGER NOT NULL DEFAULT 0,
                unlocked_at REAL,
                hardcore_unlocked_at REAL,
                updated_at REAL NOT NULL,
                deleted_at REAL,
                revision INTEGER NOT NULL DEFAULT 1,
                device_id TEXT NOT NULL,
                UNIQUE(game_id, provider, account_id, external_id)
            );

            CREATE TABLE save_snapshots (
                id TEXT PRIMARY KEY,
                sync_id TEXT UNIQUE NOT NULL,
                game_id TEXT NOT NULL REFERENCES games(id) ON DELETE CASCADE,
                device_id TEXT NOT NULL,
                created_at REAL NOT NULL,
                trigger TEXT NOT NULL,
                content_hash TEXT NOT NULL,
                file_count INTEGER NOT NULL,
                total_bytes INTEGER NOT NULL,
                manifest_json TEXT NOT NULL,
                note TEXT,
                updated_at REAL NOT NULL,
                deleted_at REAL,
                revision INTEGER NOT NULL DEFAULT 1
            );

            CREATE TABLE library_folders (
                id TEXT PRIMARY KEY,
                path TEXT UNIQUE NOT NULL,
                kind TEXT NOT NULL,
                system_hint TEXT,
                created_at REAL NOT NULL
            );

            CREATE TABLE sync_state (
                provider_id TEXT PRIMARY KEY,
                last_cursor TEXT,
                last_synced_at REAL
            );

            CREATE INDEX idx_installations_game ON game_installations(game_id);
            CREATE INDEX idx_artwork_game ON game_artwork(game_id);
            CREATE INDEX idx_sessions_game_started ON play_sessions(game_id, started_at DESC);
            CREATE INDEX idx_achievements_game ON achievements(game_id);
            CREATE INDEX idx_achievements_unlocked ON achievements(unlocked_at DESC);
            CREATE INDEX idx_snapshots_game_created ON save_snapshots(game_id, created_at DESC);
        """),
    ]
}

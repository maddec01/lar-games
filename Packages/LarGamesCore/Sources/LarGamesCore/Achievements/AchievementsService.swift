import Foundation

public enum AchievementsError: Error, LocalizedError, Sendable {
    case missingCredentials(String)
    case authenticationFailed(String)
    case invalidResponse(String)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case let .missingCredentials(msg): return msg
        case let .authenticationFailed(msg): return msg
        case let .invalidResponse(msg): return msg
        case let .networkFailure(msg): return msg
        }
    }
}

public struct RetroAchievementsSessionInfo: Sendable, Equatable {
    public let username: String
    public let hasToken: Bool
    public let hasWebAPIKey: Bool

    public init(username: String, hasToken: Bool, hasWebAPIKey: Bool) {
        self.username = username
        self.hasToken = hasToken
        self.hasWebAPIKey = hasWebAPIKey
    }
}

public struct AchievementSyncSummary: Sendable, Equatable {
    public let steamGamesSynced: Int
    public let raGamesSynced: Int
    public let totalAchievementsUpserted: Int
    public let promotedROMsCount: Int
    public let warnings: [String]

    public init(
        steamGamesSynced: Int,
        raGamesSynced: Int,
        totalAchievementsUpserted: Int,
        promotedROMsCount: Int,
        warnings: [String]
    ) {
        self.steamGamesSynced = steamGamesSynced
        self.raGamesSynced = raGamesSynced
        self.totalAchievementsUpserted = totalAchievementsUpserted
        self.promotedROMsCount = promotedROMsCount
        self.warnings = warnings
    }
}

/// Unified Steam + RetroAchievements client (`docs/ARCHITECTURE.md` §6).
/// - Exchanges RetroAchievements password ONCE for `cheevos_token` via HTTPS POST form body
///   (never persists raw password anywhere in Keychain, SQLite, logs, or URL query strings).
/// - Preserves separate `unlockedAt` (softcore) and `hardcoreUnlockedAt` (hardcore) timestamps.
/// - Promotes provisional ROM games when a RetroAchievements hash is computed.
public actor AchievementsService {
    private let httpClient: any ArtworkHTTPClient
    private let secretStore: any SecretStore
    private let repository: LibraryRepository

    public init(
        httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient(),
        secretStore: any SecretStore = KeychainStore(),
        repository: LibraryRepository
    ) {
        self.httpClient = httpClient
        self.secretStore = secretStore
        self.repository = repository
    }

    // MARK: - RetroAchievements One-Time Password-to-Token Login

    /// Exchanges `username` + `password` ONCE at `https://retroachievements.org/dorequest.php` (POST form body)
    /// for a `cheevos_token`, stores ONLY `username` and `token` (plus optional `webAPIKey`) in Keychain,
    /// and discards `password` immediately.
    public func loginRetroAchievements(
        username: String,
        password: String,
        webAPIKey: String? = nil
    ) async throws -> RetroAchievementsSessionInfo {
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUser.isEmpty, !password.isEmpty else {
            throw AchievementsError.missingCredentials("Enter both your RetroAchievements username and password.")
        }

        guard let endpoint = URL(string: "https://retroachievements.org/dorequest.php") else {
            throw AchievementsError.invalidResponse("Invalid RetroAchievements endpoint URL.")
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let encodedUser = Self.formEncode(trimmedUser)
        let encodedPass = Self.formEncode(password)
        req.httpBody = Data("r=login&u=\(encodedUser)&p=\(encodedPass)".utf8)

        let resp: ArtworkHTTPResponse
        do {
            resp = try await httpClient.send(req, maxBytes: 512 * 1024)
        } catch {
            // Never propagate any error that could contain request body/credentials.
            throw AchievementsError.networkFailure("Could not reach RetroAchievements login service.")
        }

        guard (200...299).contains(resp.statusCode) else {
            throw AchievementsError.authenticationFailed("RetroAchievements returned HTTP \(resp.statusCode).")
        }

        struct LoginResponse: Decodable {
            let Success: Bool?
            let User: String?
            let Token: String?
            let Error: String?
        }
        guard let decoded = try? JSONDecoder().decode(LoginResponse.self, from: resp.data) else {
            throw AchievementsError.invalidResponse("Unexpected response from RetroAchievements login.")
        }
        guard decoded.Success == true,
              let token = decoded.Token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            let reason = decoded.Error ?? "Invalid RetroAchievements username or password."
            throw AchievementsError.authenticationFailed(reason)
        }

        let canonicalUser = (decoded.User?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? trimmedUser
        try secretStore.setSecret(canonicalUser, forAccount: KeychainAccount.retroAchievementsUsername)
        try secretStore.setSecret(token, forAccount: KeychainAccount.retroAchievementsToken)
        if let webAPIKey = webAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines), !webAPIKey.isEmpty {
            try secretStore.setSecret(webAPIKey, forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        }

        return RetroAchievementsSessionInfo(
            username: canonicalUser,
            hasToken: true,
            hasWebAPIKey: secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        )
    }

    public func saveRetroAchievementsWebAPIKey(_ apiKey: String) throws {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try secretStore.deleteSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        } else {
            try secretStore.setSecret(trimmed, forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        }
    }

    public func signOutRetroAchievements() throws {
        try secretStore.deleteSecret(forAccount: KeychainAccount.retroAchievementsUsername)
        try secretStore.deleteSecret(forAccount: KeychainAccount.retroAchievementsToken)
        try secretStore.deleteSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
    }

    public func currentRetroAchievementsSession() -> RetroAchievementsSessionInfo? {
        guard let user = try? secretStore.secret(forAccount: KeychainAccount.retroAchievementsUsername),
              !user.isEmpty else {
            return nil
        }
        let hasToken = secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsToken)
        let hasAPIKey = secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        guard hasToken || hasAPIKey else { return nil }
        return RetroAchievementsSessionInfo(username: user, hasToken: hasToken, hasWebAPIKey: hasAPIKey)
    }

    /// Builds an ephemeral `RunnerCredentialHandoff` for `RetroArchRunner` containing ONLY
    /// `cheevos_username` and `cheevos_token` (never a password).
    public func buildRetroArchCredentialHandoff(hardcoreEnabled: Bool) -> RunnerCredentialHandoff? {
        guard let user = try? secretStore.secret(forAccount: KeychainAccount.retroAchievementsUsername),
              let token = try? secretStore.secret(forAccount: KeychainAccount.retroAchievementsToken),
              !user.isEmpty, !token.isEmpty else {
            return nil
        }
        return RunnerCredentialHandoff(
            retroAchievementsUsername: user,
            retroAchievementsToken: token,
            retroAchievementsHardcore: hardcoreEnabled
        )
    }

    // MARK: - Steam Web API Achievements Sync

    public func syncSteamAchievements(
        for game: GameRecord,
        steamID64: String,
        now: Date = Date()
    ) async throws -> Int {
        guard let appID = game.steamAppID else { return 0 }
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              let apiKey = try secretStore.secret(forAccount: KeychainAccount.steamWebAPIKey),
              !apiKey.isEmpty else {
            throw AchievementsError.missingCredentials("Configure your Steam Web API Key and SteamID64 in Settings to sync Steam achievements.")
        }

        // 1. Fetch game achievement schema (display names, descriptions, icons)
        var schemaComps = URLComponents(string: "https://api.steampowered.com/ISteamUserStats/GetSchemaForGame/v2/")!
        schemaComps.queryItems = [
            URLQueryItem(name: "key", value: apiKey),
            URLQueryItem(name: "appid", value: "\(appID)"),
            URLQueryItem(name: "l", value: "english"),
        ]
        var schemaReq = URLRequest(url: schemaComps.url!)
        schemaReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let schemaResp = try await sendSanitized(schemaReq, maxBytes: 4 * 1024 * 1024, context: "Steam schema endpoint")
        guard (200...299).contains(schemaResp.statusCode) else {
            throw AchievementsError.networkFailure("Steam schema endpoint returned HTTP \(schemaResp.statusCode).")
        }

        struct SteamSchemaRoot: Decodable {
            struct GameNode: Decodable {
                struct AvailableStats: Decodable {
                    struct AchDef: Decodable {
                        let name: String
                        let displayName: String?
                        let description: String?
                        let icon: String?
                    }
                    let achievements: [AchDef]?
                }
                let availableGameStats: AvailableStats?
            }
            let game: GameNode?
        }

        let schemaDecoded: SteamSchemaRoot
        do {
            schemaDecoded = try JSONDecoder().decode(SteamSchemaRoot.self, from: schemaResp.data)
        } catch {
            throw AchievementsError.invalidResponse("Steam achievement schema response could not be decoded.")
        }
        let schemaDefs = schemaDecoded.game?.availableGameStats?.achievements ?? []
        if schemaDefs.isEmpty {
            return 0
        }

        // 2. Fetch player's unlock timestamps
        var playerComps = URLComponents(string: "https://api.steampowered.com/ISteamUserStats/GetPlayerAchievements/v1/")!
        playerComps.queryItems = [
            URLQueryItem(name: "key", value: apiKey),
            URLQueryItem(name: "steamid", value: trimmedID),
            URLQueryItem(name: "appid", value: "\(appID)"),
            URLQueryItem(name: "l", value: "english"),
        ]
        var playerReq = URLRequest(url: playerComps.url!)
        playerReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let playerResp = try await sendSanitized(playerReq, maxBytes: 4 * 1024 * 1024, context: "Steam player achievements endpoint")
        guard (200...299).contains(playerResp.statusCode) else {
            throw AchievementsError.networkFailure("Steam player achievements endpoint returned HTTP \(playerResp.statusCode).")
        }

        struct SteamPlayerRoot: Decodable {
            struct PlayerStats: Decodable {
                struct PlayerAch: Decodable {
                    let apiname: String
                    let achieved: Int
                    let unlocktime: Int?
                }
                let success: Bool?
                let error: String?
                let achievements: [PlayerAch]?
            }
            let playerstats: PlayerStats?
        }

        let playerDecoded: SteamPlayerRoot
        do {
            playerDecoded = try JSONDecoder().decode(SteamPlayerRoot.self, from: playerResp.data)
        } catch {
            throw AchievementsError.invalidResponse("Steam player achievements response could not be decoded.")
        }
        guard let stats = playerDecoded.playerstats, stats.success != false else {
            let reason = playerDecoded.playerstats?.error ?? "Profile game details may be private."
            throw AchievementsError.networkFailure("Steam achievements unavailable: \(reason)")
        }

        var unlockByAPIName: [String: Date] = [:]
        for item in stats.achievements ?? [] where item.achieved == 1 {
            if let ts = item.unlocktime, ts > 0 {
                unlockByAPIName[item.apiname] = Date(timeIntervalSince1970: TimeInterval(ts))
            } else {
                // Stable deterministic sentinel when Steam omits unlocktime (never jumps to top on resync!).
                unlockByAPIName[item.apiname] = Date(timeIntervalSince1970: 1)
            }
        }

        let records: [AchievementRecord] = schemaDefs.map { def in
            AchievementRecord(
                gameSyncID: game.syncID,
                gameID: game.id,
                provider: .steam,
                accountID: trimmedID,
                externalID: def.name,
                title: def.displayName?.isEmpty == false ? def.displayName! : def.name,
                description: def.description,
                iconURL: def.icon,
                points: 0,
                unlockedAt: unlockByAPIName[def.name],
                hardcoreUnlockedAt: nil,
                updatedAt: now
            )
        }

        try await repository.upsertAchievements(records, now: now)
        return records.count
    }

    // MARK: - RetroAchievements ROM Identification & Progress Sync

    public func syncRetroAchievements(
        for libraryGame: LibraryGame,
        now: Date = Date()
    ) async throws -> (upserted: Int, promoted: Bool) {
        guard libraryGame.game.source == .rom,
              RetroAchievementsHasher.supports(system: libraryGame.game.platformSystem),
              let installation = libraryGame.primaryInstallation else {
            return (0, false)
        }

        guard let username = try secretStore.secret(forAccount: KeychainAccount.retroAchievementsUsername),
              !username.isEmpty,
              let webAPIKey = try secretStore.secret(forAccount: KeychainAccount.retroAchievementsWebAPIKey),
              !webAPIKey.isEmpty else {
            throw AchievementsError.missingCredentials("Sign in to RetroAchievements and add your Web API key to sync retro achievements.")
        }

        // 1. Compute or reuse ROM RA MD5 hash and promote provisional ROM canonical key cleanly!
        let hashHex: String
        if let existingHash = installation.romHash, !existingHash.isEmpty {
            hashHex = existingHash.lowercased()
        } else {
            let computed = try RetroAchievementsHasher.hashROM(
                at: URL(fileURLWithPath: installation.installPath),
                system: libraryGame.game.platformSystem
            )
            hashHex = computed.raMD5
        }

        var targetGameID = libraryGame.game.id
        var promoted = false
        let canonicalKey = "rom:\(libraryGame.game.platformSystem.rawValue):\(hashHex)"
        if libraryGame.game.canonicalKey != canonicalKey {
            targetGameID = try await repository.promoteProvisionalROM(
                gameID: libraryGame.game.id,
                system: libraryGame.game.platformSystem,
                contentHash: hashHex,
                now: now
            )
            promoted = true
        }

        // 2. Resolve RA Game ID from ROM MD5 hash
        var lookupComps = URLComponents(string: "https://retroachievements.org/dorequest.php")!
        lookupComps.queryItems = [
            URLQueryItem(name: "r", value: "gameid"),
            URLQueryItem(name: "m", value: hashHex),
        ]
        var lookupReq = URLRequest(url: lookupComps.url!)
        lookupReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let lookupResp = try await sendSanitized(lookupReq, maxBytes: 256 * 1024, context: "RetroAchievements game lookup")
        guard (200...299).contains(lookupResp.statusCode) else {
            throw AchievementsError.networkFailure("RetroAchievements game lookup returned HTTP \(lookupResp.statusCode).")
        }

        struct GameIDResponse: Decodable {
            let Success: Bool?
            let GameID: Int?
        }
        let lookup: GameIDResponse
        do {
            lookup = try JSONDecoder().decode(GameIDResponse.self, from: lookupResp.data)
        } catch {
            throw AchievementsError.invalidResponse("RetroAchievements game lookup response could not be decoded.")
        }
        guard let raGameID = lookup.GameID, raGameID > 0 else {
            return (0, promoted)
        }

        // 3. Fetch game info & user progress (separate softcore `DateEarned` & hardcore `DateEarnedHardcore`)
        var progComps = URLComponents(string: "https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php")!
        progComps.queryItems = [
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "y", value: webAPIKey),
            URLQueryItem(name: "g", value: "\(raGameID)"),
        ]
        var progReq = URLRequest(url: progComps.url!)
        progReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let progResp = try await sendSanitized(progReq, maxBytes: 4 * 1024 * 1024, context: "RetroAchievements progress endpoint")
        guard (200...299).contains(progResp.statusCode) else {
            throw AchievementsError.networkFailure("RetroAchievements progress endpoint returned HTTP \(progResp.statusCode).")
        }

        struct RAAchievementItem: Decodable {
            let ID: Int
            let Title: String
            let Description: String?
            let Points: Int?
            let BadgeName: String?
            let DateEarned: String?
            let DateEarnedHardcore: String?
        }
        struct RAProgressRoot: Decodable {
            let Achievements: [String: RAAchievementItem]?
        }

        let decoded: RAProgressRoot
        do {
            decoded = try JSONDecoder().decode(RAProgressRoot.self, from: progResp.data)
        } catch {
            throw AchievementsError.invalidResponse("RetroAchievements progress response could not be decoded.")
        }
        let items = decoded.Achievements?.values.sorted { $0.ID < $1.ID } ?? []
        if items.isEmpty {
            return (0, promoted)
        }

        let stableGameSyncID = SyncIDGenerator.uuidV5(for: canonicalKey)
        let records: [AchievementRecord] = items.map { item in
            let iconURL = item.BadgeName.flatMap { badge -> String? in
                guard !badge.isEmpty else { return nil }
                return "https://media.retroachievements.org/Badge/\(badge).png"
            }
            return AchievementRecord(
                gameSyncID: stableGameSyncID,
                gameID: targetGameID,
                provider: .retroAchievements,
                accountID: username,
                externalID: "\(raGameID):\(item.ID)",
                title: item.Title,
                description: item.Description,
                iconURL: iconURL,
                points: item.Points ?? 0,
                unlockedAt: Self.parseRADate(item.DateEarned),
                hardcoreUnlockedAt: Self.parseRADate(item.DateEarnedHardcore),
                updatedAt: now
            )
        }

        try await repository.upsertAchievements(records, now: now)
        return (records.count, promoted)
    }

    // MARK: - Unified Sync All

    public func syncAll(
        games: [LibraryGame],
        steamID64: String,
        now: Date = Date()
    ) async -> AchievementSyncSummary {
        var steamSynced = 0
        var raSynced = 0
        var totalUpserted = 0
        var promotedCount = 0
        var warnings: [String] = []

        let hasSteamCreds = !steamID64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && secretStore.hasSecret(forAccount: KeychainAccount.steamWebAPIKey)
        if hasSteamCreds {
            for game in games where game.game.source == .steam && game.game.steamAppID != nil {
                do {
                    let count = try await syncSteamAchievements(for: game.game, steamID64: steamID64, now: now)
                    if count > 0 {
                        steamSynced += 1
                        totalUpserted += count
                    }
                } catch {
                    warnings.append("\(game.game.title): \(error.localizedDescription)")
                }
            }
            try? await repository.updateSyncState(providerID: "achievements.steam", syncedAt: now)
        }

        let hasRAUser = secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsUsername)
        let hasRAWebKey = secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        if hasRAUser && hasRAWebKey {
            for game in games where game.game.source == .rom && RetroAchievementsHasher.supports(system: game.game.platformSystem) {
                do {
                    let res = try await syncRetroAchievements(for: game, now: now)
                    if res.promoted { promotedCount += 1 }
                    if res.upserted > 0 {
                        raSynced += 1
                        totalUpserted += res.upserted
                    }
                } catch ROMHashError.compressedArchiveUnsupported {
                    // Skip compressed ROM archives cleanly without polluting warnings
                    continue
                } catch {
                    warnings.append("\(game.game.title): \(error.localizedDescription)")
                }
            }
            try? await repository.updateSyncState(providerID: "achievements.retroachievements", syncedAt: now)
        } else if hasRAUser && !hasRAWebKey {
            warnings.append("Add your RetroAchievements Web API key under Configure… to sync RetroAchievements progress.")
        }

        return AchievementSyncSummary(
            steamGamesSynced: steamSynced,
            raGamesSynced: raSynced,
            totalAchievementsUpserted: totalUpserted,
            promotedROMsCount: promotedCount,
            warnings: warnings
        )
    }

    // MARK: - Helpers

    /// Sends an HTTP request and sanitizes any underlying transport error so API keys in URL query parameters
    /// (`?key=` / `?y=`) can NEVER leak into error messages or UI banners.
    private func sendSanitized(_ request: URLRequest, maxBytes: Int, context: String) async throws -> ArtworkHTTPResponse {
        do {
            return try await httpClient.send(request, maxBytes: maxBytes)
        } catch let urlError as URLError {
            throw AchievementsError.networkFailure("\(context) failed (network error \(urlError.code.rawValue)).")
        } catch {
            throw AchievementsError.networkFailure("\(context) could not be reached.")
        }
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// Parses RetroAchievements UTC timestamps (`"yyyy-MM-dd HH:mm:ss"`).
    public static func parseRADate(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt.date(from: raw)
    }
}

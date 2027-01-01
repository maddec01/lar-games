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
    private let steamCredentialCoordinator: SteamCredentialCoordinator
    private let repository: LibraryRepository

    public init(
        httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient(),
        secretStore: any SecretStore = KeychainStore(),
        credentialCoordinator: SteamCredentialCoordinator? = nil,
        repository: LibraryRepository
    ) {
        self.httpClient = httpClient
        self.secretStore = secretStore
        self.steamCredentialCoordinator = credentialCoordinator ?? SteamCredentialCoordinator(secretStore: secretStore)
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

    // MARK: - Steam Web API Achievements Sync (Supports QR access_token OR Web API Key)

    public enum SteamCredentialResolution: Sendable, Equatable {
        case available(SteamAuthCredential)
        case sessionExpired
        case temporarilyUnavailable(String)
        case notSignedIn
    }

    /// Resolves the active Steam credential from Keychain with explicit expiry vs. offline reporting:
    /// prefers QR-authenticated `access_token`, automatically refreshing via `refresh_token` when expired
    /// OR when only `refresh_token` is present in Keychain, falling back to optional `steamWebAPIKey`.
    /// Never writes refreshed tokens back if the user signed out or switched accounts while refreshing.
    public func resolveSteamCredentialResult(steamID64: String) async -> SteamCredentialResolution {
        let initial = steamCredentialCoordinator.snapshotCredentials()
        if let accessToken = initial.accessToken,
           !SteamWebAPIClient.isJWTExpired(accessToken) {
            return .available(.accessToken(accessToken))
        }

        var hadExpiredQRSession = false
        var transientFailure: String?
        if let refreshToken = initial.refreshToken {
            let effectiveID = steamID64.isEmpty
                ? (SteamWebAPIClient.parseSteamID64FromJWT(refreshToken) ?? "")
                : steamID64
            if !effectiveID.isEmpty {
                let client = SteamWebAPIClient(httpClient: httpClient)
                do {
                    let refreshed = try await client.refreshAccessToken(steamID64: effectiveID, refreshToken: refreshToken)
                    // Atomically verify generation & stored refresh token under the coordinator's lock
                    // BEFORE writing refreshed tokens back (eliminates sign-out / account-switch races!).
                    let committed = steamCredentialCoordinator.commitRefreshedTokens(
                        accessToken: refreshed.accessToken,
                        rotatedRefreshToken: refreshed.rotatedRefreshToken,
                        expectedRefreshToken: refreshToken,
                        expectedGeneration: initial.generation
                    )
                    guard committed else {
                        // A concurrent sign-out or credential switch happened while refreshing; re-read cleanly.
                        let latest = steamCredentialCoordinator.snapshotCredentials()
                        if let apiKey = latest.webAPIKey {
                            return .available(.webAPIKey(apiKey))
                        }
                        if let latestAccess = latest.accessToken, !SteamWebAPIClient.isJWTExpired(latestAccess) {
                            return .available(.accessToken(latestAccess))
                        }
                        return .notSignedIn
                    }
                    return .available(.accessToken(refreshed.accessToken))
                } catch SteamAuthError.expired {
                    hadExpiredQRSession = true
                } catch let SteamAuthError.rejected(msg) {
                    if msg.contains("HTTP 401") || msg.contains("HTTP 403") {
                        hadExpiredQRSession = true
                    } else {
                        transientFailure = msg
                    }
                } catch {
                    transientFailure = "Could not reach Steam right now to refresh your session."
                }
            } else {
                hadExpiredQRSession = true
            }
        } else if initial.accessToken != nil {
            hadExpiredQRSession = true
        }

        let latest = steamCredentialCoordinator.snapshotCredentials()
        if let apiKey = latest.webAPIKey {
            return .available(.webAPIKey(apiKey))
        }
        if let transientFailure {
            return .temporarilyUnavailable(transientFailure)
        }
        return hadExpiredQRSession ? .sessionExpired : .notSignedIn
    }

    /// Resolves the active Steam credential from Keychain: prefers QR-authenticated `access_token`
    /// (automatically refreshing via `refresh_token` if expired or missing), falling back to optional `steamWebAPIKey`.
    public func resolveSteamCredential(steamID64: String) async -> SteamAuthCredential? {
        if case let .available(cred) = await resolveSteamCredentialResult(steamID64: steamID64) {
            return cred
        }
        return nil
    }

    public func syncSteamAchievements(
        for game: GameRecord,
        steamID64: String,
        now: Date = Date()
    ) async throws -> Int {
        guard let appID = game.steamAppID else { return 0 }
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            throw AchievementsError.missingCredentials("Sign in to Steam (QR code or Web API key) to sync Steam achievements.")
        }
        let credential: SteamAuthCredential
        switch await resolveSteamCredentialResult(steamID64: trimmedID) {
        case let .available(cred):
            credential = cred
        case .sessionExpired:
            throw AchievementsError.authenticationFailed("Your Steam QR session expired. Sign in again with a new Steam QR code.")
        case let .temporarilyUnavailable(reason):
            throw AchievementsError.networkFailure(reason)
        case .notSignedIn:
            throw AchievementsError.missingCredentials("Sign in to Steam (QR code or Web API key) to sync Steam achievements.")
        }

        let authParam = credential.queryParameter

        // 1. Fetch game achievement schema (display names, descriptions, icons, `internal_key`).
        // `IPlayerService/GetGameAchievements/v1/` works seamlessly with QR `access_token` (and even unauthenticated!)
        // and supplies `internal_key` needed to join with `IPlayerService/GetUserAchievements/v1/`.
        struct SchemaDef {
            let apiName: String
            let internalKey: Int?
            let displayName: String
            let description: String?
            let iconURL: String?
        }

        var schemaDefs: [SchemaDef] = []

        do {
            var altComps = URLComponents(string: "https://api.steampowered.com/IPlayerService/GetGameAchievements/v1/")!
            altComps.queryItems = [
                URLQueryItem(name: authParam.name, value: authParam.value),
                URLQueryItem(name: "appid", value: "\(appID)"),
                URLQueryItem(name: "language", value: "english"),
            ]
            var altReq = URLRequest(url: altComps.url!)
            altReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            let altResp = try await sendSanitized(altReq, maxBytes: 4 * 1024 * 1024, context: "Steam game achievements schema")
            let schemaEResultHeader = altResp.headers.first(where: { $0.key.lowercased() == "x-eresult" })?.value
            let schemaEResult = schemaEResultHeader.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if case .accessToken = credential, (altResp.statusCode == 401 || schemaEResult == 27) {
                throw AchievementsError.authenticationFailed("Your Steam QR session expired. Sign in again with a new Steam QR code.")
            }
            guard (200...299).contains(altResp.statusCode) else {
                if case .accessToken = credential {
                    throw AchievementsError.networkFailure("Steam achievements schema returned HTTP \(altResp.statusCode).")
                }
                // For Web API keys, fall through to legacy `ISteamUserStats/GetSchemaForGame/v2/`.
                throw AchievementsError.networkFailure("HTTP \(altResp.statusCode)")
            }
            guard let root = try? JSONSerialization.jsonObject(with: altResp.data) as? [String: Any],
                  let respObj = root["response"] as? [String: Any]
            else {
                throw AchievementsError.invalidResponse("Steam achievement schema response could not be decoded.")
            }
            if let achs = respObj["achievements"] as? [[String: Any]], !achs.isEmpty {
                schemaDefs = achs.compactMap { item in
                    guard let name = item["internal_name"] as? String, !name.isEmpty else { return nil }
                    let display = (item["localized_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name
                    let desc = item["localized_desc"] as? String
                    let iconHash = item["icon"] as? String
                    let iconURL = iconHash.flatMap { h -> String? in
                        guard !h.isEmpty else { return nil }
                        if h.hasPrefix("https://") { return h }
                        return "https://steamcdn-a.akamaihd.net/steamcommunity/public/images/apps/\(appID)/\(h)"
                    }
                    let internalKey: Int? = (item["internal_key"] as? Int)
                        ?? (item["internal_key"] as? NSNumber)?.intValue
                    return SchemaDef(apiName: name, internalKey: internalKey, displayName: display, description: desc, iconURL: iconURL)
                }
            }
        } catch {
            if case .accessToken = credential {
                throw error
            }
        }

        if schemaDefs.isEmpty {
            // Only fall back to legacy `ISteamUserStats/GetSchemaForGame/v2/` when using a Web API key
            // (it rejects `access_token` with HTTP 403).
            guard case .webAPIKey = credential else {
                return 0
            }
            var schemaComps = URLComponents(string: "https://api.steampowered.com/ISteamUserStats/GetSchemaForGame/v2/")!
            schemaComps.queryItems = [
                URLQueryItem(name: authParam.name, value: authParam.value),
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
            schemaDefs = (schemaDecoded.game?.availableGameStats?.achievements ?? []).map { def in
                SchemaDef(
                    apiName: def.name,
                    internalKey: nil,
                    displayName: def.displayName?.isEmpty == false ? def.displayName! : def.name,
                    description: def.description,
                    iconURL: def.icon
                )
            }
        }

        if schemaDefs.isEmpty {
            return 0
        }

        // 2. Fetch player's unlocked achievements & timestamps.
        // - For QR `access_token`: use Valve's modern `IPlayerService/GetUserAchievements/v1/` (joining by
        //   `internal_key` or `internal_name`/`apiname` with exact `unlock_time`), falling back to
        //   `IPlayerService/GetTopAchievementsForGames/v1/`. Never fall through to legacy `ISteamUserStats`
        //   (which rejects `access_token` with HTTP 403).
        // - For Web API `key`: use `ISteamUserStats/GetPlayerAchievements/v1/`.
        var unlockByAPIName: [String: Date] = [:]
        var fetchedUserUnlocks = false

        if case .accessToken = credential {
            var sawPrimaryAccessDenied = false
            var userComps = URLComponents(string: "https://api.steampowered.com/IPlayerService/GetUserAchievements/v1/")!
            userComps.queryItems = [
                URLQueryItem(name: "access_token", value: authParam.value),
                URLQueryItem(name: "steamid", value: trimmedID),
                URLQueryItem(name: "appid", value: "\(appID)"),
            ]
            var userReq = URLRequest(url: userComps.url!)
            userReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            let userResp = try await sendSanitized(userReq, maxBytes: 4 * 1024 * 1024, context: "Steam user achievements endpoint")
            let eResultHeader = userResp.headers.first(where: { $0.key.lowercased() == "x-eresult" })?.value
            let eResult = eResultHeader.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }

            if userResp.statusCode == 401 || eResult == 27 {
                throw AchievementsError.authenticationFailed("Your Steam QR session expired. Sign in again with a new Steam QR code.")
            }
            if userResp.statusCode == 403 || eResult == 15 {
                sawPrimaryAccessDenied = true
            }

            if !sawPrimaryAccessDenied,
               (200...299).contains(userResp.statusCode),
               (eResult == nil || eResult == 1),
               let root = try? JSONSerialization.jsonObject(with: userResp.data) as? [String: Any],
               let respObj = root["response"] as? [String: Any] {
                let apiNameByInternalKey: [Int: String] = Dictionary(
                    schemaDefs.compactMap { def in def.internalKey.map { ($0, def.apiName) } },
                    uniquingKeysWith: { first, _ in first }
                )
                let validAPINames = Set(schemaDefs.map(\.apiName))
                let userAchs = respObj["achievements"] as? [[String: Any]] ?? []
                var unlockedEntryCount = 0
                for item in userAchs {
                    let isUnlocked = (item["unlocked"] as? Bool) ?? ((item["unlocked"] as? Int) == 1)
                    guard isUnlocked else { continue }
                    unlockedEntryCount += 1
                    let resolvedAPIName: String? = {
                        if let key = (item["internal_key"] as? Int) ?? (item["internal_key"] as? NSNumber)?.intValue,
                           let matched = apiNameByInternalKey[key] {
                            return matched
                        }
                        if let name = (item["internal_name"] as? String) ?? (item["apiname"] as? String),
                           validAPINames.contains(name) {
                            return name
                        }
                        return nil
                    }()
                    guard let apiName = resolvedAPIName else { continue }
                    let ts = (item["unlock_time"] as? Int) ?? (item["unlock_time"] as? NSNumber)?.intValue ?? 0
                    if ts > 0 {
                        unlockByAPIName[apiName] = Date(timeIntervalSince1970: TimeInterval(ts))
                    } else {
                        unlockByAPIName[apiName] = Date(timeIntervalSince1970: 1)
                    }
                }
                // Only accept `GetUserAchievements` if there were 0 unlocked entries OR we matched unlocked entries
                // (prevents a silent 0-unlock result if schema omitted `internal_key`).
                if unlockedEntryCount == 0 || !unlockByAPIName.isEmpty {
                    fetchedUserUnlocks = true
                }
            }

            // Secondary `access_token` fallback: `IPlayerService/GetTopAchievementsForGames/v1/`.
            if !fetchedUserUnlocks {
                var topComps = URLComponents(string: "https://api.steampowered.com/IPlayerService/GetTopAchievementsForGames/v1/")!
                topComps.queryItems = [
                    URLQueryItem(name: "access_token", value: authParam.value),
                    URLQueryItem(name: "steamid", value: trimmedID),
                    URLQueryItem(name: "language", value: "english"),
                    URLQueryItem(name: "max_achievements", value: "1000"),
                    URLQueryItem(name: "appids[0]", value: "\(appID)"),
                ]
                var topReq = URLRequest(url: topComps.url!)
                topReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
                let topResp = try await sendSanitized(topReq, maxBytes: 4 * 1024 * 1024, context: "Steam top achievements endpoint")
                let topEResultHeader = topResp.headers.first(where: { $0.key.lowercased() == "x-eresult" })?.value
                let topEResult = topEResultHeader.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
                if topResp.statusCode == 401 || topEResult == 27 || (sawPrimaryAccessDenied && (topResp.statusCode == 403 || topEResult == 15)) {
                    throw AchievementsError.authenticationFailed("Your Steam QR session expired. Sign in again with a new Steam QR code.")
                }
                guard (200...299).contains(topResp.statusCode),
                      let root = try? JSONSerialization.jsonObject(with: topResp.data) as? [String: Any],
                      let respObj = root["response"] as? [String: Any]
                else {
                    throw AchievementsError.networkFailure("Steam achievements could not be loaded right now (HTTP \(topResp.statusCode)).")
                }
                guard let gamesArr = respObj["games"] as? [[String: Any]],
                      let gameObj = gamesArr.first(where: {
                          let returnedAppID = ($0["appid"] as? Int) ?? ($0["appid"] as? NSNumber)?.intValue
                          return returnedAppID == appID
                      })
                else {
                    throw AchievementsError.networkFailure("Steam did not return achievement progress for this game.")
                }
                let topAchs = gameObj["achievements"] as? [[String: Any]] ?? []
                let apiByName = Dictionary(grouping: schemaDefs, by: { $0.displayName.lowercased() })
                for item in topAchs {
                    let title = (item["name"] as? String ?? "").lowercased()
                    let icon = item["icon"] as? String
                    let matched: SchemaDef? = apiByName[title]?.first { def in
                        guard let icon, !icon.isEmpty, let defIcon = def.iconURL else { return true }
                        return defIcon.hasSuffix(icon)
                    } ?? apiByName[title]?.first
                    if let matched {
                        unlockByAPIName[matched.apiName] = Date(timeIntervalSince1970: 1)
                    }
                }
                if !topAchs.isEmpty && unlockByAPIName.isEmpty {
                    throw AchievementsError.networkFailure("Steam returned unlocked achievements that could not be matched to game metadata.")
                }
                fetchedUserUnlocks = true
            }
        }

        if !fetchedUserUnlocks {
            guard case .webAPIKey = credential else {
                throw AchievementsError.networkFailure("Could not fetch Steam achievements for this title.")
            }
            var playerComps = URLComponents(string: "https://api.steampowered.com/ISteamUserStats/GetPlayerAchievements/v1/")!
            playerComps.queryItems = [
                URLQueryItem(name: authParam.name, value: authParam.value),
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

            for item in stats.achievements ?? [] where item.achieved == 1 {
                if let ts = item.unlocktime, ts > 0 {
                    unlockByAPIName[item.apiname] = Date(timeIntervalSince1970: TimeInterval(ts))
                } else {
                    // Stable deterministic sentinel when Steam omits unlocktime (never jumps to top on resync!).
                    unlockByAPIName[item.apiname] = Date(timeIntervalSince1970: 1)
                }
            }
        }

        let records: [AchievementRecord] = schemaDefs.map { def in
            AchievementRecord(
                gameSyncID: game.syncID,
                gameID: game.id,
                provider: .steam,
                accountID: trimmedID,
                externalID: def.apiName,
                title: def.displayName,
                description: def.description,
                iconURL: def.iconURL,
                points: 0,
                unlockedAt: unlockByAPIName[def.apiName],
                hardcoreUnlockedAt: nil,
                updatedAt: now
            )
        }

        try await repository.upsertAchievements(records, now: now)
        return records.count
    }

    // MARK: - RetroAchievements ROM Identification & Progress Sync (Works with cheevos_token alone OR Web API Key!)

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
              !username.isEmpty else {
            throw AchievementsError.missingCredentials("Sign in to RetroAchievements to sync retro achievements.")
        }
        let webAPIKey = try? secretStore.secret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        let cheevosToken = try? secretStore.secret(forAccount: KeychainAccount.retroAchievementsToken)
        let hasWebAPIKey = (webAPIKey?.isEmpty == false)
        let hasToken = (cheevosToken?.isEmpty == false)
        guard hasWebAPIKey || hasToken else {
            throw AchievementsError.missingCredentials("Sign in to RetroAchievements with your username and password to sync achievements.")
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

        let stableGameSyncID = SyncIDGenerator.uuidV5(for: canonicalKey)

        // 3A. If Web API key is present, use `API_GetGameInfoAndUserProgress.php` for exact earn timestamps.
        if let webAPIKey, !webAPIKey.isEmpty {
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

        // 3B. Zero-API-key path using ONLY `cheevos_token` (`dorequest.php?r=patch` + `r=unlocks`)!
        guard let token = cheevosToken, !token.isEmpty else { return (0, promoted) }

        var patchComps = URLComponents(string: "https://retroachievements.org/dorequest.php")!
        patchComps.queryItems = [
            URLQueryItem(name: "r", value: "patch"),
            URLQueryItem(name: "u", value: username),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "g", value: "\(raGameID)"),
        ]
        var patchReq = URLRequest(url: patchComps.url!)
        patchReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let patchResp = try await sendSanitized(patchReq, maxBytes: 4 * 1024 * 1024, context: "RetroAchievements patch endpoint")
        guard (200...299).contains(patchResp.statusCode) else {
            throw AchievementsError.networkFailure("RetroAchievements patch endpoint returned HTTP \(patchResp.statusCode).")
        }

        struct RAPatchAch: Decodable {
            let ID: Int
            let Title: String
            let Description: String?
            let Points: Int?
            let BadgeName: String?
            let Flags: Int?
        }
        struct RAPatchData: Decodable {
            let Achievements: [RAPatchAch]?
        }
        struct RAPatchRoot: Decodable {
            let Success: Bool?
            let Error: String?
            let PatchData: RAPatchData?
        }

        let patchDecoded: RAPatchRoot
        do {
            patchDecoded = try JSONDecoder().decode(RAPatchRoot.self, from: patchResp.data)
        } catch {
            throw AchievementsError.invalidResponse("RetroAchievements patch response could not be decoded.")
        }
        guard patchDecoded.Success != false else {
            let reason = patchDecoded.Error ?? "RetroAchievements rejected your session token. Please sign in again."
            throw AchievementsError.authenticationFailed(reason)
        }
        // Only official core achievements (`Flags == 3` or omitted), excluding RAWeb's synthetic
        // `Achievement::CLIENT_WARNING_ID` (101000001 — "Warning: Unknown Emulator").
        let clientWarningID = 101_000_001
        let patchAchs = (patchDecoded.PatchData?.Achievements ?? []).filter {
            ($0.Flags ?? 3) == 3 && $0.ID != clientWarningID
        }
        if patchAchs.isEmpty {
            return (0, promoted)
        }

        func fetchUnlockIDs(hardcore: Bool) async throws -> Set<Int> {
            var comps = URLComponents(string: "https://retroachievements.org/dorequest.php")!
            comps.queryItems = [
                URLQueryItem(name: "r", value: "unlocks"),
                URLQueryItem(name: "u", value: username),
                URLQueryItem(name: "t", value: token),
                URLQueryItem(name: "g", value: "\(raGameID)"),
                URLQueryItem(name: "h", value: hardcore ? "1" : "0"),
            ]
            var req = URLRequest(url: comps.url!)
            req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            let resp = try await sendSanitized(req, maxBytes: 512 * 1024, context: "RetroAchievements unlocks")
            guard (200...299).contains(resp.statusCode) else {
                throw AchievementsError.networkFailure("RetroAchievements unlocks endpoint returned HTTP \(resp.statusCode).")
            }
            struct UnlocksRoot: Decodable {
                let Success: Bool?
                let Error: String?
                let UserUnlocks: [Int]?
            }
            let decoded: UnlocksRoot
            do {
                decoded = try JSONDecoder().decode(UnlocksRoot.self, from: resp.data)
            } catch {
                throw AchievementsError.invalidResponse("RetroAchievements unlocks response could not be decoded.")
            }
            guard decoded.Success != false else {
                let reason = decoded.Error ?? "RetroAchievements rejected your session token. Please sign in again."
                throw AchievementsError.authenticationFailed(reason)
            }
            return Set((decoded.UserUnlocks ?? []).filter { $0 != clientWarningID })
        }

        let hardcoreIDs = try await fetchUnlockIDs(hardcore: true)
        let softcoreIDs = try await fetchUnlockIDs(hardcore: false)
        // Deterministic sentinel date so token-only resyncs don't jump timestamps to top on every sync.
        let unlockedSentinel = Date(timeIntervalSince1970: 1)

        let records: [AchievementRecord] = patchAchs.map { item in
            let iconURL = item.BadgeName.flatMap { badge -> String? in
                guard !badge.isEmpty else { return nil }
                return "https://media.retroachievements.org/Badge/\(badge).png"
            }
            let isHC = hardcoreIDs.contains(item.ID)
            let isSC = isHC || softcoreIDs.contains(item.ID)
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
                unlockedAt: isSC ? unlockedSentinel : nil,
                hardcoreUnlockedAt: isHC ? unlockedSentinel : nil,
                updatedAt: now
            )
        }

        try await repository.upsertAchievements(records, now: now)
        return (records.count, promoted)
    }

    // MARK: - Single Game Sync & Unified Sync All

    public struct SingleGameSyncOutcome: Sendable, Equatable {
        public let upserted: Int
        public let errorMessage: String?
        public let sessionExpired: Bool

        public init(upserted: Int, errorMessage: String? = nil, sessionExpired: Bool = false) {
            self.upserted = upserted
            self.errorMessage = errorMessage
            self.sessionExpired = sessionExpired
        }
    }

    public func syncSingleGameDetailed(
        _ libraryGame: LibraryGame,
        steamID64: String,
        now: Date = Date()
    ) async -> SingleGameSyncOutcome {
        do {
            if libraryGame.game.source == .steam && libraryGame.game.steamAppID != nil {
                let count = try await syncSteamAchievements(for: libraryGame.game, steamID64: steamID64, now: now)
                return SingleGameSyncOutcome(upserted: count)
            }
            if libraryGame.game.source == .rom && RetroAchievementsHasher.supports(system: libraryGame.game.platformSystem) {
                let res = try await syncRetroAchievements(for: libraryGame, now: now)
                return SingleGameSyncOutcome(upserted: res.upserted)
            }
            return SingleGameSyncOutcome(upserted: 0)
        } catch let err as AchievementsError {
            let expired: Bool = {
                if case .authenticationFailed = err { return libraryGame.game.source == .steam }
                return false
            }()
            return SingleGameSyncOutcome(upserted: 0, errorMessage: err.localizedDescription, sessionExpired: expired)
        } catch {
            return SingleGameSyncOutcome(upserted: 0, errorMessage: error.localizedDescription)
        }
    }

    public func syncSingleGame(
        _ libraryGame: LibraryGame,
        steamID64: String,
        now: Date = Date()
    ) async -> Int {
        await syncSingleGameDetailed(libraryGame, steamID64: steamID64, now: now).upserted
    }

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

        let trimmedSteamID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        let steamCredResolution: SteamCredentialResolution = trimmedSteamID.isEmpty
            ? .notSignedIn
            : await resolveSteamCredentialResult(steamID64: trimmedSteamID)
        switch steamCredResolution {
        case .available:
            // Prioritize installed or played Steam titles so large libraries with hundreds of unplayed
            // backlog games don't stall on sign-in (unplayed titles still sync on demand in Game Details).
            let eligibleSteamGames = games.filter {
                $0.game.source == .steam && $0.game.steamAppID != nil
                    && ($0.isInstalled || $0.combinedPlaytimeSeconds > 0 || $0.game.isFavorite)
            }
            // Sync in bounded batches of 4 so 20-100 played Steam titles complete in seconds without flooding Valve.
            var idx = 0
            while idx < eligibleSteamGames.count {
                let end = min(idx + 4, eligibleSteamGames.count)
                let slice = Array(eligibleSteamGames[idx..<end])
                idx = end
                let batchResults = await withTaskGroup(of: (Int, String?).self) { group in
                    for game in slice {
                        group.addTask {
                            do {
                                let count = try await self.syncSteamAchievements(for: game.game, steamID64: steamID64, now: now)
                                return (count, nil)
                            } catch {
                                return (0, "\(game.game.title): \(error.localizedDescription)")
                            }
                        }
                    }
                    var results: [(Int, String?)] = []
                    for await res in group { results.append(res) }
                    return results
                }
                for (count, warning) in batchResults {
                    if count > 0 {
                        steamSynced += 1
                        totalUpserted += count
                    }
                    if let warning {
                        warnings.append(warning)
                    }
                }
            }
            try? await repository.updateSyncState(providerID: "achievements.steam", syncedAt: now)
        case .sessionExpired:
            warnings.append("Steam QR session expired. Sign in again with Steam QR to resume syncing Steam achievements.")
        case let .temporarilyUnavailable(reason):
            warnings.append(reason)
        case .notSignedIn:
            break
        }

        let hasRAUser = secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsUsername)
        let hasRATokenOrKey = secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsToken)
            || secretStore.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        if hasRAUser && hasRATokenOrKey {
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

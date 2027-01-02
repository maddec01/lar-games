import Foundation

public struct SteamOwnedGame: Sendable, Equatable {
    public let appID: Int
    public let title: String
    public let playtimeSeconds: Int
    public let lastPlayedAt: Date?

    public init(appID: Int, title: String, playtimeSeconds: Int, lastPlayedAt: Date? = nil) {
        self.appID = appID
        self.title = title
        self.playtimeSeconds = playtimeSeconds
        self.lastPlayedAt = lastPlayedAt
    }
}

public enum SteamAuthCredential: Sendable, Equatable {
    case accessToken(String)
    case webAPIKey(String)

    public var queryParameter: (name: String, value: String) {
        switch self {
        case let .accessToken(token): return ("access_token", token)
        case let .webAPIKey(key): return ("key", key)
        }
    }
}

public struct SteamQRChallenge: Sendable, Equatable {
    public let clientID: String
    public let requestID: String
    public let challengeURL: String
    public let pollIntervalSeconds: Double

    public init(clientID: String, requestID: String, challengeURL: String, pollIntervalSeconds: Double = 5.0) {
        self.clientID = clientID
        self.requestID = requestID
        self.challengeURL = challengeURL
        self.pollIntervalSeconds = max(2.0, pollIntervalSeconds)
    }
}

public struct SteamAuthTokens: Sendable, Equatable {
    public let steamID64: String
    public let accountName: String
    public let accessToken: String
    public let refreshToken: String

    public init(steamID64: String, accountName: String, accessToken: String, refreshToken: String) {
        self.steamID64 = steamID64
        self.accountName = accountName
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }
}

public enum SteamQRPollOutcome: Sendable, Equatable {
    case pending(updatedChallenge: SteamQRChallenge?)
    case scannedAwaitingApproval(updatedChallenge: SteamQRChallenge?)
    case completed(SteamAuthTokens)
    case expired
}

public struct LocalSteamUserHint: Sendable, Equatable, Identifiable {
    public var id: String { steamID64 }
    public let steamID64: String
    public let accountName: String
    public let personaName: String
    public let isMostRecent: Bool

    public init(steamID64: String, accountName: String, personaName: String, isMostRecent: Bool) {
        self.steamID64 = steamID64
        self.accountName = accountName
        self.personaName = personaName
        self.isMostRecent = isMostRecent
    }
}

public enum SteamAuthError: Error, LocalizedError, Sendable {
    case invalidResponse(String)
    case rejected(String)
    case expired

    public var errorDescription: String? {
        switch self {
        case let .invalidResponse(msg): return msg
        case let .rejected(msg): return msg
        case .expired: return "The Steam QR code expired. Request a new code to sign in."
        }
    }
}

public struct SteamPlatformSupport: Sendable, Equatable {
    public let supportsMacOS: Bool
    public let supportsWindows: Bool

    public init(supportsMacOS: Bool, supportsWindows: Bool) {
        self.supportsMacOS = supportsMacOS
        self.supportsWindows = supportsWindows
    }

    public var buildVariants: [BuildVariant] {
        var result: [BuildVariant] = []
        if supportsMacOS { result.append(.macOS) }
        if supportsWindows { result.append(.windows) }
        return result
    }
}

/// First-party Valve Steam Web API, Native QR Authentication (`IAuthenticationService`), & Store `appdetails` client
/// (zero third-party proxies, zero `config.vdf` hacks).
/// Uses the same guarded HTTPS client (`URLSessionArtworkHTTPClient` / `ArtworkHTTPClient`).
public actor SteamWebAPIClient {
    private let httpClient: any ArtworkHTTPClient
    private var platformCache: [Int: SteamPlatformSupport] = [:]
    private var lastStoreQueryAt: Date = .distantPast

    public init(httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient()) {
        self.httpClient = httpClient
    }

    // MARK: - Native Steam QR Code Authentication (Zero API Key Needed)

    /// Starts a first-party Steam Mobile App QR login session via Valve's `IAuthenticationService/BeginAuthSessionViaQR/v1/`.
    public func beginQRAuthSession(deviceName: String = "Lar Games (macOS)") async throws -> SteamQRChallenge {
        guard let url = URL(string: "https://api.steampowered.com/IAuthenticationService/BeginAuthSessionViaQR/v1/") else {
            throw SteamAuthError.invalidResponse("Couldn't connect to Steam. Try again later.")
        }
        // Request `k_EAuthTokenPlatformType_MobileApp` (3) so Valve permits silent access-token refresh via
        // `IAuthenticationService/GenerateAccessTokenForApp/v1/` (WebBrowser tokens return AccessDenied on refresh).
        let payload: [String: Any] = [
            "device_friendly_name": deviceName,
            "platform_type": 3,
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload)
        let jsonString = String(decoding: jsonData, as: UTF8.self)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(ScreenScraperArtworkProvider.formEncode([("input_json", jsonString)]).utf8)

        let resp = try await httpClient.send(req, maxBytes: 256 * 1024)
        guard (200..<300).contains(resp.statusCode) else {
            throw SteamAuthError.rejected("Couldn't connect to Steam. Try again later.")
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let body = root["response"] as? [String: Any],
              let clientID = Self.stringifiedID(body["client_id"]),
              let requestID = body["request_id"] as? String, !requestID.isEmpty,
              let challengeURL = body["challenge_url"] as? String, !challengeURL.isEmpty
        else {
            throw SteamAuthError.invalidResponse("Couldn't create a Steam QR code. Try again.")
        }
        let interval = (body["interval"] as? Double) ?? Double((body["interval"] as? Int) ?? 5)
        return SteamQRChallenge(
            clientID: clientID,
            requestID: requestID,
            challengeURL: challengeURL,
            pollIntervalSeconds: interval
        )
    }

    /// Polls `IAuthenticationService/PollAuthSessionStatus/v1/` once while the QR sign-in sheet is open.
    public func pollQRAuthSession(challenge: SteamQRChallenge) async throws -> SteamQRPollOutcome {
        guard let url = URL(string: "https://api.steampowered.com/IAuthenticationService/PollAuthSessionStatus/v1/") else {
            throw SteamAuthError.invalidResponse("Couldn't connect to Steam. Try again later.")
        }
        // Proto3 JSON encodes `uint64` (`client_id`) strictly as a string. Sending it as a JSON number
        // overflows signed 64-bit parsing on Valve's server whenever bit 63 is set (~50% of all QR codes),
        // causing `x-eresult=9` (FileNotFound / instant expiration) on the very first poll!
        let payload: [String: Any] = [
            "client_id": challenge.clientID,
            "request_id": challenge.requestID,
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        let jsonString = String(decoding: jsonData, as: UTF8.self)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(ScreenScraperArtworkProvider.formEncode([("input_json", jsonString)]).utf8)

        let resp = try await httpClient.send(req, maxBytes: 256 * 1024)
        if resp.statusCode == 400 || resp.statusCode == 401 || resp.statusCode == 410 {
            return .expired
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw SteamAuthError.rejected("Couldn't check Steam sign-in status. Try again.")
        }
        // Check Valve's `X-eresult` header for explicit expired/invalid challenge codes (8=InvalidParam, 9=FileNotFound, 27=Expired, 42=NoMatch).
        if let eResult = Self.parseEResult(from: resp.headers),
           [8, 9, 27, 42].contains(eResult) {
            return .expired
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let body = root["response"] as? [String: Any]
        else {
            throw SteamAuthError.invalidResponse("Couldn't read Steam's sign-in response. Try again.")
        }

        if let refreshToken = body["refresh_token"] as? String, !refreshToken.isEmpty {
            let directAccess = (body["access_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let steamID = Self.parseSteamID64FromJWT(refreshToken)
                ?? directAccess.flatMap(Self.parseSteamID64FromJWT)
                ?? ""
            guard !steamID.isEmpty else {
                throw SteamAuthError.invalidResponse("Couldn't complete Steam sign-in. Try again.")
            }
            let effectiveAccessToken: String
            let effectiveRefreshToken: String
            if let directAccess {
                effectiveAccessToken = directAccess
                effectiveRefreshToken = refreshToken
            } else {
                // Steam sometimes returns only `refresh_token` on QR confirmation; immediately exchange it for `access_token`.
                let refreshed = try await refreshAccessToken(steamID64: steamID, refreshToken: refreshToken)
                effectiveAccessToken = refreshed.accessToken
                effectiveRefreshToken = refreshed.rotatedRefreshToken ?? refreshToken
            }
            let accountName = (body["account_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Steam User"
            return .completed(SteamAuthTokens(
                steamID64: steamID,
                accountName: accountName,
                accessToken: effectiveAccessToken,
                refreshToken: effectiveRefreshToken
            ))
        }

        let hadRemoteInteraction = (body["had_remote_interaction"] as? Bool) ?? false
        let newClientID = Self.stringifiedID(body["new_client_id"])
        let newChallengeURL = (body["new_challenge_url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let updatedChallenge: SteamQRChallenge? = (newClientID != nil || newChallengeURL != nil)
            ? SteamQRChallenge(
                clientID: newClientID ?? challenge.clientID,
                requestID: challenge.requestID,
                challengeURL: newChallengeURL ?? challenge.challengeURL,
                pollIntervalSeconds: challenge.pollIntervalSeconds
            )
            : nil

        if hadRemoteInteraction {
            return .scannedAwaitingApproval(updatedChallenge: updatedChallenge)
        }
        // An empty `response: {}` on HTTP 200 means the user has not confirmed the QR code yet.
        return .pending(updatedChallenge: updatedChallenge)
    }

    /// Exchanges a stored Steam `refresh_token` for a fresh short-lived `access_token` via Valve's official API.
    public func refreshAccessToken(steamID64: String, refreshToken: String) async throws -> (accessToken: String, rotatedRefreshToken: String?) {
        guard let url = URL(string: "https://api.steampowered.com/IAuthenticationService/GenerateAccessTokenForApp/v1/") else {
            throw SteamAuthError.invalidResponse("Couldn't connect to Steam. Try again later.")
        }
        // Proto3 JSON encodes `fixed64` (`steamid`) strictly as a string.
        let payload: [String: Any] = [
            "refresh_token": refreshToken,
            "steamid": steamID64,
            "renewal_type": 1,
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        let jsonString = String(decoding: jsonData, as: UTF8.self)

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.httpBody = Data(ScreenScraperArtworkProvider.formEncode([("input_json", jsonString)]).utf8)

        let resp = try await httpClient.send(req, maxBytes: 256 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 {
            throw SteamAuthError.expired
        }
        guard (200..<300).contains(resp.statusCode) else {
            throw SteamAuthError.rejected("Couldn't refresh your Steam session right now. Try again shortly.")
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let body = root["response"] as? [String: Any],
              let accessToken = body["access_token"] as? String, !accessToken.isEmpty
        else {
            if let eresult = Self.parseEResult(from: resp.headers),
               [16, 20, 35, 48, 84, 105].contains(eresult) {
                throw SteamAuthError.rejected("Steam is temporarily unavailable. Try again shortly.")
            }
            throw SteamAuthError.expired
        }
        let rotated = (body["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (accessToken, rotated)
    }

    private static func parseEResult(from headers: [String: String]) -> Int? {
        guard let raw = headers.first(where: { $0.key.lowercased() == "x-eresult" })?.value else {
            return nil
        }
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Extracts the 64-bit SteamID from the `sub` claim of a Steam JWT (`header.payload.signature`).
    public nonisolated static func parseSteamID64FromJWT(_ jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 {
            base64 += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        if let sub = json["sub"] as? String, !sub.isEmpty {
            return sub
        }
        if let subNum = json["sub"] as? NSNumber {
            return subNum.stringValue
        }
        return nil
    }

    /// Checks whether a Steam JWT `exp` claim is expired (or within `leewaySeconds` of expiring).
    /// Fails closed (`true`) when the token is malformed or lacks an `exp` claim so refresh is attempted.
    public nonisolated static func isJWTExpired(_ jwt: String, leewaySeconds: TimeInterval = 120, now: Date = Date()) -> Bool {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return true }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = base64.count % 4
        if rem > 0 {
            base64 += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = (json["exp"] as? Double) ?? (json["exp"] as? Int).map(Double.init)
        else { return true }
        return Date(timeIntervalSince1970: exp) <= now.addingTimeInterval(leewaySeconds)
    }

    /// Read-only inspection of macOS Steam's `config/loginusers.vdf` (NEVER mutates any Steam file
    /// and never touches `config.vdf`) to show a helpful local account hint during setup.
    public nonisolated static func detectLocalSteamUsers(
        steamRoot: URL = SteamLibraryScanner.standardSteamRoot()
    ) -> [LocalSteamUserHint] {
        let url = steamRoot.appendingPathComponent("config/loginusers.vdf", isDirectory: false)
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let parsed = try? VDFParser.parse(text),
              let users = (parsed["users"] ?? parsed["Users"])?.objectValue
        else { return [] }

        var results: [LocalSteamUserHint] = []
        for (steamID, node) in users {
            guard steamID.allSatisfy(\.isNumber), steamID.count >= 16 else { continue }
            let accountName = node["AccountName"]?.stringValue ?? ""
            let personaName = node["PersonaName"]?.stringValue ?? accountName
            let mostRecent = (node["MostRecent"]?.stringValue == "1")
            results.append(LocalSteamUserHint(
                steamID64: steamID,
                accountName: accountName.isEmpty ? personaName : accountName,
                personaName: personaName.isEmpty ? steamID : personaName,
                isMostRecent: mostRecent
            ))
        }
        return results.sorted { lhs, rhs in
            if lhs.isMostRecent != rhs.isMostRecent { return lhs.isMostRecent }
            return lhs.personaName.localizedCaseInsensitiveCompare(rhs.personaName) == .orderedAscending
        }
    }

    private static func stringifiedID(_ value: Any?) -> String? {
        if let s = value as? String, !s.isEmpty { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    /// Queries `IPlayerService/GetOwnedGames/v1/` for owned titles + playtime baselines using either
    /// a QR-authenticated `access_token` or a Keychain-stored Steam Web API key.
    public func fetchOwnedGames(steamID64: String, credential: SteamAuthCredential) async throws -> [SteamOwnedGame] {
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        let authParam = credential.queryParameter
        let trimmedSecret = authParam.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedSecret.isEmpty else { return [] }

        var comps = URLComponents(string: "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/")
        comps?.percentEncodedQuery = ScreenScraperArtworkProvider.formEncode([
            (authParam.name, trimmedSecret),
            ("steamid", trimmedID),
            ("include_appinfo", "1"),
            ("include_played_free_games", "1"),
            ("include_free_sub", "1"),
            ("format", "json"),
        ])
        guard let url = comps?.url else { return [] }

        let resp: ArtworkHTTPResponse
        do {
            resp = try await httpClient.send(URLRequest(url: url), maxBytes: 12 * 1024 * 1024)
        } catch {
            throw SteamAuthError.rejected("Couldn't connect to Steam. Check your internet connection and try again.")
        }
        guard (200..<300).contains(resp.statusCode) else {
            if resp.statusCode == 401 || resp.statusCode == 403 {
                throw SteamAuthError.expired
            }
            throw SteamAuthError.rejected("Couldn't load your Steam library right now. Try again later.")
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let games = response["games"] as? [[String: Any]]
        else { return [] }

        return games.compactMap { entry in
            guard let appID = entry["appid"] as? Int,
                  let name = entry["name"] as? String,
                  !name.isEmpty
            else { return nil }
            let minutes = (entry["playtime_forever"] as? Int) ?? 0
            let lastPlayedEpoch = (entry["rtime_last_played"] as? Int) ?? 0
            let lastPlayed = lastPlayedEpoch > 0 ? Date(timeIntervalSince1970: TimeInterval(lastPlayedEpoch)) : nil
            return SteamOwnedGame(
                appID: appID,
                title: name,
                playtimeSeconds: max(0, minutes * 60),
                lastPlayedAt: lastPlayed
            )
        }
    }

    /// Backwards-compatible overload using a Steam Web API key.
    public func fetchOwnedGames(steamID64: String, apiKey: String) async throws -> [SteamOwnedGame] {
        try await fetchOwnedGames(steamID64: steamID64, credential: .webAPIKey(apiKey))
    }

    /// Lazily fetches single-app platform availability (`mac` vs `windows`) from Valve's first-party Store API
    /// (`https://store.steampowered.com/api/appdetails?appids=<appID>&filters=platforms`, zero API key required),
    /// with in-memory caching and gentle throttling so bulk requests never trigger Valve rate limits.
    public func fetchPlatformAvailability(appID: Int, minIntervalSeconds: TimeInterval = 0.35) async throws -> SteamPlatformSupport? {
        if let cached = platformCache[appID] {
            return cached
        }
        let elapsed = Date().timeIntervalSince(lastStoreQueryAt)
        if elapsed < minIntervalSeconds && minIntervalSeconds > 0 {
            try? await Task.sleep(for: .milliseconds(Int((minIntervalSeconds - elapsed) * 1000)))
        }
        lastStoreQueryAt = Date()

        guard let url = URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appID)&filters=platforms") else {
            return nil
        }
        let resp = try await httpClient.send(URLRequest(url: url), maxBytes: 256 * 1024)
        guard (200..<300).contains(resp.statusCode) else {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let appObj = root["\(appID)"] as? [String: Any],
              (appObj["success"] as? Bool) == true,
              let data = appObj["data"] as? [String: Any],
              let platforms = data["platforms"] as? [String: Any]
        else { return nil }

        let support = SteamPlatformSupport(
            supportsMacOS: (platforms["mac"] as? Bool) ?? false,
            supportsWindows: (platforms["windows"] as? Bool) ?? false
        )
        platformCache[appID] = support
        return support
    }
}

/// Managed ARM64 `DepotDownloader` wrapper (`docs/ARCHITECTURE.md` §2):
/// - Uses `-os windows` / `-os macos`, `-remember-password`, and interactive `-qr` login (never passes passwords in argv!).
/// - Routes child-only `HOME` strictly inside app-private `0700` `SteamSession/` so .NET `IsolatedStorage` never pollutes `~`.
/// - Writes depots strictly into `~/Library/Application Support/Lar Games/Library/Steam/<appId>/<os>/` (`install_owner = lar`).
public struct DepotDownloaderInstaller: Sendable {
    public let depotDownloaderPath: String
    public let paths: LarGamesPaths

    public init(depotDownloaderPath: String, paths: LarGamesPaths = .defaultLocal()) {
        self.depotDownloaderPath = depotDownloaderPath
        self.paths = paths
    }

    public struct ProcessSpec: Sendable, Equatable {
        public let executableURL: URL
        public let arguments: [String]
        public let environment: [String: String]
        public let installDirectory: URL
        public let steamSessionDirectory: URL
    }

    /// Builds the isolated `DepotDownloader` command spec (pure & testable without launching network downloads).
    public func prepareProcessSpec(appID: Int, buildVariant: BuildVariant) throws -> ProcessSpec {
        let fm = FileManager.default
        let sessionDir = paths.steamSessionDirectory
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDir.path)

        let osFlag: String = (buildVariant == .windows) ? "windows" : "macos"
        let installDir = paths.managedLibraryDirectory
            .appendingPathComponent("Steam/\(appID)/\(osFlag)", isDirectory: true)
        do {
            try ConfigFileWriter.ensureStorageAvailable(paths)
            try ConfigFileWriter.ensureContainedDirectory(installDir, inside: paths.dataRoot)
        } catch {
            throw RunnerError.installFailed(error.localizedDescription)
        }

        var env = ProcessInfo.processInfo.environment
        // Isolate .NET IsolatedStorage session credentials strictly inside app-private 0700 directory.
        env["HOME"] = sessionDir.path
        env["XDG_CONFIG_HOME"] = sessionDir.appendingPathComponent(".config").path
        env["XDG_DATA_HOME"] = sessionDir.appendingPathComponent(".local/share").path

        let args = [
            "-app", "\(appID)",
            "-os", osFlag,
            "-dir", installDir.path,
            "-remember-password",
            "-qr",
        ]

        return ProcessSpec(
            executableURL: URL(fileURLWithPath: depotDownloaderPath),
            arguments: args,
            environment: env,
            installDirectory: installDir,
            steamSessionDirectory: sessionDir
        )
    }

    /// Runs `DepotDownloader` in a child process streaming progress lines, supporting task cancellation.
    public func installDepot(
        appID: Int,
        gameID: String,
        title: String,
        buildVariant: BuildVariant,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        try Task.checkCancellation()
        let spec = try prepareProcessSpec(appID: appID, buildVariant: buildVariant)
        guard FileManager.default.isExecutableFile(atPath: spec.executableURL.path) else {
            throw RunnerError.runtimeUnavailable("Windows Steam Downloader is missing. Reinstall it in Runtimes & Updates.")
        }

        let proc = Process()
        proc.executableURL = spec.executableURL
        proc.arguments = spec.arguments
        proc.environment = spec.environment
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        let stateLock = NSLock()
        final class StreamBox: @unchecked Sendable {
            var resumed = false
            var cancelled = false
            var started = false
            var utf8Buffer = Data()
        }
        let box = StreamBox()

        try Task.checkCancellation()

        let emitCompleteLines: @Sendable (Data, Bool) -> Void = { chunk, flushAll in
            var linesToEmit: [String] = []
            stateLock.withLock {
                if !chunk.isEmpty {
                    box.utf8Buffer.append(chunk)
                }
                while let nlIdx = box.utf8Buffer.firstIndex(of: 0x0A) {
                    let lineData = box.utf8Buffer[box.utf8Buffer.startIndex..<nlIdx]
                    box.utf8Buffer.removeSubrange(box.utf8Buffer.startIndex...nlIdx)
                    let decoded = String(decoding: lineData, as: UTF8.self)
                        .replacingOccurrences(of: "\r", with: "")
                    linesToEmit.append(decoded)
                }
                if flushAll && !box.utf8Buffer.isEmpty {
                    let decoded = String(decoding: box.utf8Buffer, as: UTF8.self)
                        .replacingOccurrences(of: "\r", with: "")
                    box.utf8Buffer.removeAll()
                    linesToEmit.append(decoded)
                }
            }
            for line in linesToEmit {
                let cleaned = DepotQRParser.strippingANSI(line)
                let summary = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayMessage: String
                if DepotQRParser.isQRLine(cleaned) {
                    displayMessage = "Waiting for Steam Mobile App QR confirmation…"
                } else if summary.isEmpty {
                    displayMessage = "Downloading \(title)…"
                } else {
                    displayMessage = summary
                }
                progress(InstallProgress(
                    fractionCompleted: nil,
                    message: displayMessage,
                    terminalLine: cleaned
                ))
            }
        }

        let exitStatus: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        emitCompleteLines(Data(), true)
                        return
                    }
                    emitCompleteLines(data, false)
                }
                proc.terminationHandler = { finished in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    let tail = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                    emitCompleteLines(tail, true)
                    let shouldResume = stateLock.withLock {
                        let first = !box.resumed
                        box.resumed = true
                        return first
                    }
                    if shouldResume {
                        continuation.resume(returning: finished.terminationStatus)
                    }
                }

                // Atomically check cancellation before spawning so a pre-cancelled task NEVER runs DepotDownloader!
                let shouldSpawn: Bool = stateLock.withLock {
                    if box.cancelled || Task.isCancelled {
                        box.cancelled = true
                        box.resumed = true
                        return false
                    }
                    box.started = true
                    return true
                }
                guard shouldSpawn else {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: -1)
                    return
                }

                do {
                    try proc.run()
                    // Re-check if `onCancel` raced with `proc.run()`.
                    let cancelledDuringRun = stateLock.withLock { box.cancelled }
                    if cancelledDuringRun && proc.isRunning {
                        proc.terminate()
                    } else {
                        progress(InstallProgress(fractionCompleted: nil, message: "Starting download for \(title)…"))
                    }
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    let shouldResume = stateLock.withLock {
                        let first = !box.resumed
                        box.resumed = true
                        return first
                    }
                    if shouldResume {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            let shouldTerminate = stateLock.withLock { () -> Bool in
                box.cancelled = true
                return box.started
            }
            if shouldTerminate && proc.isRunning {
                proc.terminate()
            }
        }

        if Task.isCancelled || stateLock.withLock({ box.cancelled }) {
            return .cancelled
        }
        guard exitStatus == 0 else {
            throw RunnerError.installFailed("The download didn't finish. Try again, or check Technical Details.")
        }

        let ranked = ExecutableResolver.rankedCandidates(
            in: spec.installDirectory.path,
            variant: buildVariant,
            gameTitle: title
        )
        let installation = GameInstallation(
            gameID: gameID,
            buildVariant: buildVariant,
            installOwner: .lar,
            installPath: spec.installDirectory.path,
            executablePath: ranked.count == 1 ? ranked[0] : nil,
            lastVerifiedAt: Date()
        )
        return .installed(installation)
    }
}

/// Parses Unicode block QR codes emitted by `DepotDownloader -qr` into a clean 2D boolean module matrix
/// (`true` = dark module, `false` = light module) so the macOS UI can render a crisp, dark-on-white
/// scannable QR image regardless of QR version (21×21, 25×25, 29×29, 33×33, 37×37) or Dark/Light appearance.
public enum DepotQRParser: Sendable {
    public struct QRMatrix: Sendable, Equatable {
        public let width: Int
        public let height: Int
        /// Row-major `modules[row][col]` where `true` means dark (black) module.
        public let modules: [[Bool]]

        public init(modules: [[Bool]]) {
            self.modules = modules
            self.height = modules.count
            self.width = modules.first?.count ?? 0
        }
    }

    private static let qrGlyphs: Set<Character> = ["█", "▀", "▄", " "]

    /// Strips ANSI CSI escape sequences (e.g. terminal color/cursor resets) before QR detection or display.
    public static func strippingANSI(_ line: String) -> String {
        guard line.contains("\u{1B}") else { return line }
        var result = ""
        result.reserveCapacity(line.count)
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "\u{1B}" {
                let next = line.index(after: i)
                if next < line.endIndex && line[next] == "[" {
                    var j = line.index(after: next)
                    while j < line.endIndex {
                        let scalar = line[j].unicodeScalars.first?.value ?? 0
                        j = line.index(after: j)
                        if scalar >= 0x40 && scalar <= 0x7E {
                            break
                        }
                    }
                    i = j
                    continue
                }
            }
            result.append(line[i])
            i = line.index(after: i)
        }
        return result
    }

    /// Returns true if a terminal output line consists strictly of QR block glyphs + spaces (with >= 1 block glyph).
    public static func isQRLine(_ line: String) -> Bool {
        let cleaned = strippingANSI(line)
        guard cleaned.count >= 15 else { return false }
        var hasBlock = false
        for ch in cleaned {
            guard qrGlyphs.contains(ch) else { return false }
            if ch != " " { hasBlock = true }
        }
        return hasBlock
    }

    /// Returns true while a QR code has been emitted AND no post-authentication download/progress line
    /// has arrived after the most recent QR block.
    public static func isAwaitingQRSignIn(lines: [String]) -> Bool {
        guard extractQRMatrix(from: lines) != nil else { return false }
        guard let lastQRIndex = lines.lastIndex(where: { isQRLine($0) }) else { return false }
        let trailing = lines.suffix(from: lines.index(after: lastQRIndex))
        let postAuthMarkers = [
            "logged in", "got depot", "downloading", "processing depot",
            "pre-allocating", "validating", "total downloaded", "% "
        ]
        for raw in trailing {
            let lower = strippingANSI(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lower.isEmpty else { continue }
            if postAuthMarkers.contains(where: { lower.contains($0) }) {
                return false
            }
        }
        return true
    }

    /// Extracts the most recent QR block from `lines` (handling both full-block 2-char-wide `██`/`  `
    /// and compact half-block `▀`/`▄`/`█`/` ` encodings, with auto-inversion when white-on-black).
    public static func extractQRMatrix(from lines: [String]) -> QRMatrix? {
        // Collect contiguous runs of lines composed strictly of QR block glyphs + spaces (with at least 1 block glyph).
        var blocks: [[String]] = []
        var current: [String] = []

        for rawLine in lines {
            let line = strippingANSI(rawLine)
            if isQRLine(line) {
                current.append(line)
            } else if !current.isEmpty {
                blocks.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            blocks.append(current)
        }

        guard let rawBlock = blocks.last(where: { $0.count >= 10 }) else {
            return nil
        }

        let usesHalfBlocks = rawBlock.contains { $0.contains("▀") || $0.contains("▄") }
        let maxLen = rawBlock.map(\.count).max() ?? 0
        guard maxLen >= 15 else { return nil }

        // Pad all lines to uniform width.
        let padded = rawBlock.map { line -> [Character] in
            let chars = Array(line)
            if chars.count < maxLen {
                return chars + Array(repeating: " ", count: maxLen - chars.count)
            }
            return chars
        }

        var rows: [[Bool]] = []
        if usesHalfBlocks {
            // Each character encodes 2 vertical modules: top (`█` or `▀`) and bottom (`█` or `▄`).
            for charRow in padded {
                var topRow: [Bool] = []
                var bottomRow: [Bool] = []
                topRow.reserveCapacity(maxLen)
                bottomRow.reserveCapacity(maxLen)
                for ch in charRow {
                    topRow.append(ch == "█" || ch == "▀")
                    bottomRow.append(ch == "█" || ch == "▄")
                }
                rows.append(topRow)
                rows.append(bottomRow)
            }
        } else {
            // Full-block format: detect 2-char horizontal scaling (`██` / `  `) typical of terminal QR printers.
            let isDoubledHorizontally: Bool = {
                guard maxLen % 2 == 0 else { return false }
                for charRow in padded {
                    for i in stride(from: 0, to: maxLen, by: 2) {
                        if charRow[i] != charRow[i + 1] { return false }
                    }
                }
                return true
            }()
            let step = isDoubledHorizontally ? 2 : 1
            for charRow in padded {
                var row: [Bool] = []
                for i in stride(from: 0, to: maxLen, by: step) {
                    row.append(charRow[i] == "█")
                }
                rows.append(row)
            }
        }

        guard let firstRow = rows.first, !firstRow.isEmpty else { return nil }

        // Auto-detect polarity: a QR quiet zone border is light (`false`), whereas `DepotDownloader` on dark
        // terminals often prints light quiet zone using `█` (`true`) so dark modules are spaces (`false`).
        // A normal QR code with zero quiet zone has white separator gaps on top/left/right (~65-72% dark),
        // whereas an inverted QR code with a quiet zone has >= 95% `true` along all of top, left, and right edges!
        let h = rows.count
        let w = firstRow.count
        let topTrue = rows[0].filter { $0 }.count
        let leftTrue = rows.filter { $0[0] }.count
        let rightTrue = rows.filter { $0[w - 1] }.count
        if Double(topTrue) / Double(w) >= 0.95
            && Double(leftTrue) / Double(h) >= 0.95
            && Double(rightTrue) / Double(h) >= 0.95 {
            rows = rows.map { $0.map { !$0 } }
        }

        // Trim any empty outer quiet-zone rows/columns so the renderer applies a clean uniform quiet zone.
        var minY = h
        var maxY = -1
        var minX = w
        var maxX = -1
        for y in 0..<h {
            for x in 0..<w where rows[y][x] {
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if x < minX { minX = x }
                if x > maxX { maxX = x }
            }
        }
        guard minY <= maxY, minX <= maxX else { return nil }
        let cropped = (minY...maxY).map { y in Array(rows[y][minX...maxX]) }
        let cw = cropped[0].count
        let ch = cropped.count
        guard cw >= 15, ch >= 15 else { return nil }
        return QRMatrix(modules: cropped)
    }
}

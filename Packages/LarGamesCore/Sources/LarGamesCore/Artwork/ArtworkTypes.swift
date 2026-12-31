import Foundation

public enum ArtworkProviderID: String, Codable, CaseIterable, Sendable, Identifiable {
    case local = "local"
    case steamCDN = "steam_cdn"
    case libretroThumbnails = "libretro"
    case retroAchievements = "retroachievements"
    case steamGridDB = "steamgriddb"
    case screenScraper = "screenscraper"
    case igdb = "igdb"
    case userCustom = "user_custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .local: return "Local Sources"
        case .steamCDN: return "Steam CDN"
        case .libretroThumbnails: return "Libretro Thumbnails"
        case .retroAchievements: return "RetroAchievements"
        case .steamGridDB: return "SteamGridDB"
        case .screenScraper: return "ScreenScraper"
        case .igdb: return "IGDB (Twitch)"
        case .userCustom: return "Custom Image"
        }
    }

    public var subtitle: String {
        switch self {
        case .local:
            return "Steam library cache & custom grids, ROM sidecars, RetroArch/ES-DE media, embedded PSP/GC art, and macOS app icons."
        case .steamCDN:
            return "Official Steam vertical covers, heroes, logos, and headers (no sign-in required)."
        case .libretroThumbnails:
            return "Community console box art and title screens for emulated systems (no sign-in required)."
        case .retroAchievements:
            return "Console badges and game box art when RetroAchievements is connected."
        case .steamGridDB:
            return "Community grids, heroes, logos, and icons across PC & console games (requires API key)."
        case .screenScraper:
            return "High-resolution retro console box art, wheels, and fanart (requires ScreenScraper developer & user credentials)."
        case .igdb:
            return "Broad cover and backdrop catalog across all platforms (requires Twitch Client ID & Secret)."
        case .userCustom:
            return "User-selected local image override."
        }
    }

    public var requiresCredentials: Bool {
        switch self {
        case .local, .steamCDN, .libretroThumbnails, .userCustom:
            return false
        case .retroAchievements, .steamGridDB, .screenScraper, .igdb:
            return true
        }
    }

    public static var configurableProviders: [ArtworkProviderID] {
        [.local, .steamCDN, .libretroThumbnails, .retroAchievements, .steamGridDB, .screenScraper, .igdb]
    }
}

public struct ArtworkProviderConfig: Codable, Sendable, Equatable, Identifiable {
    public let providerID: ArtworkProviderID
    public var isEnabled: Bool

    public var id: ArtworkProviderID { providerID }

    public init(providerID: ArtworkProviderID, isEnabled: Bool) {
        self.providerID = providerID
        self.isEnabled = isEnabled
    }

    public static let defaultConfigs: [ArtworkProviderConfig] = [
        ArtworkProviderConfig(providerID: .local, isEnabled: true),
        ArtworkProviderConfig(providerID: .steamCDN, isEnabled: true),
        ArtworkProviderConfig(providerID: .libretroThumbnails, isEnabled: true),
        ArtworkProviderConfig(providerID: .retroAchievements, isEnabled: true),
        ArtworkProviderConfig(providerID: .steamGridDB, isEnabled: false),
        ArtworkProviderConfig(providerID: .screenScraper, isEnabled: false),
        ArtworkProviderConfig(providerID: .igdb, isEnabled: false),
    ]

    /// Reconciles stored configs with the canonical provider list so newly added providers appear
    /// without losing the user's custom ordering or toggles.
    public static func reconciled(_ stored: [ArtworkProviderConfig]) -> [ArtworkProviderConfig] {
        var result: [ArtworkProviderConfig] = []
        var seen: Set<ArtworkProviderID> = []
        for item in stored where ArtworkProviderID.configurableProviders.contains(item.providerID) {
            if seen.insert(item.providerID).inserted {
                result.append(item)
            }
        }
        for def in defaultConfigs where seen.insert(def.providerID).inserted {
            result.append(def)
        }
        return result
    }
}

/// Candidate image returned by an `ArtworkProvider` before caching/applying.
public struct ArtworkCandidate: Sendable, Equatable, Identifiable {
    public enum Source: Sendable, Equatable {
        case localFile(String)
        case remoteURL(URL)
        case embeddedData(Data, suggestedExtension: String)
    }

    public let id: String
    public let providerID: ArtworkProviderID
    public let slot: ArtworkSlot
    public let source: Source
    public let previewURL: URL?
    public let label: String
    public let width: Int?
    public let height: Int?

    public init(
        id: String? = nil,
        providerID: ArtworkProviderID,
        slot: ArtworkSlot,
        source: Source,
        previewURL: URL? = nil,
        label: String,
        width: Int? = nil,
        height: Int? = nil
    ) {
        self.providerID = providerID
        self.slot = slot
        self.source = source
        self.previewURL = previewURL
        self.label = label
        self.width = width
        self.height = height
        if let id {
            self.id = id
        } else {
            switch source {
            case let .localFile(path):
                self.id = "\(providerID.rawValue):\(slot.rawValue):file:\(path)"
            case let .remoteURL(url):
                self.id = "\(providerID.rawValue):\(slot.rawValue):url:\(url.absoluteString)"
            case let .embeddedData(_, ext):
                self.id = "\(providerID.rawValue):\(slot.rawValue):embedded:\(label).\(ext)"
            }
        }
    }

    public var sourceReferenceString: String? {
        switch source {
        case let .localFile(path): return path
        case let .remoteURL(url): return Self.sanitizedRemoteReference(url)
        case let .embeddedData(_, ext): return "embedded://\(label).\(ext)"
        }
    }

    /// Strips any query parameters that could contain credentials (passwords, API keys, tokens)
    /// before storing a remote URL reference in SQLite or comparing active selections.
    public static func sanitizedRemoteReference(_ url: URL) -> String {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        if let items = comps.queryItems, !items.isEmpty {
            let sensitiveKeys: Set<String> = [
                "devid", "devpassword", "ssid", "sspassword",
                "api_key", "apikey", "key", "token", "access_token",
                "client_secret", "password", "pass", "secret", "y", "z",
            ]
            let filtered = items.filter { !sensitiveKeys.contains($0.name.lowercased()) }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        comps.fragment = nil
        return comps.url?.absoluteString ?? "\(url.scheme ?? "https")://\(url.host ?? "")\(url.path)"
    }

    /// Strips ALL query and fragment components for safe display in error banners and logs.
    public static func redactedDisplayURL(_ url: URL) -> String {
        var comps = URLComponents()
        comps.scheme = url.scheme
        comps.host = url.host
        comps.port = url.port
        comps.path = url.path
        return comps.string ?? (url.host ?? "redacted-url")
    }
}

public struct ArtworkHTTPResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let data: Data

    public init(statusCode: Int, headers: [String: String] = [:], data: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.data = data
    }

    public func header(_ name: String) -> String? {
        let target = name.lowercased()
        return headers.first { $0.key.lowercased() == target }?.value
    }
}

public enum ArtworkHTTPError: Error, LocalizedError, Sendable {
    case nonHTTPSURL(URL)
    case httpStatus(Int, URL)
    case responseTooLarge(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case let .nonHTTPSURL(url):
            return "Blocked non-HTTPS artwork URL: \(ArtworkCandidate.redactedDisplayURL(url))"
        case let .httpStatus(code, url):
            return "HTTP \(code) from \(url.host ?? ArtworkCandidate.redactedDisplayURL(url))"
        case let .responseTooLarge(limit):
            return "Artwork response exceeded the \(max(1, limit / (1024 * 1024))) MB safety limit."
        case .invalidResponse:
            return "Invalid HTTP response from artwork provider."
        }
    }
}

public protocol ArtworkHTTPClient: Sendable {
    func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse
}

private final class HTTPSRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var blockedURL: URL?

    var rejectedRedirectURL: URL? {
        lock.withLock { blockedURL }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let target = request.url, target.scheme?.lowercased() == "https" else {
            lock.withLock { blockedURL = request.url ?? response.url }
            completionHandler(nil)
            task.cancel()
            return
        }
        // Never forward bearer/client credentials across origins on HTTPS redirects.
        if target.host?.lowercased() != response.url?.host?.lowercased() {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Client-ID")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }
}

public final class URLSessionArtworkHTTPClient: ArtworkHTTPClient, Sendable {
    private let session: URLSession

    public init(timeoutInterval: TimeInterval = 12, configuration: URLSessionConfiguration? = nil) {
        let config = configuration ?? URLSessionConfiguration.ephemeral
        if configuration == nil {
            config.timeoutIntervalForRequest = timeoutInterval
            config.timeoutIntervalForResource = timeoutInterval * 2
            config.httpAdditionalHeaders = [
                "User-Agent": "LarGames/1.0 (+https://github.com/maddec01/lar-games)",
            ]
        }
        self.session = URLSession(configuration: config)
    }

    public func send(_ request: URLRequest, maxBytes: Int = 15 * 1024 * 1024) async throws -> ArtworkHTTPResponse {
        guard let url = request.url, url.scheme?.lowercased() == "https" else {
            throw ArtworkHTTPError.nonHTTPSURL(request.url ?? URL(string: "about:blank")!)
        }

        let isHead = request.httpMethod?.uppercased() == "HEAD"
        let delegate = HTTPSRedirectGuardDelegate()
        let asyncBytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (asyncBytes, response) = try await session.bytes(for: request, delegate: delegate)
        } catch {
            if let blocked = delegate.rejectedRedirectURL {
                throw ArtworkHTTPError.nonHTTPSURL(blocked)
            }
            throw error
        }

        if let blocked = delegate.rejectedRedirectURL {
            throw ArtworkHTTPError.nonHTTPSURL(blocked)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ArtworkHTTPError.invalidResponse
        }
        if let finalURL = http.url, finalURL.scheme?.lowercased() != "https" {
            throw ArtworkHTTPError.nonHTTPSURL(finalURL)
        }
        // RFC 9110 §9.3.2: HEAD responses carry the target resource's full Content-Length while sending
        // zero body bytes, so expectedContentLength must only gate body-bearing methods (GET/POST).
        if !isHead && http.expectedContentLength > Int64(maxBytes) {
            throw ArtworkHTTPError.responseTooLarge(maxBytes)
        }

        var buffer = Data()
        if !isHead && http.expectedContentLength > 0 {
            buffer.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
        }
        for try await byte in asyncBytes {
            if buffer.count >= maxBytes {
                throw ArtworkHTTPError.responseTooLarge(maxBytes)
            }
            buffer.append(byte)
        }

        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k)] = String(describing: v)
        }
        return ArtworkHTTPResponse(statusCode: http.statusCode, headers: headers, data: buffer)
    }
}

public protocol ArtworkProvider: Sendable {
    var providerID: ArtworkProviderID { get }
    func isAvailable(secrets: any SecretStore) -> Bool
    func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate]
}

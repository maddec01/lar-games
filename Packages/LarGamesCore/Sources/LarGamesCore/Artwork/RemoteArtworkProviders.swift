import Foundation

/// Exact Libretro Thumbnails system directory names and filename sanitization rules.
public enum LibretroSystemMapping: Sendable {
    public static func libretroDirectory(for system: PlatformSystem) -> String? {
        switch system {
        case .nintendoSwitch, .nintendoSwitch2: return nil
        case .wiiU: return "Nintendo - Wii U"
        case .psp: return "Sony - PlayStation Portable"
        case .psVita: return "Sony - PlayStation Vita"
        case .ps2: return "Sony - PlayStation 2"
        case .ps3: return "Sony - PlayStation 3"
        case .xbox: return "Microsoft - Xbox"
        case .gameBoy: return "Nintendo - Game Boy"
        case .gameBoyColor: return "Nintendo - Game Boy Color"
        case .gameBoyAdvance: return "Nintendo - Game Boy Advance"
        case .virtualBoy: return "Nintendo - Virtual Boy"
        case .gameCube: return "Nintendo - GameCube"
        case .wii: return "Nintendo - Wii"
        case .snes: return "Nintendo - Super Nintendo Entertainment System"
        case .nes: return "Nintendo - Nintendo Entertainment System"
        case .n64: return "Nintendo - Nintendo 64"
        case .nds: return "Nintendo - Nintendo DS"
        case .n3ds: return "Nintendo - Nintendo 3DS"
        case .psx: return "Sony - PlayStation"
        case .saturn: return "Sega - Saturn"
        case .dreamcast: return "Sega - Dreamcast"
        case .genesis: return "Sega - Mega Drive - Genesis"
        case .segaCD: return "Sega - Mega-CD - Sega CD"
        case .sega32X: return "Sega - 32X"
        case .masterSystem: return "Sega - Master System - Mark III"
        case .gameGear: return "Sega - Game Gear"
        case .pcEngine: return "NEC - PC Engine - TurboGrafx 16"
        case .atari2600: return "Atari - 2600"
        case .atari7800: return "Atari - 7800"
        case .atariLynx: return "Atari - Lynx"
        case .neoGeo: return "SNK - Neo Geo"
        case .neoGeoPocket: return "SNK - Neo Geo Pocket Color"
        case .wonderSwan: return "Bandai - WonderSwan Color"
        case .arcade: return "MAME"
        case .macOS, .windows, .other: return nil
        }
    }

    /// Libretro replaces `&*/:\`<>?\|"` with `_` in thumbnail filenames.
    public static func sanitizeTitle(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "&*/:`<>?\\|\"")
        return title.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
    }
}

/// Zero-login official Valve Steam CDN artwork provider.
public struct SteamCDNArtworkProvider: ArtworkProvider, Sendable {
    public let providerID: ArtworkProviderID = .steamCDN

    public init() {}

    public func isAvailable(secrets: any SecretStore) -> Bool { true }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        guard let appID = game.game.steamAppID else { return [] }
        let base = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)"

        let specs: [(path: String, label: String, w: Int?, h: Int?)] = switch slot {
        case .cover:
            [
                ("library_600x900_2x.jpg", "Vertical Cover (2x)", 600, 900),
                ("library_capsule.jpg", "Library Capsule", 600, 900),
                ("header.jpg", "Header Banner", 460, 215),
                ("capsule_616x353.jpg", "Main Capsule", 616, 353),
            ]
        case .hero:
            [
                ("library_hero_2x.jpg", "Hero Backdrop (2x)", 3840, 1240),
                ("library_hero.jpg", "Hero Backdrop", 1920, 620),
                ("page_bg_generated_v6b.jpg", "Store Backdrop", nil, nil),
            ]
        case .logo:
            [
                ("logo_2x.png", "Title Logo (2x)", nil, nil),
                ("logo.png", "Title Logo", nil, nil),
            ]
        case .icon:
            [
                ("capsule_231x87.jpg", "Small Capsule", 231, 87),
                ("header.jpg", "Header Banner", 460, 215),
            ]
        }

        var results: [ArtworkCandidate] = []
        var firstTransportError: (any Error)?
        for spec in specs {
            guard let url = URL(string: "\(base)/\(spec.path)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            do {
                let resp = try await httpClient.send(req, maxBytes: 64 * 1024)
                if resp.statusCode == 429 || resp.statusCode >= 500 {
                    if firstTransportError == nil {
                        firstTransportError = ArtworkHTTPError.httpStatus(resp.statusCode, url)
                    }
                    continue
                }
                if (200..<300).contains(resp.statusCode),
                   Self.isImageContentType(resp.header("Content-Type")) {
                    results.append(ArtworkCandidate(
                        providerID: .steamCDN,
                        slot: slot,
                        source: .remoteURL(url),
                        previewURL: url,
                        label: spec.label,
                        width: spec.w,
                        height: spec.h
                    ))
                }
            } catch {
                if firstTransportError == nil { firstTransportError = error }
            }
        }
        if results.isEmpty, let err = firstTransportError {
            throw err
        }
        return results
    }

    static func isImageContentType(_ contentType: String?) -> Bool {
        guard let ct = contentType?.lowercased() else { return true }
        return ct.hasPrefix("image/") || ct.contains("octet-stream")
    }
}

/// Zero-login Libretro Thumbnails provider (`thumbnails.libretro.com`) for console & handheld ROMs.
public struct LibretroThumbnailsProvider: ArtworkProvider, Sendable {
    public let providerID: ArtworkProviderID = .libretroThumbnails

    public init() {}

    public func isAvailable(secrets: any SecretStore) -> Bool { true }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        guard game.game.source == .rom,
              let systemDir = LibretroSystemMapping.libretroDirectory(for: game.game.platformSystem)
        else { return [] }

        let categories: [(folder: String, label: String)] = switch slot {
        case .cover: [("Named_Boxarts", "Libretro Boxart")]
        case .hero: [("Named_Snaps", "Libretro Screenshot"), ("Named_Titles", "Libretro Title Screen")]
        case .logo: [("Named_Logos", "Libretro Logo")]
        case .icon: [("Named_Titles", "Libretro Title"), ("Named_Boxarts", "Libretro Boxart")]
        }

        // Preserve original ROM filename stem (which often already includes `(USA)` / `(Rev 1)`) first,
        // then try cleaned title and common No-Intro region suffixes.
        var candidateNames: [String] = []
        var seenNames: Set<String> = []
        func addName(_ raw: String) {
            let sanitized = LibretroSystemMapping.sanitizeTitle(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !sanitized.isEmpty, seenNames.insert(sanitized).inserted else { return }
            candidateNames.append(sanitized)
        }

        for inst in game.installations {
            let stem = URL(fileURLWithPath: inst.installPath).deletingPathExtension().lastPathComponent
            addName(stem)
        }
        addName(game.game.title)
        for region in ["(USA)", "(World)", "(USA, Europe)", "(Europe)", "(Japan)"] {
            addName("\(game.game.title) \(region)")
        }

        var results: [ArtworkCandidate] = []
        guard let encodedSystem = systemDir.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return []
        }

        var firstTransportError: (any Error)?
        for category in categories {
            for name in candidateNames {
                guard let encodedName = "\(name).png".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let url = URL(string: "https://thumbnails.libretro.com/\(encodedSystem)/\(category.folder)/\(encodedName)")
                else { continue }

                var req = URLRequest(url: url)
                req.httpMethod = "HEAD"
                do {
                    let resp = try await httpClient.send(req, maxBytes: 64 * 1024)
                    if resp.statusCode == 429 {
                        throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
                    }
                    if resp.statusCode >= 500 {
                        if firstTransportError == nil {
                            firstTransportError = ArtworkHTTPError.httpStatus(resp.statusCode, url)
                        }
                        continue
                    }
                    if (200..<300).contains(resp.statusCode),
                       SteamCDNArtworkProvider.isImageContentType(resp.header("Content-Type")) {
                        results.append(ArtworkCandidate(
                            providerID: .libretroThumbnails,
                            slot: slot,
                            source: .remoteURL(url),
                            previewURL: url,
                            label: "\(category.label) (\(name))"
                        ))
                        // Stop after first verified region hit per category to stay lightweight.
                        break
                    }
                } catch let httpErr as ArtworkHTTPError {
                    if case .httpStatus(429, _) = httpErr {
                        throw httpErr
                    }
                    if firstTransportError == nil { firstTransportError = httpErr }
                } catch {
                    if firstTransportError == nil { firstTransportError = error }
                }
            }
        }
        if results.isEmpty, let err = firstTransportError {
            throw err
        }
        return results
    }
}

/// RetroAchievements media provider (active when user has connected RetroAchievements in Keychain,
/// working with either `cheevos_token` alone or an optional Web API key).
public struct RetroAchievementsArtworkProvider: ArtworkProvider, Sendable {
    public let providerID: ArtworkProviderID = .retroAchievements

    public init() {}

    public func isAvailable(secrets: any SecretStore) -> Bool {
        secrets.hasSecret(forAccount: KeychainAccount.retroAchievementsUsername)
            && (secrets.hasSecret(forAccount: KeychainAccount.retroAchievementsToken)
                || secrets.hasSecret(forAccount: KeychainAccount.retroAchievementsWebAPIKey))
    }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        guard slot == .icon || slot == .cover,
              game.game.source == .rom,
              let username = try secrets.secret(forAccount: KeychainAccount.retroAchievementsUsername),
              !username.isEmpty
        else { return [] }

        let apiKey = try? secrets.secret(forAccount: KeychainAccount.retroAchievementsWebAPIKey)
        let token = try? secrets.secret(forAccount: KeychainAccount.retroAchievementsToken)

        // Path A: Token-only ROM hash lookup via `dorequest.php?r=gameid` + `r=patch` (zero API key required!).
        if (apiKey == nil || apiKey?.isEmpty == true),
           let token, !token.isEmpty,
           RetroAchievementsHasher.supports(system: game.game.platformSystem),
           let inst = game.primaryInstallation {
            let hashHex: String?
            if let existing = inst.romHash, !existing.isEmpty {
                hashHex = existing.lowercased()
            } else {
                hashHex = try? RetroAchievementsHasher.hashROM(
                    at: URL(fileURLWithPath: inst.installPath),
                    system: game.game.platformSystem
                ).raMD5
            }
            guard let hashHex, !hashHex.isEmpty else { return [] }

            var idComps = URLComponents(string: "https://retroachievements.org/dorequest.php")
            idComps?.queryItems = [
                URLQueryItem(name: "r", value: "gameid"),
                URLQueryItem(name: "m", value: hashHex),
            ]
            guard let idURL = idComps?.url else { return [] }
            let idResp = try await httpClient.send(URLRequest(url: idURL), maxBytes: 256 * 1024)
            guard (200..<300).contains(idResp.statusCode),
                  let idJSON = try? JSONSerialization.jsonObject(with: idResp.data) as? [String: Any],
                  let raGameID = idJSON["GameID"] as? Int, raGameID > 0
            else { return [] }

            var patchComps = URLComponents(string: "https://retroachievements.org/dorequest.php")
            patchComps?.queryItems = [
                URLQueryItem(name: "r", value: "patch"),
                URLQueryItem(name: "u", value: username),
                URLQueryItem(name: "t", value: token),
                URLQueryItem(name: "g", value: "\(raGameID)"),
            ]
            guard let patchURL = patchComps?.url else { return [] }
            let patchResp = try await httpClient.send(URLRequest(url: patchURL), maxBytes: 2 * 1024 * 1024)
            guard (200..<300).contains(patchResp.statusCode),
                  let patchJSON = try? JSONSerialization.jsonObject(with: patchResp.data) as? [String: Any],
                  (patchJSON["Success"] as? Bool) != false,
                  let patchData = patchJSON["PatchData"] as? [String: Any],
                  let iconURLStr = patchData["ImageIconURL"] as? String ?? (patchData["ImageIcon"] as? String).map({ "https://media.retroachievements.org\($0)" }),
                  let mediaURL = URL(string: iconURLStr),
                  mediaURL.scheme?.lowercased() == "https",
                  mediaURL.host?.lowercased() == "media.retroachievements.org"
            else { return [] }

            return [ArtworkCandidate(
                providerID: .retroAchievements,
                slot: slot,
                source: .remoteURL(mediaURL),
                previewURL: mediaURL,
                label: "RetroAchievements Media"
            )]
        }

        // Path B: Web API key lookup by console game list.
        guard let consoleID = Self.raConsoleID(for: game.game.platformSystem),
              let apiKey, !apiKey.isEmpty
        else { return [] }

        var comps = URLComponents(string: "https://retroachievements.org/API/API_GetGameList.php")
        comps?.queryItems = [
            URLQueryItem(name: "z", value: username),
            URLQueryItem(name: "y", value: apiKey),
            URLQueryItem(name: "i", value: "\(consoleID)"),
            URLQueryItem(name: "f", value: "1"),
        ]
        guard let url = comps?.url else { return [] }

        let resp = try await httpClient.send(URLRequest(url: url), maxBytes: 4 * 1024 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let list = try? JSONSerialization.jsonObject(with: resp.data) as? [[String: Any]]
        else { return [] }

        let targetLower = game.game.title.lowercased()
        guard let match = list.first(where: { ($0["Title"] as? String)?.lowercased() == targetLower })
            ?? list.first(where: { ($0["Title"] as? String)?.lowercased().contains(targetLower) == true }),
              let imageIcon = match["ImageIcon"] as? String,
              imageIcon.hasPrefix("/"), !imageIcon.hasPrefix("//"),
              let mediaURL = URL(string: "https://media.retroachievements.org\(imageIcon)"),
              mediaURL.host?.lowercased() == "media.retroachievements.org"
        else { return [] }

        return [ArtworkCandidate(
            providerID: .retroAchievements,
            slot: slot,
            source: .remoteURL(mediaURL),
            previewURL: mediaURL,
            label: "RetroAchievements Media"
        )]
    }

    private static func raConsoleID(for system: PlatformSystem) -> Int? {
        switch system {
        case .genesis: return 1
        case .n64: return 2
        case .snes: return 3
        case .gameBoy: return 4
        case .gameBoyAdvance: return 5
        case .gameBoyColor: return 6
        case .nes: return 7
        case .pcEngine: return 8
        case .segaCD: return 9
        case .sega32X: return 10
        case .masterSystem: return 11
        case .psx: return 12
        case .atariLynx: return 13
        case .neoGeoPocket: return 14
        case .gameGear: return 15
        case .gameCube: return 16
        case .nds: return 18
        case .wii: return 19
        case .ps2: return 21
        case .atari2600: return 25
        case .arcade: return 27
        case .neoGeo: return 27
        case .virtualBoy: return 28
        case .saturn: return 39
        case .dreamcast: return 40
        case .psp: return 41
        case .atari7800: return 51
        case .wonderSwan: return 53
        case .n3ds: return 62
        case .macOS, .windows, .nintendoSwitch, .nintendoSwitch2, .wiiU, .ps3, .psVita, .xbox, .other: return nil
        }
    }
}

/// Optional Keychain-authenticated SteamGridDB v2 artwork provider (grids, heroes, logos, icons).
public struct SteamGridDBArtworkProvider: ArtworkProvider, Sendable {
    public let providerID: ArtworkProviderID = .steamGridDB

    public init() {}

    public func isAvailable(secrets: any SecretStore) -> Bool {
        secrets.hasSecret(forAccount: KeychainAccount.steamGridDBAPIKey)
    }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        guard let apiKey = try secrets.secret(forAccount: KeychainAccount.steamGridDBAPIKey),
              !apiKey.isEmpty
        else { return [] }

        let sgdbGameID: Int?
        if let steamAppID = game.game.steamAppID {
            sgdbGameID = try await lookupBySteamAppID(steamAppID, apiKey: apiKey, httpClient: httpClient)
        } else {
            sgdbGameID = try await searchGameID(title: game.game.title, apiKey: apiKey, httpClient: httpClient)
        }
        guard let sgdbGameID else { return [] }

        let endpoint: String = switch slot {
        case .cover: "grids"
        case .hero: "heroes"
        case .logo: "logos"
        case .icon: "icons"
        }

        guard let url = URL(string: "https://www.steamgriddb.com/api/v2/\(endpoint)/game/\(sgdbGameID)?limit=12") else {
            return []
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let resp = try await httpClient.send(req, maxBytes: 2 * 1024 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let items = json["data"] as? [[String: Any]]
        else { return [] }

        return items.compactMap { entry -> ArtworkCandidate? in
            guard let urlStr = entry["url"] as? String,
                  let fullURL = URL(string: urlStr),
                  fullURL.scheme?.lowercased() == "https"
            else { return nil }
            let thumbURL = (entry["thumb"] as? String).flatMap(URL.init(string:)).flatMap {
                $0.scheme?.lowercased() == "https" ? $0 : nil
            }
            let w = entry["width"] as? Int
            let h = entry["height"] as? Int
            let style = (entry["style"] as? String)?.capitalized ?? "Community"
            return ArtworkCandidate(
                providerID: .steamGridDB,
                slot: slot,
                source: .remoteURL(fullURL),
                previewURL: thumbURL ?? fullURL,
                label: style,
                width: w,
                height: h
            )
        }
    }

    private func lookupBySteamAppID(_ appID: Int, apiKey: String, httpClient: any ArtworkHTTPClient) async throws -> Int? {
        guard let url = URL(string: "https://www.steamgriddb.com/api/v2/games/steam/\(appID)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let resp = try await httpClient.send(req, maxBytes: 1 * 1024 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let data = json["data"] as? [String: Any],
              let id = data["id"] as? Int
        else { return nil }
        return id
    }

    private func searchGameID(title: String, apiKey: String, httpClient: any ArtworkHTTPClient) async throws -> Int? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let encoded = title.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://www.steamgriddb.com/api/v2/search/autocomplete/\(encoded)")
        else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let resp = try await httpClient.send(req, maxBytes: 1 * 1024 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let list = json["data"] as? [[String: Any]],
              let first = list.first,
              let id = first["id"] as? Int
        else { return nil }
        return id
    }
}

/// Resolves ScreenScraper developer credentials strictly from build-time release `Info.plist`,
/// local developer environment variables, or optional Keychain override — zero secrets in public repo,
/// while end users only need to sign in with their ScreenScraper username and password!
public enum ScreenScraperDeveloperCredentials: Sendable {
    public struct Pair: Sendable, Equatable {
        public let devID: String
        public let devPassword: String
        public let isBundled: Bool

        public init(devID: String, devPassword: String, isBundled: Bool) {
            self.devID = devID
            self.devPassword = devPassword
            self.isBundled = isBundled
        }
    }

    public static func hasBundledCredentials(bundle: Bundle = .main) -> Bool {
        bundledPair(bundle: bundle) != nil
    }

    private static func bundledPair(bundle: Bundle = .main) -> Pair? {
        if let id = (bundle.object(forInfoDictionaryKey: "ScreenScraperDevID") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let pw = (bundle.object(forInfoDictionaryKey: "ScreenScraperDevPassword") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty, !pw.isEmpty {
            return Pair(devID: id, devPassword: pw, isBundled: true)
        }
        let env = ProcessInfo.processInfo.environment
        if let id = env["LAR_SCREENSCRAPER_DEV_ID"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           let pw = env["LAR_SCREENSCRAPER_DEV_PASSWORD"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty, !pw.isEmpty {
            return Pair(devID: id, devPassword: pw, isBundled: true)
        }
        return nil
    }

    public static func resolve(secrets: any SecretStore, bundle: Bundle = .main) -> Pair? {
        // Prefer user-supplied Keychain dev credentials if explicitly configured, else bundled build-time keys.
        if let id = (try? secrets.secret(forAccount: KeychainAccount.screenScraperDevID))?.trimmingCharacters(in: .whitespacesAndNewlines),
           let pw = (try? secrets.secret(forAccount: KeychainAccount.screenScraperDevPassword))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty, !pw.isEmpty {
            return Pair(devID: id, devPassword: pw, isBundled: false)
        }
        return bundledPair(bundle: bundle)
    }
}

/// Optional Keychain-authenticated ScreenScraper v2 artwork provider for retro systems.
/// End users sign in with just their ScreenScraper username & password (`ssid` + `sspassword`);
/// developer credentials are injected at release build time (never committed in the public repo),
/// with optional Keychain override for local self-builds.
public struct ScreenScraperArtworkProvider: ArtworkProvider, Sendable {
    public let providerID: ArtworkProviderID = .screenScraper

    public init() {}

    public func isAvailable(secrets: any SecretStore) -> Bool {
        secrets.hasSecret(forAccount: KeychainAccount.screenScraperUsername)
            && secrets.hasSecret(forAccount: KeychainAccount.screenScraperPassword)
            && ScreenScraperDeveloperCredentials.resolve(secrets: secrets) != nil
    }

    public enum VerificationResult: Sendable, Equatable {
        case verified(userID: String)
        case invalidCredentials
        case missingDeveloperCredentials
        case unreachable(String)
    }

    /// Verifies ScreenScraper username & password against `ssuserInfos.php` BEFORE overwriting Keychain,
    /// returning an explicit verification outcome so the UI never pretends success when unavailable.
    public static func verifyAccount(
        username: String,
        password: String,
        devCredentials: ScreenScraperDeveloperCredentials.Pair?,
        httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient()
    ) async -> VerificationResult {
        guard let dev = devCredentials else {
            return .missingDeveloperCredentials
        }
        var comps = URLComponents(string: "https://api.screenscraper.fr/api2/ssuserInfos.php")
        comps?.percentEncodedQuery = formEncode([
            ("devid", dev.devID),
            ("devpassword", dev.devPassword),
            ("softname", "LarGames"),
            ("output", "json"),
            ("ssid", username),
            ("sspassword", password),
        ])
        guard let url = comps?.url else {
            return .unreachable("Couldn't verify your ScreenScraper account right now. Try again later.")
        }
        do {
            let resp = try await httpClient.send(URLRequest(url: url), maxBytes: 256 * 1024)
            if resp.statusCode == 401 || resp.statusCode == 403 {
                return .invalidCredentials
            }
            guard (200..<300).contains(resp.statusCode) else {
                return .unreachable("Couldn't verify your ScreenScraper account right now. Try again later.")
            }
            guard let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
                  let responseObj = json["response"] as? [String: Any],
                  let user = responseObj["ssuser"] as? [String: Any],
                  let userID = user["id"] as? String, !userID.isEmpty
            else {
                return .invalidCredentials
            }
            return .verified(userID: userID)
        } catch {
            return .unreachable("Could not reach ScreenScraper right now. Check your network and try again.")
        }
    }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        guard game.game.source == .rom,
              let systemID = Self.screenScraperSystemID(for: game.game.platformSystem),
              let dev = ScreenScraperDeveloperCredentials.resolve(secrets: secrets),
              let username = try secrets.secret(forAccount: KeychainAccount.screenScraperUsername),
              let password = try secrets.secret(forAccount: KeychainAccount.screenScraperPassword),
              !username.isEmpty, !password.isEmpty
        else { return [] }

        let romFileURL = game.primaryInstallation.map { URL(fileURLWithPath: $0.installPath) }
        let romFileName = romFileURL?.lastPathComponent ?? game.game.title
        let romByteSize: Int? = romFileURL.flatMap {
            try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize
        }

        var rawParams: [(String, String)] = [
            ("devid", dev.devID),
            ("devpassword", dev.devPassword),
            ("softname", "LarGames"),
            ("output", "json"),
            ("ssid", username),
            ("sspassword", password),
            ("systemeid", "\(systemID)"),
            ("romtype", "rom"),
            ("romnom", romFileName),
        ]
        if let romByteSize, romByteSize > 0 {
            rawParams.append(("romtaille", "\(romByteSize)"))
        }

        var comps = URLComponents(string: "https://api.screenscraper.fr/api2/jeuInfos.php")
        comps?.percentEncodedQuery = Self.formEncode(rawParams)
        guard let url = comps?.url else { return [] }

        let resp = try await httpClient.send(URLRequest(url: url), maxBytes: 2 * 1024 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let responseObj = json["response"] as? [String: Any],
              let jeu = responseObj["jeu"] as? [String: Any],
              let medias = jeu["medias"] as? [[String: Any]]
        else { return [] }

        let wantedTypes: Set<String> = switch slot {
        case .cover: ["box-2D", "box-2D-front", "box-3D"]
        case .hero: ["fanart", "ss", "steamgrid"]
        case .logo: ["wheel", "wheel-hd", "wheel-carbon"]
        case .icon: ["sstitle", "box-2D"]
        }

        return medias.compactMap { media -> ArtworkCandidate? in
            guard let type = media["type"] as? String,
                  wantedTypes.contains(type),
                  let rawURL = media["url"] as? String,
                  let mediaURL = URL(string: rawURL),
                  mediaURL.scheme?.lowercased() == "https"
            else { return nil }
            let region = Self.friendlyRegionLabel((media["region"] as? String)?.uppercased() ?? "WOR")
            let typeLabel = Self.friendlyMediaTypeLabel(type)
            let safeID = "screenscraper:\(slot.rawValue):\(ArtworkCandidate.sanitizedRemoteReference(mediaURL))"
            return ArtworkCandidate(
                id: safeID,
                providerID: .screenScraper,
                slot: slot,
                source: .remoteURL(mediaURL),
                previewURL: mediaURL,
                label: "\(typeLabel) (\(region))"
            )
        }
    }

    private static func friendlyMediaTypeLabel(_ type: String) -> String {
        switch type.lowercased() {
        case "box-2d": return "Box Art"
        case "box-3d": return "3D Box Art"
        case "fanart": return "Backdrop"
        case "wheel-hd", "wheel": return "Logo"
        case "screenmarquee", "marquees": return "Marquee"
        case "sstitle": return "Title Screen"
        case "ss": return "Screenshot"
        default: return type
        }
    }

    private static func friendlyRegionLabel(_ region: String) -> String {
        switch region.uppercased() {
        case "WOR", "WORLD": return "World"
        case "US", "USA": return "US"
        case "EU", "EUR": return "Europe"
        case "JP", "JPN": return "Japan"
        default: return region
        }
    }

    /// Strict RFC 3986 / `application/x-www-form-urlencoded` encoder that percent-encodes `+`, `&`, `=`, `%`
    /// so credentials containing `+` are never decoded as spaces by PHP/OAuth backends.
    public static func formEncode(_ pairs: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    /// Re-attaches ScreenScraper Keychain credentials strictly for verified HTTPS `screenscraper.fr`
    /// subdomains (e.g., `api.screenscraper.fr`, `neoclone.screenscraper.fr`) during cache re-hydration,
    /// rejecting any third-party or lookalike host (such as `screenscraper.fr.evil.com`).
    public static func authenticatedDownloadURL(for sanitizedURL: URL, secrets: any SecretStore) -> URL? {
        guard sanitizedURL.scheme?.lowercased() == "https",
              let host = sanitizedURL.host?.lowercased(),
              host == "screenscraper.fr" || host.hasSuffix(".screenscraper.fr"),
              let dev = ScreenScraperDeveloperCredentials.resolve(secrets: secrets),
              let username = try? secrets.secret(forAccount: KeychainAccount.screenScraperUsername),
              let password = try? secrets.secret(forAccount: KeychainAccount.screenScraperPassword),
              !username.isEmpty, !password.isEmpty,
              var comps = URLComponents(url: sanitizedURL, resolvingAgainstBaseURL: false)
        else { return nil }

        var pairs: [(String, String)] = (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        let authKeys: Set<String> = ["devid", "devpassword", "ssid", "sspassword"]
        pairs.removeAll { authKeys.contains($0.0.lowercased()) }
        pairs.append(contentsOf: [
            ("devid", dev.devID),
            ("devpassword", dev.devPassword),
            ("ssid", username),
            ("sspassword", password),
        ])
        comps.percentEncodedQuery = formEncode(pairs)
        return comps.url
    }

    private static func screenScraperSystemID(for system: PlatformSystem) -> Int? {
        switch system {
        case .genesis: return 1
        case .masterSystem: return 2
        case .nes: return 3
        case .snes: return 4
        case .gameBoy: return 9
        case .gameBoyColor: return 10
        case .virtualBoy: return 11
        case .gameBoyAdvance: return 12
        case .gameCube: return 13
        case .n64: return 14
        case .nds: return 15
        case .wii: return 16
        case .n3ds: return 17
        case .wiiU: return 18
        case .sega32X: return 19
        case .segaCD: return 20
        case .gameGear: return 21
        case .saturn: return 22
        case .dreamcast: return 23
        case .atari2600: return 26
        case .atariLynx: return 28
        case .pcEngine: return 31
        case .xbox: return 32
        case .atari7800: return 41
        case .wonderSwan: return 45
        case .psx: return 57
        case .ps2: return 58
        case .ps3: return 59
        case .psp: return 61
        case .psVita: return 62
        case .arcade: return 75
        case .neoGeoPocket: return 82
        case .neoGeo: return 142
        case .nintendoSwitch, .nintendoSwitch2: return 225
        case .macOS, .windows, .other: return nil
        }
    }
}

/// Optional Keychain-authenticated IGDB (Twitch OAuth) artwork provider.
/// Caches the short-lived Twitch app token strictly in memory (never on disk).
public actor IGDBArtworkProvider: ArtworkProvider {
    public nonisolated let providerID: ArtworkProviderID = .igdb

    private var cachedToken: (clientID: String, token: String, expiresAt: Date)?

    public init() {}

    public nonisolated func isAvailable(secrets: any SecretStore) -> Bool {
        secrets.hasSecret(forAccount: KeychainAccount.igdbClientID)
            && secrets.hasSecret(forAccount: KeychainAccount.igdbClientSecret)
    }

    public func candidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        secrets: any SecretStore,
        httpClient: any ArtworkHTTPClient
    ) async throws -> [ArtworkCandidate] {
        guard slot == .cover || slot == .hero || slot == .icon,
              let clientID = try secrets.secret(forAccount: KeychainAccount.igdbClientID),
              let clientSecret = try secrets.secret(forAccount: KeychainAccount.igdbClientSecret),
              !clientID.isEmpty, !clientSecret.isEmpty
        else { return [] }

        guard let accessToken = try await resolveAccessToken(
            clientID: clientID,
            clientSecret: clientSecret,
            httpClient: httpClient
        ) else { return [] }

        let escapedTitle = game.game.title
            .replacingOccurrences(of: "\\", with: "")
            .replacingOccurrences(of: "\"", with: "")
        guard let url = URL(string: "https://api.igdb.com/v4/games") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(clientID, forHTTPHeaderField: "Client-ID")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("search \"\(escapedTitle)\"; fields name,cover.image_id,artworks.image_id,screenshots.image_id; limit 5;".utf8)

        let resp = try await httpClient.send(req, maxBytes: 2 * 1024 * 1024)
        if resp.statusCode == 401 {
            // Invalidate cached Twitch app token so a revoked/rotated token refreshes on next query.
            cachedToken = nil
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        if resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let entries = try? JSONSerialization.jsonObject(with: resp.data) as? [[String: Any]]
        else { return [] }

        var results: [ArtworkCandidate] = []
        for entry in entries {
            let entryTitle = (entry["name"] as? String) ?? game.game.title
            switch slot {
            case .cover, .icon:
                if let cover = entry["cover"] as? [String: Any],
                   let imageID = cover["image_id"] as? String,
                   let fullURL = URL(string: "https://images.igdb.com/igdb/image/upload/t_cover_big_2x/\(imageID).jpg"),
                   let thumbURL = URL(string: "https://images.igdb.com/igdb/image/upload/t_cover_big/\(imageID).jpg") {
                    results.append(ArtworkCandidate(
                        providerID: .igdb,
                        slot: slot,
                        source: .remoteURL(fullURL),
                        previewURL: thumbURL,
                        label: entryTitle
                    ))
                }
            case .hero:
                let artworks = (entry["artworks"] as? [[String: Any]]) ?? []
                let screenshots = (entry["screenshots"] as? [[String: Any]]) ?? []
                for media in (artworks + screenshots).prefix(4) {
                    if let imageID = media["image_id"] as? String,
                       let fullURL = URL(string: "https://images.igdb.com/igdb/image/upload/t_1080p/\(imageID).jpg"),
                       let thumbURL = URL(string: "https://images.igdb.com/igdb/image/upload/t_screenshot_med/\(imageID).jpg") {
                        results.append(ArtworkCandidate(
                            providerID: .igdb,
                            slot: .hero,
                            source: .remoteURL(fullURL),
                            previewURL: thumbURL,
                            label: entryTitle
                        ))
                    }
                }
            case .logo:
                break
            }
        }
        return results
    }

    private func resolveAccessToken(
        clientID: String,
        clientSecret: String,
        httpClient: any ArtworkHTTPClient
    ) async throws -> String? {
        if let cached = cachedToken,
           cached.clientID == clientID,
           cached.expiresAt > Date().addingTimeInterval(60) {
            return cached.token
        }

        guard let url = URL(string: "https://id.twitch.tv/oauth2/token") else { return nil }
        let encodedBody = ScreenScraperArtworkProvider.formEncode([
            ("client_id", clientID),
            ("client_secret", clientSecret),
            ("grant_type", "client_credentials"),
        ])
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(encodedBody.utf8)

        let resp = try await httpClient.send(req, maxBytes: 128 * 1024)
        if resp.statusCode == 401 || resp.statusCode == 403 || resp.statusCode == 429 || resp.statusCode >= 500 {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard (200..<300).contains(resp.statusCode),
              let json = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let token = json["access_token"] as? String,
              !token.isEmpty
        else { return nil }

        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        cachedToken = (clientID, token, Date().addingTimeInterval(expiresIn))
        return token
    }
}

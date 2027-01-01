import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LarGamesCore

private final class MockArtworkHTTPClient: ArtworkHTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private let handler: @Sendable (URLRequest) throws -> ArtworkHTTPResponse
    private var recordedURLs: [String] = []

    init(handler: @escaping @Sendable (URLRequest) throws -> ArtworkHTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse {
        guard let url = request.url, url.scheme?.lowercased() == "https" else {
            throw ArtworkHTTPError.nonHTTPSURL(request.url ?? URL(string: "about:blank")!)
        }
        lock.withLock { recordedURLs.append("\(request.httpMethod ?? "GET") \(url.absoluteString)") }
        let resp = try handler(request)
        if resp.data.count > maxBytes {
            throw ArtworkHTTPError.responseTooLarge(maxBytes)
        }
        return resp
    }

    func requests() -> [String] {
        lock.withLock { recordedURLs }
    }
}

@Suite("Artwork cache, providers, embedded extractors, and orchestration")
struct ArtworkSystemTests {
    private func makeTestPNG(width: Int, height: Int, opaque: Bool = true) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let alphaInfo: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: alphaInfo.rawValue
        )!
        ctx.setFillColor(red: 0.20, green: 0.42, blue: 0.86, alpha: opaque ? 1.0 : 0.65)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cg = ctx.makeImage()!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    @Test("ArtworkDiskCache downsamples oversized art, preserves alpha, blocks path traversal, and protects custom overrides during LRU eviction")
    func diskCacheDownsamplingSecurityAndLRU() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-art-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = ArtworkDiskCache(rootDirectory: dir, maxBytes: 1 * 1024 * 1024)

        // 1. Oversized opaque cover (1800x1200) downsamples to <= 900px max dimension as JPEG
        let bigOpaque = makeTestPNG(width: 1800, height: 1200, opaque: true)
        let coverEntry = try await cache.storeImageData(bigOpaque, slot: .cover, isUserOverride: false)
        #expect(max(coverEntry.width, coverEntry.height) == 900)
        #expect(coverEntry.relativePath.hasPrefix("cover/"))
        #expect(coverEntry.relativePath.hasSuffix(".jpg"))

        // 2. Transparent logo preserves PNG format and alpha
        let alphaLogo = makeTestPNG(width: 400, height: 200, opaque: false)
        let logoEntry = try await cache.storeImageData(alphaLogo, slot: .logo, isUserOverride: true)
        #expect(logoEntry.relativePath.hasPrefix("custom/logo/"))
        #expect(logoEntry.relativePath.hasSuffix(".png"))

        // 3. Rejects path traversal and absolute paths
        await #expect(throws: ArtworkDiskCacheError.pathEscapesCacheRoot) {
            _ = try await cache.resolveSafeURL(forRelativePath: "../escape.png")
        }
        await #expect(throws: ArtworkDiskCacheError.pathEscapesCacheRoot) {
            _ = try await cache.resolveSafeURL(forRelativePath: "/etc/passwd")
        }

        // 4. Rejects unreadable image bytes
        await #expect(throws: ArtworkDiskCacheError.unreadableImageData) {
            _ = try await cache.storeImageData(Data("not-an-image".utf8), slot: .cover)
        }

        // 5. Clear automated cache preserves ACTIVE custom/ user overrides and reclaims orphans!
        try await cache.clearCache(includeUserOverrides: false, activeCustomRelativePaths: [logoEntry.relativePath])
        #expect(!FileManager.default.fileExists(atPath: coverEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: logoEntry.absolutePath))

        // 5b. Symlinked parent directory inside cache root pointing outside MUST be rejected even for new non-existent files!
        let outsideDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("escaped"),
            withDestinationURL: outsideDir
        )
        await #expect(throws: ArtworkDiskCacheError.pathEscapesCacheRoot) {
            _ = try await cache.resolveSafeURL(forRelativePath: "escaped/brand-new-file.jpg")
        }
        // Dangling symlink pointing to non-existent target outside root MUST also be rejected!
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("dangling.jpg"),
            withDestinationURL: outsideDir.appendingPathComponent("does-not-exist.jpg")
        )
        await #expect(throws: ArtworkDiskCacheError.pathEscapesCacheRoot) {
            _ = try await cache.resolveSafeURL(forRelativePath: "dangling.jpg")
        }

        // 5c. Symlinked source image file pointing to a regular PNG imports cleanly
        let realSrc = outsideDir.appendingPathComponent("real.png")
        let linkSrc = outsideDir.appendingPathComponent("link.png")
        try makeTestPNG(width: 200, height: 200, opaque: true).write(to: realSrc)
        try FileManager.default.createSymbolicLink(at: linkSrc, withDestinationURL: realSrc)
        let importedLink = try await cache.storeImageFile(at: linkSrc, slot: .icon, isUserOverride: false)
        #expect(importedLink.width == 200 && importedLink.height == 200)

        // 6. Rejects directories passed to storeImageFile
        await #expect(throws: ArtworkDiskCacheError.notARegularFile) {
            _ = try await cache.storeImageFile(at: dir, slot: .cover)
        }
    }

    @Test("ArtworkDiskCache LRU eviction stays within byte budget while protecting custom overrides and referenced cache entries")
    func diskCacheLRUEviction() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-art-lru-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Use a tight byte budget (~5 KB) so adding multiple distinct images triggers eviction deterministically.
        let cache = ArtworkDiskCache(rootDirectory: dir, maxBytes: 5_000)

        func makeUniquePNG(seed: CGFloat) -> Data {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(
                data: nil, width: 120, height: 120, bitsPerComponent: 8,
                bytesPerRow: 120 * 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )!
            for y in stride(from: 0, to: 120, by: 4) {
                let r = fmod(seed * 0.37 + CGFloat(y) / 120.0, 1.0)
                let g = fmod(seed * 0.61 + CGFloat(120 - y) / 120.0, 1.0)
                let b = fmod(seed * 0.83 + CGFloat(y * 3) / 120.0, 1.0)
                ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: y, width: 120, height: 4))
            }
            let cg = ctx.makeImage()!
            let out = NSMutableData()
            let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, cg, nil)
            CGImageDestinationFinalize(dest)
            return out as Data
        }

        let customEntry = try await cache.storeImageData(makeUniquePNG(seed: 1), slot: .cover, isUserOverride: true)
        let oldEntry = try await cache.storeImageData(
            makeUniquePNG(seed: 2),
            slot: .cover,
            isUserOverride: false,
            protectedRelativePaths: [customEntry.relativePath]
        )
        // Age oldEntry so it is guaranteed oldest for LRU
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)],
            ofItemAtPath: oldEntry.absolutePath
        )
        let protectedEntry = try await cache.storeImageData(
            makeUniquePNG(seed: 3),
            slot: .cover,
            isUserOverride: false,
            protectedRelativePaths: [customEntry.relativePath, oldEntry.relativePath]
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-1800)],
            ofItemAtPath: protectedEntry.absolutePath
        )

        // Store a third automated image while protecting active customEntry + protectedEntry.
        // Because automated files exceed the tight 5,000-byte budget, BOTH oldEntry (unreferenced)
        // and protectedEntry (oldest automated) are evicted to enforce the hard ceiling while
        // active customEntry and newestEntry remain intact!
        let newestEntry = try await cache.storeImageData(
            makeUniquePNG(seed: 4),
            slot: .cover,
            isUserOverride: false,
            protectedRelativePaths: [customEntry.relativePath, protectedEntry.relativePath]
        )

        #expect(!FileManager.default.fileExists(atPath: oldEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: customEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: newestEntry.absolutePath))
        let usage = await cache.diskUsageSummary(activeCustomPaths: [customEntry.relativePath])
        #expect(usage.automatedBytes <= 5_000)
        if !FileManager.default.fileExists(atPath: protectedEntry.absolutePath) {
            #expect(newestEntry.evictedRelativePaths.contains(protectedEntry.relativePath))
        }
    }

    @Test("LocalArtworkProvider discovers Steam custom grids, ROM sidecars, RetroArch thumbnails, and ES-DE media")
    func localArtworkProviderDiscovery() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-local-art-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let steamRoot = dir.appendingPathComponent("Steam", isDirectory: true)
        let gridDir = steamRoot.appendingPathComponent("userdata/12345/config/grid", isDirectory: true)
        let raRoot = dir.appendingPathComponent("RA", isDirectory: true)
        let raBoxDir = raRoot.appendingPathComponent("Nintendo - Super Nintendo Entertainment System/Named_Boxarts", isDirectory: true)
        let esdeRoot = dir.appendingPathComponent("ESDE", isDirectory: true)
        let esdeCoverDir = esdeRoot.appendingPathComponent("snes/covers", isDirectory: true)
        let romDir = dir.appendingPathComponent("ROMs/snes", isDirectory: true)

        for d in [gridDir, raBoxDir, esdeCoverDir, romDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        let png = makeTestPNG(width: 300, height: 450, opaque: true)
        let steamGridFile = gridDir.appendingPathComponent("1145360p.png")
        let romFile = romDir.appendingPathComponent("Chrono Trigger (USA).sfc")
        let sidecarFile = romDir.appendingPathComponent("Chrono Trigger (USA).png")
        let raFile = raBoxDir.appendingPathComponent("Chrono Trigger.png")
        let esdeFile = esdeCoverDir.appendingPathComponent("Chrono Trigger (USA).png")

        try png.write(to: steamGridFile)
        try Data("rom".utf8).write(to: romFile)
        try png.write(to: sidecarFile)
        try png.write(to: raFile)
        try png.write(to: esdeFile)

        let provider = LocalArtworkProvider(
            steamRoot: steamRoot,
            retroArchThumbnailsRoot: raRoot,
            esdeMediaRoot: esdeRoot
        )
        let secrets = InMemorySecretStore()
        let dummyHTTP = MockArtworkHTTPClient { _ in ArtworkHTTPResponse(statusCode: 404) }

        let steamGame = LibraryGame(
            game: GameRecord(canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS, steamAppID: 1145360),
            installations: []
        )
        let steamCandidates = try await provider.candidates(for: steamGame, slot: .cover, secrets: secrets, httpClient: dummyHTTP)
        #expect(steamCandidates.contains { $0.source == .localFile(steamGridFile.standardizedFileURL.path) })

        let romGame = LibraryGame(
            game: GameRecord(canonicalKey: "rom:snes:ct", title: "Chrono Trigger", source: .rom, platformSystem: .snes),
            installations: [
                GameInstallation(gameID: "g", buildVariant: .rom, installOwner: .user, installPath: romFile.path),
            ]
        )
        let romCandidates = try await provider.candidates(for: romGame, slot: .cover, secrets: secrets, httpClient: dummyHTTP)
        let paths = Set(romCandidates.compactMap { cand -> String? in
            if case let .localFile(p) = cand.source { return p }
            return nil
        })
        #expect(paths.contains(sidecarFile.standardizedFileURL.path))
        #expect(paths.contains(raFile.standardizedFileURL.path))
        #expect(paths.contains(esdeFile.standardizedFileURL.path))
    }

    @Test("Libretro sanitization, ScreenScraper, and IGDB OAuth in-memory token reuse work end-to-end")
    func remoteProviderSanitizationAndTokenCaching() async throws {
        #expect(LibretroSystemMapping.sanitizeTitle("Zelda: A Link / Past*?") == "Zelda_ A Link _ Past__")

        let secrets = InMemorySecretStore(initial: [
            KeychainAccount.igdbClientID: "cid",
            KeychainAccount.igdbClientSecret: "csec+plus",
            KeychainAccount.screenScraperDevID: "dev1",
            KeychainAccount.screenScraperDevPassword: "dev+pw",
            KeychainAccount.screenScraperUsername: "ssuser",
            KeychainAccount.screenScraperPassword: "ss+pass",
        ])

        let mockHTTP = MockArtworkHTTPClient { req in
            let url = req.url!.absoluteString
            if url.contains("thumbnails.libretro.com/Nintendo%20-%20Game%20Boy%20Advance/Named_Boxarts/Metroid%20Fusion%20(USA).png") {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"])
            }
            if url.contains("api.screenscraper.fr/api2/jeuInfos.php") {
                #expect(url.contains("devid=dev1"))
                #expect(url.contains("devpassword=dev%2Bpw"))
                #expect(url.contains("ssid=ssuser"))
                #expect(url.contains("sspassword=ss%2Bpass"))
                let body = #"{"response":{"jeu":{"medias":[{"type":"box-2D","region":"us","url":"https://api.screenscraper.fr/api2/mediaJeu.php?devid=dev1&devpassword=dev%2Bpw&ssid=ssuser&sspassword=ss%2Bpass&media=box-2D"},{"type":"box-2D","region":"jp","url":"http://insecure.example.com/box.png"}]}}}"#
                return ArtworkHTTPResponse(statusCode: 200, data: Data(body.utf8))
            }
            if url.contains("id.twitch.tv/oauth2/token") {
                // Twitch OAuth client_secret MUST be in POST body with '+' encoded as '%2B', NEVER in URL query string!
                #expect(!url.contains("client_secret"))
                let bodyStr = req.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                #expect(bodyStr.contains("client_secret=csec%2Bplus"))
                return ArtworkHTTPResponse(statusCode: 200, data: Data(#"{"access_token":"tok123","expires_in":3600}"#.utf8))
            }
            if url.contains("api.igdb.com/v4/games") {
                #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok123")
                return ArtworkHTTPResponse(statusCode: 200, data: Data(#"[{"name":"Metroid Fusion","cover":{"image_id":"co1234"}}]"#.utf8))
            }
            return ArtworkHTTPResponse(statusCode: 404)
        }

        let gbaGame = LibraryGame(
            game: GameRecord(canonicalKey: "rom:gba:mf", title: "Metroid Fusion", source: .rom, platformSystem: .gameBoyAdvance),
            installations: [
                GameInstallation(gameID: "g", buildVariant: .rom, installOwner: .user, installPath: "/ROMs/gba/Metroid Fusion (USA).gba"),
            ]
        )

        let libretro = try await LibretroThumbnailsProvider().candidates(for: gbaGame, slot: .cover, secrets: secrets, httpClient: mockHTTP)
        #expect(libretro.count == 1)

        // ScreenScraper MUST filter out non-HTTPS media URLs AND strip credentials from sourceReferenceString!
        let ss = try await ScreenScraperArtworkProvider().candidates(for: gbaGame, slot: .cover, secrets: secrets, httpClient: mockHTTP)
        #expect(ss.count == 1)
        let sanitizedRef = try #require(ss[0].sourceReferenceString)
        #expect(!sanitizedRef.contains("sspassword"))
        #expect(!sanitizedRef.contains("devpassword"))
        #expect(!sanitizedRef.contains("devid"))
        #expect(!sanitizedRef.contains("ssid"))
        #expect(sanitizedRef.contains("media=box-2D"))

        // IGDB caches the Twitch OAuth token in memory across calls (only 1 token POST for 2 queries!)
        let igdb = IGDBArtworkProvider()
        let first = try await igdb.candidates(for: gbaGame, slot: .cover, secrets: secrets, httpClient: mockHTTP)
        let second = try await igdb.candidates(for: gbaGame, slot: .icon, secrets: secrets, httpClient: mockHTTP)
        #expect(first.count == 1)
        #expect(second.count == 1)
        let tokenPosts = mockHTTP.requests().filter { $0.contains("id.twitch.tv/oauth2/token") }
        #expect(tokenPosts.count == 1)
    }

    @Test("Real URLSessionArtworkHTTPClient allows HEAD with large Content-Length, blocks HTTP redirects, enforces GET byte cap, and redacts query secrets")
    func realHTTPClientHeadRedirectAndCap() async throws {
        final class StubURLProtocol: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                guard let url = request.url else { return }
                if request.httpMethod == "HEAD" && url.path.contains("library_600x900_2x.jpg") {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "image/jpeg", "Content-Length": "230000"]
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                if url.path.contains("downgrade") {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 302,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Location": "http://insecure.example.com/art.png?sspassword=topsecret"]
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: "http://insecure.example.com/art.png?sspassword=topsecret")!), redirectResponse: resp)
                    return
                }
                if url.path.contains("oversized") {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "image/png", "Content-Length": "100000"]
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data(repeating: 0xAA, count: 100_000))
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                let notFound = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: notFound, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let client = URLSessionArtworkHTTPClient(configuration: config)

        // 1. Steam CDN HEAD with Content-Length: 230000 (> 64 KiB cap) MUST succeed!
        let hades = LibraryGame(
            game: GameRecord(canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS, steamAppID: 1145360),
            installations: []
        )
        let steamCandidates = try await SteamCDNArtworkProvider().candidates(
            for: hades, slot: .cover, secrets: InMemorySecretStore(), httpClient: client
        )
        #expect(steamCandidates.count == 1)
        #expect(steamCandidates[0].sourceReferenceString?.hasSuffix("library_600x900_2x.jpg") == true)

        // 2. HTTPS -> HTTP redirect MUST fail with nonHTTPSURL AND redact query secrets!
        do {
            _ = try await client.send(URLRequest(url: URL(string: "https://example.com/downgrade")!), maxBytes: 64 * 1024)
            Issue.record("Expected nonHTTPSURL error")
        } catch let err as ArtworkHTTPError {
            let desc = err.localizedDescription
            #expect(!desc.contains("topsecret"))
            #expect(!desc.contains("sspassword"))
        }

        // 3. GET exceeding maxBytes MUST throw responseTooLarge
        do {
            _ = try await client.send(URLRequest(url: URL(string: "https://example.com/oversized")!), maxBytes: 4096)
            Issue.record("Expected responseTooLarge error")
        } catch is ArtworkHTTPError {
            // expected
        }
    }

    @Test("Rescan preserves scraped remote artwork, clears stale cache on local sidecar edits, and reclaims detached custom files")
    func rescanCoherenceBudgetAndOrphanReclamation() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-art-coherence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
        let repo = LibraryRepository(database: db)
        let cacheDir = dir.appendingPathComponent("ArtworkCache", isDirectory: true)
        let cache = ArtworkDiskCache(rootDirectory: cacheDir, maxBytes: 5_000)

        let localHeader = dir.appendingPathComponent("header.png")
        try makeTestPNG(width: 460, height: 215, opaque: true).write(to: localHeader)
        let remotePosterBytes = makeTestPNG(width: 600, height: 900, opaque: true)
        let custom1 = dir.appendingPathComponent("custom1.png")
        let custom2 = dir.appendingPathComponent("custom2.png")
        try makeTestPNG(width: 300, height: 450, opaque: true).write(to: custom1)
        try makeTestPNG(width: 320, height: 480, opaque: true).write(to: custom2)

        let mockHTTP = MockArtworkHTTPClient { req in
            if req.url!.absoluteString.contains("library_600x900_2x.jpg") {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: req.httpMethod == "HEAD" ? Data() : remotePosterBytes)
            }
            return ArtworkHTTPResponse(statusCode: 404)
        }

        // Initial scan discovers local 460x215 header hint
        let item = DiscoveredGameItem(
            canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
            steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
            installPath: "/Steam/common/Hades",
            localArtworkHints: [.cover: localHeader.path],
            artworkDimensions: [.cover: (460, 215)]
        )
        try await repo.reconcileDiscoveredItems([item])

        let manager = ArtworkManager(
            repository: repo, cache: cache, secrets: InMemorySecretStore(), httpClient: mockHTTP,
            providers: [SteamCDNArtworkProvider()]
        )
        let hades1 = try #require(try await repo.fetchLibraryGames().first)
        let remoteCand = ArtworkCandidate(
            providerID: .steamCDN, slot: .cover,
            source: .remoteURL(URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/1145360/library_600x900_2x.jpg")!),
            label: "Vertical Cover (2x)", width: 600, height: 900
        )
        _ = try await manager.applyCandidate(remoteCand, for: hades1, isUserOverride: false)

        // Subsequent library rescan MUST NOT overwrite scraped steam_cdn 600x900 cover back to local 460x215!
        try await repo.reconcileDiscoveredItems([item])
        let afterRescan = try #require(try await repo.fetchLibraryGames().first?.artwork[.cover])
        #expect(afterRescan.providerID == ArtworkProviderID.steamCDN.rawValue)
        #expect(afterRescan.width == 600 && afterRescan.height == 900)
        #expect(afterRescan.localCachePath != nil)

        // Clear automated cache + hydrateClearedRemoteArtwork round-trip restores cached file cleanly!
        try await manager.clearAutomatedCache()
        #expect(await manager.unhydratedRemoteArtworkCount() == 1)
        let restored = await manager.hydrateClearedRemoteArtwork()
        #expect(restored == 1)
        #expect(try #require(try await repo.fetchLibraryGames().first?.artwork[.cover]?.localCachePath) != nil)

        // Applying custom1, replacing with custom2, then resetting MUST reclaim ALL custom files (0 orphans!)
        let hades2 = try #require(try await repo.fetchLibraryGames().first)
        let c1 = try await manager.applyCustomLocalImage(at: custom1, for: hades2, slot: .cover)
        let hades3 = try #require(try await repo.fetchLibraryGames().first)
        let c2 = try await manager.applyCustomLocalImage(at: custom2, for: hades3, slot: .cover)
        #expect(!FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(c1.localCachePath!).path))
        #expect(FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(c2.localCachePath!).path))

        let hades4 = try #require(try await repo.fetchLibraryGames().first)
        _ = try await manager.resetSlot(.cover, for: hades4, configs: [])
        try await manager.clearAutomatedCache()
        #expect(await manager.cacheDiskUsageBytes() == 0)
    }

    @Test("Truncated GameCube ISO FST never crashes and valid GameCube banner maps strictly to icon slot")
    func truncatedGameCubeISOSafetyAndSlotAssignment() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-gc-trunc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a truncated GC ISO whose FST offset sits 6 bytes before EOF while fstSize claims 100 bytes.
        var truncISO = Data(repeating: 0, count: 0x446)
        truncISO[0x1C] = 0xC2; truncISO[0x1D] = 0x33; truncISO[0x1E] = 0x9F; truncISO[0x1F] = 0x3D
        // fstOffset = 0x440
        truncISO[0x424] = 0x00; truncISO[0x425] = 0x00; truncISO[0x426] = 0x04; truncISO[0x427] = 0x40
        // fstSize = 100
        truncISO[0x428] = 0x00; truncISO[0x429] = 0x00; truncISO[0x42A] = 0x00; truncISO[0x42B] = 0x64
        let truncURL = dir.appendingPathComponent("Truncated.iso")
        try truncISO.write(to: truncURL)
        #expect(EmbeddedROMArtworkExtractor.extractGameCubeBannerPNG(fromISO: truncURL) == nil)

        // Build a valid minimal GC ISO containing `opening.bnr` and confirm LocalArtworkProvider emits it ONLY for `.icon`, NOT `.cover`.
        var validISO = Data(repeating: 0, count: 0x2400)
        validISO[0x1C] = 0xC2; validISO[0x1D] = 0x33; validISO[0x1E] = 0x9F; validISO[0x1F] = 0x3D
        // fstOffset = 0x440, fstSize = 48 (2 entries * 12 = 24 + "opening.bnr\0")
        validISO[0x426] = 0x04; validISO[0x427] = 0x40
        validISO[0x42B] = 48
        // Entry 0 (root): entryCount = 2 at offset 8
        validISO[0x440] = 0x01
        validISO[0x440 + 11] = 2
        // Entry 1 ("opening.bnr"): flags = 0, nameOffset = 0, fileOffset = 0x500, fileSize = 0x1820
        validISO[0x440 + 12 + 6] = 0x05; validISO[0x440 + 12 + 7] = 0x00
        validISO[0x440 + 12 + 10] = 0x18; validISO[0x440 + 12 + 11] = 0x20
        let nameBytes = Array("opening.bnr\0".utf8)
        validISO.replaceSubrange((0x440 + 24)..<(0x440 + 24 + nameBytes.count), with: nameBytes)
        for (i, b) in "BNR1".utf8.enumerated() { validISO[0x500 + i] = b }
        for off in stride(from: 0x520, to: 0x500 + 0x1820, by: 2) {
            validISO[off] = 0x80; validISO[off + 1] = 0x1F
        }
        let validURL = dir.appendingPathComponent("Melee.iso")
        try validISO.write(to: validURL)

        let gcGame = LibraryGame(
            game: GameRecord(canonicalKey: "rom:gc:melee", title: "Super Smash Bros. Melee", source: .rom, platformSystem: .gameCube),
            installations: [GameInstallation(gameID: "g", buildVariant: .rom, installOwner: .user, installPath: validURL.path)]
        )
        let localProvider = LocalArtworkProvider(
            steamRoot: dir.appendingPathComponent("NoSteam"),
            retroArchThumbnailsRoot: dir.appendingPathComponent("NoRA"),
            esdeMediaRoot: dir.appendingPathComponent("NoESDE")
        )
        let dummyHTTP = MockArtworkHTTPClient { _ in ArtworkHTTPResponse(statusCode: 404) }
        let coverCands = try await localProvider.candidates(for: gcGame, slot: .cover, secrets: InMemorySecretStore(), httpClient: dummyHTTP)
        let iconCands = try await localProvider.candidates(for: gcGame, slot: .icon, secrets: InMemorySecretStore(), httpClient: dummyHTTP)
        #expect(coverCands.isEmpty)
        #expect(iconCands.count == 1)
    }

    @Test("Concurrent custom overrides and background refreshes never lose custom files, ScreenScraper re-hydrates, and large local covers stay cached across rescans")
    func concurrentOverrideSafetyScreenScraperHydrationAndLargeLocalRescan() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-art-concurrent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
        let repo = LibraryRepository(database: db)
        let cacheDir = dir.appendingPathComponent("ArtworkCache", isDirectory: true)
        let cache = ArtworkDiskCache(rootDirectory: cacheDir, maxBytes: 10 * 1024 * 1024)
        let secrets = InMemorySecretStore(initial: [
            KeychainAccount.screenScraperDevID: "dev1",
            KeychainAccount.screenScraperDevPassword: "dev+pw",
            KeychainAccount.screenScraperUsername: "ssuser",
            KeychainAccount.screenScraperPassword: "ss+pass",
        ])

        let remotePNG = makeTestPNG(width: 400, height: 600, opaque: true)
        let mockHTTP = MockArtworkHTTPClient { req in
            let url = req.url!.absoluteString
            if url.contains("neoclone.screenscraper.fr/api2/mediaJeu.php") {
                guard url.contains("devid=dev1"), url.contains("sspassword=ss%2Bpass") else {
                    return ArtworkHTTPResponse(statusCode: 403)
                }
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: remotePNG)
            }
            if url.contains("cdn.example.com/art") {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: remotePNG)
            }
            return ArtworkHTTPResponse(statusCode: 404)
        }

        // Seed 6 games: 1 target for custom overrides, 4 for concurrent background refreshes, 1 for ScreenScraper + large local cover
        var items: [DiscoveredGameItem] = []
        for idx in 0..<6 {
            items.append(DiscoveredGameItem(
                canonicalKey: "steam:\(1000 + idx)", title: "Game \(idx)", source: .steam, platformSystem: .macOS,
                steamAppID: 1000 + idx, buildVariant: .macOS, installOwner: .steam,
                installPath: "/Steam/common/Game\(idx)"
            ))
        }
        try await repo.reconcileDiscoveredItems(items)
        let games = try await repo.fetchLibraryGames()
        let manager = ArtworkManager(repository: repo, cache: cache, secrets: secrets, httpClient: mockHTTP)

        // 1. Stress test: 25 rounds of overlapping custom override + 4 concurrent remote applies -> 0 missing custom files!
        let customTarget = games[0]
        for round in 0..<25 {
            let customFile = dir.appendingPathComponent("override-\(round).png")
            // Distinct image size per round so every custom file gets a distinct SHA-256 path
            try makeTestPNG(width: 240 + round * 2, height: 360 + round * 2, opaque: true).write(to: customFile)

            try await withThrowingTaskGroup(of: Void.self) { group in
                for bgIdx in 1...4 {
                    let bgGame = games[bgIdx]
                    let bgCand = ArtworkCandidate(
                        providerID: .steamCDN,
                        slot: .cover,
                        source: .remoteURL(URL(string: "https://cdn.example.com/art/\(bgIdx)/\(round).png")!),
                        label: "BG"
                    )
                    group.addTask {
                        _ = try? await manager.applyCandidate(bgCand, for: bgGame, isUserOverride: false)
                    }
                }
                group.addTask {
                    _ = try await manager.applyCustomLocalImage(at: customFile, for: customTarget, slot: .cover)
                }
                try await group.waitForAll()
            }

            let saved = try #require(try await repo.fetchLibraryGames().first(where: { $0.id == customTarget.id })?.artwork[.cover])
            let relPath = try #require(saved.localCachePath)
            #expect(FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(relPath).path))
        }

        // 2. ScreenScraper clear + hydrate round-trip supports real `neoclone.screenscraper.fr` subdomain
        // while rejecting lookalike hosts (`screenscraper.fr.evil.com`) and keeping SQLite clean!
        #expect(ScreenScraperArtworkProvider.authenticatedDownloadURL(
            for: URL(string: "https://screenscraper.fr.evil.com/api2/mediaJeu.php?media=box-2D")!,
            secrets: secrets
        ) == nil)
        #expect(ScreenScraperArtworkProvider.authenticatedDownloadURL(
            for: URL(string: "http://neoclone.screenscraper.fr/api2/mediaJeu.php?media=box-2D")!,
            secrets: secrets
        ) == nil)

        let ssGame = games[5]
        let ssCand = ArtworkCandidate(
            providerID: .screenScraper,
            slot: .cover,
            source: .remoteURL(URL(string: "https://neoclone.screenscraper.fr/api2/mediaJeu.php?devid=dev1&devpassword=dev%2Bpw&ssid=ssuser&sspassword=ss%2Bpass&media=box-2D")!),
            label: "box-2D (US)"
        )
        let appliedSS = try await manager.applyCandidate(ssCand, for: ssGame, isUserOverride: false)
        #expect(appliedSS.sourceURL?.contains("sspassword") == false)
        try await manager.clearAutomatedCache()
        #expect(await manager.unhydratedRemoteArtworkCount() >= 1)
        let restoredCount = await manager.hydrateClearedRemoteArtwork()
        #expect(restoredCount >= 1)
        let hydratedSS = try #require(try await repo.fetchLibraryGames().first(where: { $0.id == ssGame.id })?.artwork[.cover])
        #expect(hydratedSS.localCachePath != nil)
        #expect(hydratedSS.sourceURL?.contains("sspassword") == false)

        // 2b. Libretro stops immediately on first HTTP 429 (1 request, not 7-14!)
        let rateLimitHTTP = MockArtworkHTTPClient { _ in ArtworkHTTPResponse(statusCode: 429) }
        let snesGame = LibraryGame(
            game: GameRecord(canonicalKey: "rom:snes:rl", title: "Super Metroid", source: .rom, platformSystem: .snes),
            installations: [GameInstallation(gameID: "g", buildVariant: .rom, installOwner: .user, installPath: "/ROMs/snes/Super Metroid.sfc")]
        )
        do {
            _ = try await LibretroThumbnailsProvider().candidates(
                for: snesGame, slot: .hero, secrets: secrets, httpClient: rateLimitHTTP
            )
            Issue.record("Expected HTTP 429 error from LibretroThumbnailsProvider")
        } catch let err as ArtworkHTTPError {
            if case .httpStatus(429, _) = err {
                #expect(rateLimitHTTP.requests().count == 1)
            } else {
                Issue.record("Unexpected ArtworkHTTPError: \(err)")
            }
        }

        // 3. Large local cover (1200x1800 -> downsampled 600x900) stays cached across subsequent rescans!
        let largeCover = dir.appendingPathComponent("large-cover.png")
        try makeTestPNG(width: 1200, height: 1800, opaque: true).write(to: largeCover)
        let largeItem = DiscoveredGameItem(
            canonicalKey: "rom:snes:large", title: "Large Cover Game", source: .rom, platformSystem: .snes,
            buildVariant: .rom, installOwner: .user, installPath: "/ROMs/snes/Large.sfc",
            localArtworkHints: [.cover: largeCover.path],
            artworkDimensions: [.cover: (1200, 1800)]
        )
        try await repo.reconcileDiscoveredItems([largeItem])
        let largeGame = try #require(try await repo.fetchLibraryGames().first(where: { $0.game.canonicalKey == "rom:snes:large" }))
        let cachedLarge = try await manager.applyCandidate(
            ArtworkCandidate(providerID: .local, slot: .cover, source: .localFile(largeCover.path), label: "Sidecar"),
            for: largeGame,
            isUserOverride: false
        )
        #expect(cachedLarge.localCachePath != nil)
        #expect(cachedLarge.height == 900)
        // Rescan with unchanged largeCover file MUST keep localCachePath intact!
        try await repo.reconcileDiscoveredItems([largeItem])
        let afterLargeRescan = try #require(try await repo.fetchLibraryGames().first(where: { $0.game.canonicalKey == "rom:snes:large" })?.artwork[.cover])
        #expect(afterLargeRescan.localCachePath == cachedLarge.localCachePath)
    }

    @Test("EmbeddedROMArtworkExtractor reads PSP ISO-9660 ICON0.PNG and decodes GameCube BNR1 banners read-only")
    func embeddedROMArtworkExtraction() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-embedded-art-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build a minimal valid ISO-9660 image with root (LBA 18) -> PSP_GAME (LBA 19) -> ICON0.PNG (LBA 20)
        let sectorSize = 2048
        let iconPNG = makeTestPNG(width: 144, height: 80, opaque: false)
        var iso = Data(repeating: 0, count: 22 * sectorSize)

        func writeUInt32LE(_ val: UInt32, at offset: Int) {
            iso[offset] = UInt8(val & 0xFF)
            iso[offset + 1] = UInt8((val >> 8) & 0xFF)
            iso[offset + 2] = UInt8((val >> 16) & 0xFF)
            iso[offset + 3] = UInt8((val >> 24) & 0xFF)
        }
        func writeDirRecord(at offset: Int, name: String, lba: UInt32, size: UInt32, isDir: Bool) {
            let nameBytes = Array(name.utf8)
            let recLen = 33 + nameBytes.count + ((33 + nameBytes.count) % 2)
            iso[offset] = UInt8(recLen)
            writeUInt32LE(lba, at: offset + 2)
            writeUInt32LE(size, at: offset + 10)
            iso[offset + 25] = isDir ? 0x02 : 0x00
            iso[offset + 32] = UInt8(nameBytes.count)
            for (i, b) in nameBytes.enumerated() { iso[offset + 33 + i] = b }
        }

        // Sector 16: Primary Volume Descriptor
        let pvd = 16 * sectorSize
        iso[pvd] = 1
        for (i, b) in "CD001".utf8.enumerated() { iso[pvd + 1 + i] = b }
        writeUInt32LE(18, at: pvd + 156 + 2)
        writeUInt32LE(UInt32(sectorSize), at: pvd + 156 + 10)

        // Sector 18: Root directory containing PSP_GAME
        writeDirRecord(at: 18 * sectorSize, name: "PSP_GAME", lba: 19, size: UInt32(sectorSize), isDir: true)
        // Sector 19: PSP_GAME directory containing ICON0.PNG;1
        writeDirRecord(at: 19 * sectorSize, name: "ICON0.PNG;1", lba: 20, size: UInt32(iconPNG.count), isDir: false)
        // Sector 20: ICON0.PNG payload
        iso.replaceSubrange((20 * sectorSize)..<(20 * sectorSize + iconPNG.count), with: iconPNG)

        let isoURL = dir.appendingPathComponent("Persona3.iso")
        try iso.write(to: isoURL)

        let extracted = EmbeddedROMArtworkExtractor.extractISO9660File(fromISO: isoURL, path: "PSP_GAME/ICON0.PNG")
        #expect(extracted == iconPNG)

        // Synthetic GameCube BNR1 96x32 RGB5A3 banner decodes to valid 96x32 PNG
        var bnr = Data(repeating: 0, count: 0x1820)
        for (i, b) in "BNR1".utf8.enumerated() { bnr[i] = b }
        // Fill pixels with opaque RGB555 blue (0x801F)
        for off in stride(from: 0x20, to: 0x1820, by: 2) {
            bnr[off] = 0x80
            bnr[off + 1] = 0x1F
        }
        let decodedBanner = try #require(EmbeddedROMArtworkExtractor.decodeGameCubeBannerToPNG(bnr))
        let src = try #require(CGImageSourceCreateWithData(decodedBanner as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 96)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 32)
    }

    @Test("ArtworkManager enforces provider priority, isolates failures, preserves user overrides, and resets cleanly")
    func managerOrchestrationRemoteProvidersAndOverrides() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-art-mgr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
        let repo = LibraryRepository(database: db)
        let cache = ArtworkDiskCache(rootDirectory: dir.appendingPathComponent("ArtworkCache", isDirectory: true))
        let secrets = InMemorySecretStore(initial: [
            KeychainAccount.steamGridDBAPIKey: "test-sgdb-key",
            KeychainAccount.igdbClientID: "test-client",
            KeychainAccount.igdbClientSecret: "test-secret",
        ])

        let steamPNG = makeTestPNG(width: 600, height: 900, opaque: true)
        let sgdbPNG = makeTestPNG(width: 400, height: 600, opaque: true)
        let customFile = dir.appendingPathComponent("my-custom-cover.png")
        try makeTestPNG(width: 500, height: 750, opaque: true).write(to: customFile)

        let mockHTTP = MockArtworkHTTPClient { req in
            let url = req.url!.absoluteString
            if url.contains("shared.fastly.steamstatic.com") && url.hasSuffix("library_600x900_2x.jpg") {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/jpeg"], data: req.httpMethod == "HEAD" ? Data() : steamPNG)
            }
            if url.contains("steamgriddb.com/api/v2/games/steam/1145360") {
                #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-sgdb-key")
                return ArtworkHTTPResponse(statusCode: 200, data: Data(#"{"success":true,"data":{"id":999}}"#.utf8))
            }
            if url.contains("steamgriddb.com/api/v2/grids/game/999") {
                return ArtworkHTTPResponse(statusCode: 200, data: Data(#"{"success":true,"data":[{"url":"https://cdn2.steamgriddb.com/grid/custom.png","thumb":"https://cdn2.steamgriddb.com/thumb/custom.png","width":400,"height":600,"style":"alternate"}]}"#.utf8))
            }
            if url.contains("cdn2.steamgriddb.com/grid/custom.png") {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: sgdbPNG)
            }
            if url.contains("id.twitch.tv/oauth2/token") {
                return ArtworkHTTPResponse(statusCode: 500) // Simulate IGDB outage to verify provider error isolation!
            }
            return ArtworkHTTPResponse(statusCode: 404)
        }

        // Seed Hades in SQLite
        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(
                canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
                steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam,
                installPath: "/Steam/common/Hades"
            ),
        ])
        let hades = try #require(try await repo.fetchLibraryGames().first)

        let manager = ArtworkManager(
            repository: repo,
            cache: cache,
            secrets: secrets,
            httpClient: mockHTTP,
            providers: [
                LocalArtworkProvider(
                    steamRoot: dir.appendingPathComponent("NoSteam"),
                    retroArchThumbnailsRoot: dir.appendingPathComponent("NoRA"),
                    esdeMediaRoot: dir.appendingPathComponent("NoESDE")
                ),
                SteamCDNArtworkProvider(),
                SteamGridDBArtworkProvider(),
                IGDBArtworkProvider(),
            ]
        )

        // Prioritize SteamGridDB above Steam CDN and enable IGDB (which returns 500)
        let configs = [
            ArtworkProviderConfig(providerID: .steamGridDB, isEnabled: true),
            ArtworkProviderConfig(providerID: .steamCDN, isEnabled: true),
            ArtworkProviderConfig(providerID: .igdb, isEnabled: true),
        ]

        let report = await manager.fetchCandidates(for: hades, slot: .cover, configs: configs)
        #expect(report.candidates.count == 2)
        #expect(report.candidates[0].providerID == .steamGridDB)
        #expect(report.candidates[1].providerID == .steamCDN)
        #expect(report.providerErrors[.igdb] != nil)

        // 1. User applies a custom local image override -> isUserOverride = true
        let customRecord = try await manager.applyCustomLocalImage(at: customFile, for: hades, slot: .cover)
        #expect(customRecord.isUserOverride == true)
        #expect(customRecord.providerID == ArtworkProviderID.userCustom.rawValue)
        #expect(customRecord.localCachePath?.hasPrefix("custom/cover/") == true)

        // 2. Automated scrape MUST skip the user-overridden cover slot!
        let refreshedAfterCustom = try #require(try await repo.fetchLibraryGames().first)
        let scrapeSummary = await manager.scrapeAllSlots(for: refreshedAfterCustom, configs: configs, overwriteNonUser: true)
        #expect(scrapeSummary.skippedUserOverrides.contains(.cover))
        let stillCustom = try #require(try await repo.fetchLibraryGames().first?.artwork[.cover])
        #expect(stillCustom.isUserOverride == true)
        #expect(stillCustom.providerID == ArtworkProviderID.userCustom.rawValue)

        // 3. Reset slot clears override and falls back to top-priority provider (SteamGridDB)
        let resetRecord = try await manager.resetSlot(.cover, for: refreshedAfterCustom, configs: configs)
        #expect(resetRecord?.isUserOverride == false)
        #expect(resetRecord?.providerID == ArtworkProviderID.steamGridDB.rawValue)
        #expect(resetRecord?.width == 400 && resetRecord?.height == 600)
    }

    @Test("ConsoleArtPackResolver resolves custom icons/banners and blocks symlink escapes")
    func consoleArtPackResolutionAndConfinement() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-console-pack-\(UUID().uuidString)", isDirectory: true)
        let packDir = dir.appendingPathComponent("Pack", isDirectory: true)
        let bannersDir = packDir.appendingPathComponent("banners", isDirectory: true)
        try FileManager.default.createDirectory(at: bannersDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let gbaIcon = packDir.appendingPathComponent("gba.png")
        let snesBanner = bannersDir.appendingPathComponent("snes.png")
        let outsideFile = dir.appendingPathComponent("secret.png")
        try Data("icon".utf8).write(to: gbaIcon)
        try Data("banner".utf8).write(to: snesBanner)
        try Data("outside".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: packDir.appendingPathComponent("psp.png"), withDestinationURL: outsideFile)

        #expect(ConsoleArtPackResolver.iconPath(for: .gameBoyAdvance, in: packDir.path) == gbaIcon.resolvingSymlinksInPath().path)
        #expect(ConsoleArtPackResolver.bannerPath(for: .snes, in: packDir.path) == snesBanner.resolvingSymlinksInPath().path)
        // Symlink escaping the pack folder MUST be rejected!
        #expect(ConsoleArtPackResolver.iconPath(for: .psp, in: packDir.path) == nil)
        #expect(ConsoleArtPackResolver.iconPath(for: .n64, in: packDir.path) == nil)
    }

    @Test("scrapeCoverOnly distinguishes transient network failures from definitive 404 not-found and success")
    func scrapeCoverOnlyTransientVsDefinitiveOutcomes() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-cover-outcomes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let db = try SQLiteDatabase(path: dir.appendingPathComponent("lib.sqlite").path)
        let repo = LibraryRepository(database: db)
        let cache = ArtworkDiskCache(rootDirectory: dir.appendingPathComponent("Cache", isDirectory: true))
        let item = DiscoveredGameItem(
            canonicalKey: "steam:1145360", title: "Hades", source: .steam, platformSystem: .macOS,
            steamAppID: 1145360, buildVariant: .macOS, installOwner: .steam, installPath: "/Steam/common/Hades"
        )
        try await repo.reconcileDiscoveredItems([item])
        let game = try #require(try await repo.fetchLibraryGames().first)
        let configs = [ArtworkProviderConfig(providerID: .steamCDN, isEnabled: true)]

        // 1. Offline / URLError -> MUST return `.transientFailure` so AppState retries when online!
        let offlineHTTP = MockArtworkHTTPClient { _ in throw URLError(.notConnectedToInternet) }
        let offlineMgr = ArtworkManager(repository: repo, cache: cache, secrets: InMemorySecretStore(), httpClient: offlineHTTP, providers: [SteamCDNArtworkProvider()])
        #expect(await offlineMgr.scrapeCoverOnly(for: game, configs: configs) == .transientFailure)

        // 2. Definitive 404 -> MUST return `.definitiveNotFound`
        let notFoundHTTP = MockArtworkHTTPClient { _ in ArtworkHTTPResponse(statusCode: 404) }
        let notFoundMgr = ArtworkManager(repository: repo, cache: cache, secrets: InMemorySecretStore(), httpClient: notFoundHTTP, providers: [SteamCDNArtworkProvider()])
        #expect(await notFoundMgr.scrapeCoverOnly(for: game, configs: configs) == .definitiveNotFound)

        // 3. HTTP 200 valid PNG -> MUST return `.updated`
        let validPNG = makeTestPNG(width: 600, height: 900, opaque: true)
        let okHTTP = MockArtworkHTTPClient { req in
            if req.url?.absoluteString.contains("library_600x900_2x.jpg") == true {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"], data: req.httpMethod == "HEAD" ? Data() : validPNG)
            }
            return ArtworkHTTPResponse(statusCode: 404)
        }
        let okMgr = ArtworkManager(repository: repo, cache: cache, secrets: InMemorySecretStore(), httpClient: okHTTP, providers: [SteamCDNArtworkProvider()])
        #expect(await okMgr.scrapeCoverOnly(for: game, configs: configs) == .updated)
    }
}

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

        // 5. Clear automated cache preserves custom/ user overrides!
        try await cache.clearCache(includeUserOverrides: false)
        #expect(!FileManager.default.fileExists(atPath: coverEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: logoEntry.absolutePath))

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
        let oldEntry = try await cache.storeImageData(makeUniquePNG(seed: 2), slot: .cover, isUserOverride: false)
        // Age oldEntry so it is guaranteed oldest for LRU
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-3600)],
            ofItemAtPath: oldEntry.absolutePath
        )
        let protectedEntry = try await cache.storeImageData(makeUniquePNG(seed: 3), slot: .cover, isUserOverride: false)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-1800)],
            ofItemAtPath: protectedEntry.absolutePath
        )

        // Store a third automated image while protecting `protectedEntry.relativePath`
        let newestEntry = try await cache.storeImageData(
            makeUniquePNG(seed: 4),
            slot: .cover,
            isUserOverride: false,
            protectedRelativePaths: [protectedEntry.relativePath]
        )

        #expect(!FileManager.default.fileExists(atPath: oldEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: customEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: protectedEntry.absolutePath))
        #expect(FileManager.default.fileExists(atPath: newestEntry.absolutePath))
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
            KeychainAccount.igdbClientSecret: "csec",
            KeychainAccount.screenScraperUsername: "ssuser",
            KeychainAccount.screenScraperPassword: "sspass",
        ])

        let mockHTTP = MockArtworkHTTPClient { req in
            let url = req.url!.absoluteString
            if url.contains("thumbnails.libretro.com/Nintendo%20-%20Game%20Boy%20Advance/Named_Boxarts/Metroid%20Fusion%20(USA).png") {
                return ArtworkHTTPResponse(statusCode: 200, headers: ["Content-Type": "image/png"])
            }
            if url.contains("api.screenscraper.fr/api2/jeuInfos.php") {
                let body = #"{"response":{"jeu":{"medias":[{"type":"box-2D","region":"us","url":"https://media.screenscraper.fr/box.png"},{"type":"box-2D","region":"jp","url":"http://insecure.example.com/box.png"}]}}}"#
                return ArtworkHTTPResponse(statusCode: 200, data: Data(body.utf8))
            }
            if url.contains("id.twitch.tv/oauth2/token") {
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

        // ScreenScraper MUST filter out non-HTTPS http:// media URLs!
        let ss = try await ScreenScraperArtworkProvider().candidates(for: gbaGame, slot: .cover, secrets: secrets, httpClient: mockHTTP)
        #expect(ss.count == 1)
        #expect(ss[0].sourceReferenceString == "https://media.screenscraper.fr/box.png")

        // IGDB caches the Twitch OAuth token in memory across calls (only 1 token POST for 2 queries!)
        let igdb = IGDBArtworkProvider()
        let first = try await igdb.candidates(for: gbaGame, slot: .cover, secrets: secrets, httpClient: mockHTTP)
        let second = try await igdb.candidates(for: gbaGame, slot: .icon, secrets: secrets, httpClient: mockHTTP)
        #expect(first.count == 1)
        #expect(second.count == 1)
        let tokenPosts = mockHTTP.requests().filter { $0.contains("id.twitch.tv/oauth2/token") }
        #expect(tokenPosts.count == 1)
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
}

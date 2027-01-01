import Foundation

public struct ArtworkFetchReport: Sendable {
    public let candidates: [ArtworkCandidate]
    public let providerErrors: [ArtworkProviderID: String]

    public init(candidates: [ArtworkCandidate], providerErrors: [ArtworkProviderID: String]) {
        self.candidates = candidates
        self.providerErrors = providerErrors
    }
}

public struct ArtworkScrapeSummary: Sendable, Equatable {
    public let updatedSlots: [ArtworkSlot]
    public let skippedUserOverrides: [ArtworkSlot]
    public let failedProviders: [ArtworkProviderID: String]
}

/// Orchestrates multi-slot artwork discovery, provider prioritization, Keychain credential lookup,
/// strictly local bounded caching (`ArtworkDiskCache`), and SQLite persistence (`LibraryRepository`).
/// Zero idle polling: executes strictly on user-triggered requests (Change Artwork, Refresh, Settings).
public actor ArtworkManager {
    private let repository: LibraryRepository
    private let cache: ArtworkDiskCache
    private let secrets: any SecretStore
    private let httpClient: any ArtworkHTTPClient
    private let providersByID: [ArtworkProviderID: any ArtworkProvider]
    /// Monotonically incremented whenever `clearAutomatedCache()` runs so an in-flight download
    /// cannot publish a DB reference to a cache file that was just cleared.
    private var cacheEpoch: UInt64 = 0

    /// FIFO async serialization gate preventing actor-reentrancy interleaving across multi-await
    /// disk + SQLite commit phases (read protected paths -> write/evict -> upsert DB -> reclaim old).
    private var isCacheMutationActive = false
    private var cacheMutationWaiters: [CheckedContinuation<Void, Never>] = []

    private func withCacheMutationLock<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        if isCacheMutationActive {
            await withCheckedContinuation { continuation in
                cacheMutationWaiters.append(continuation)
            }
        }
        isCacheMutationActive = true
        defer {
            if !cacheMutationWaiters.isEmpty {
                let next = cacheMutationWaiters.removeFirst()
                next.resume()
            } else {
                isCacheMutationActive = false
            }
        }
        return try await body()
    }

    public init(
        repository: LibraryRepository,
        cache: ArtworkDiskCache = ArtworkDiskCache(),
        secrets: any SecretStore = KeychainStore(),
        httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient(),
        providers: [any ArtworkProvider]? = nil
    ) {
        self.repository = repository
        self.cache = cache
        self.secrets = secrets
        self.httpClient = httpClient

        let list = providers ?? [
            LocalArtworkProvider(),
            SteamCDNArtworkProvider(),
            LibretroThumbnailsProvider(),
            RetroAchievementsArtworkProvider(),
            SteamGridDBArtworkProvider(),
            ScreenScraperArtworkProvider(),
            IGDBArtworkProvider(),
        ]
        var map: [ArtworkProviderID: any ArtworkProvider] = [:]
        for p in list {
            map[p.providerID] = p
        }
        self.providersByID = map
    }

    public func isProviderReady(_ providerID: ArtworkProviderID) -> Bool {
        providersByID[providerID]?.isAvailable(secrets: secrets) ?? false
    }

    /// Downloads remote preview bytes strictly through the guarded HTTPS client (`HTTPSRedirectGuardDelegate`
    /// + streaming byte cap) so candidate previews enforce the exact same security & size policy as applies.
    public func fetchPreviewImageData(from url: URL, maxBytes: Int = 6 * 1024 * 1024) async throws -> Data {
        let response = try await httpClient.send(URLRequest(url: url), maxBytes: maxBytes)
        guard (200..<300).contains(response.statusCode) else {
            throw ArtworkHTTPError.httpStatus(response.statusCode, url)
        }
        return response.data
    }

    /// Queries all enabled, credential-ready providers in user priority order for a game & artwork slot.
    /// Isolates per-provider failures so one offline/rate-limited service never blocks local or other providers.
    public func fetchCandidates(
        for game: LibraryGame,
        slot: ArtworkSlot,
        configs: [ArtworkProviderConfig]
    ) async -> ArtworkFetchReport {
        let orderedEnabled = ArtworkProviderConfig.reconciled(configs)
            .filter(\.isEnabled)
            .compactMap { cfg -> (Int, any ArtworkProvider)? in
                guard let provider = providersByID[cfg.providerID],
                      provider.isAvailable(secrets: secrets)
                else { return nil }
                return (0, provider)
            }
            .enumerated()
            .map { (idx, pair) in (idx, pair.1) }

        var buckets: [Int: [ArtworkCandidate]] = [:]
        var errors: [ArtworkProviderID: String] = [:]

        await withTaskGroup(of: (Int, ArtworkProviderID, Result<[ArtworkCandidate], any Error>).self) { group in
            for (rank, provider) in orderedEnabled {
                let providerID = provider.providerID
                let secretsRef = self.secrets
                let clientRef = self.httpClient
                group.addTask {
                    do {
                        let list = try await provider.candidates(
                            for: game,
                            slot: slot,
                            secrets: secretsRef,
                            httpClient: clientRef
                        )
                        return (rank, providerID, .success(list))
                    } catch {
                        return (rank, providerID, .failure(error))
                    }
                }
            }

            for await (rank, providerID, result) in group {
                switch result {
                case let .success(items):
                    buckets[rank] = items
                case let .failure(err):
                    errors[providerID] = err.localizedDescription
                }
            }
        }

        var merged: [ArtworkCandidate] = []
        var seenIDs: Set<String> = []
        for rank in buckets.keys.sorted() {
            for item in buckets[rank] ?? [] where seenIDs.insert(item.id).inserted {
                merged.append(item)
            }
        }

        return ArtworkFetchReport(candidates: merged, providerErrors: errors)
    }

    /// Downloads (if remote) outside the mutation lock, then atomically commits disk cache + SQLite
    /// inside `withCacheMutationLock` so concurrent refreshes, custom overrides, and cache clears
    /// can never interleave or delete uncommitted files.
    @discardableResult
    public func applyCandidate(
        _ candidate: ArtworkCandidate,
        for game: LibraryGame,
        isUserOverride: Bool
    ) async throws -> GameArtworkRecord {
        let startEpoch = cacheEpoch

        // Network download runs outside the cache mutation lock so downloads remain fast & concurrent.
        let downloadedRemoteData: Data?
        switch candidate.source {
        case let .remoteURL(url):
            let response = try await httpClient.send(URLRequest(url: url), maxBytes: 15 * 1024 * 1024)
            guard (200..<300).contains(response.statusCode) else {
                throw ArtworkHTTPError.httpStatus(response.statusCode, url)
            }
            downloadedRemoteData = response.data
        case .localFile, .embeddedData:
            downloadedRemoteData = nil
        }

        return try await withCacheMutationLock {
            if !isUserOverride && cacheEpoch != startEpoch {
                throw CancellationError()
            }

            let previousCachePath = (try? await repository.fetchArtworkCachePath(gameID: game.id, slot: candidate.slot))
                ?? game.artwork[candidate.slot]?.localCachePath
            let protected = try await repository.fetchReferencedArtworkCachePaths()
            let cached: CachedArtworkEntry
            let storedFingerprint: String

            switch candidate.source {
            case let .localFile(path):
                let url = URL(fileURLWithPath: path)
                cached = try await cache.storeImageFile(
                    at: url,
                    slot: candidate.slot,
                    isUserOverride: isUserOverride,
                    protectedRelativePaths: protected
                )
                storedFingerprint = ImageHeaderProbe.fileFingerprint(atPath: path) ?? cached.sha256
            case .remoteURL:
                cached = try await cache.storeImageData(
                    downloadedRemoteData ?? Data(),
                    slot: candidate.slot,
                    isUserOverride: isUserOverride,
                    protectedRelativePaths: protected
                )
                storedFingerprint = cached.sha256
            case let .embeddedData(data, _):
                cached = try await cache.storeImageData(
                    data,
                    slot: candidate.slot,
                    isUserOverride: isUserOverride,
                    protectedRelativePaths: protected
                )
                storedFingerprint = cached.sha256
            }

            if !cached.evictedRelativePaths.isEmpty {
                try? await repository.clearArtworkCachePaths(cached.evictedRelativePaths)
            }

            let record = GameArtworkRecord(
                id: game.artwork[candidate.slot]?.id ?? UUID().uuidString.lowercased(),
                gameID: game.id,
                slot: candidate.slot,
                providerID: isUserOverride && candidate.providerID == .userCustom
                    ? ArtworkProviderID.userCustom.rawValue
                    : candidate.providerID.rawValue,
                sourceURL: candidate.sourceReferenceString,
                localCachePath: cached.relativePath,
                isUserOverride: isUserOverride,
                width: cached.width,
                height: cached.height,
                updatedAt: Date()
            )
            try await repository.upsertArtwork(record, sourceFingerprint: storedFingerprint)

            // Fail closed: reclaim replaced file ONLY when SQLite confirms zero remaining references.
            if let oldPath = previousCachePath,
               oldPath != cached.relativePath,
               let stillReferenced = try? await repository.fetchReferencedArtworkCachePaths(),
               !stillReferenced.contains(oldPath) {
                await cache.removeFileIfPresent(relativePath: oldPath)
            }

            return record
        }
    }

    /// Validates, downsamples, caches, and persists a user-picked or drag-and-dropped local image as an override
    /// atomically under `withCacheMutationLock`.
    @discardableResult
    public func applyCustomLocalImage(
        at fileURL: URL,
        for game: LibraryGame,
        slot: ArtworkSlot
    ) async throws -> GameArtworkRecord {
        try await withCacheMutationLock {
            let previousCachePath = (try? await repository.fetchArtworkCachePath(gameID: game.id, slot: slot))
                ?? game.artwork[slot]?.localCachePath
            let protected = try await repository.fetchReferencedArtworkCachePaths()
            let cached = try await cache.storeImageFile(
                at: fileURL,
                slot: slot,
                isUserOverride: true,
                protectedRelativePaths: protected
            )

            if !cached.evictedRelativePaths.isEmpty {
                try? await repository.clearArtworkCachePaths(cached.evictedRelativePaths)
            }

            let record = GameArtworkRecord(
                id: game.artwork[slot]?.id ?? UUID().uuidString.lowercased(),
                gameID: game.id,
                slot: slot,
                providerID: ArtworkProviderID.userCustom.rawValue,
                sourceURL: fileURL.standardizedFileURL.path,
                localCachePath: cached.relativePath,
                isUserOverride: true,
                width: cached.width,
                height: cached.height,
                updatedAt: Date()
            )
            try await repository.upsertArtwork(record, sourceFingerprint: cached.sha256)

            if let oldPath = previousCachePath,
               oldPath != cached.relativePath,
               let stillReferenced = try? await repository.fetchReferencedArtworkCachePaths(),
               !stillReferenced.contains(oldPath) {
                await cache.removeFileIfPresent(relativePath: oldPath)
            }
            return record
        }
    }

    /// Clears a slot's user override, reclaims any detached custom cache file under `withCacheMutationLock`,
    /// and populates the slot automatically from enabled providers.
    public func resetSlot(
        _ slot: ArtworkSlot,
        for game: LibraryGame,
        configs: [ArtworkProviderConfig]
    ) async throws -> GameArtworkRecord? {
        try await withCacheMutationLock {
            let previousCachePath = (try? await repository.fetchArtworkCachePath(gameID: game.id, slot: slot))
                ?? game.artwork[slot]?.localCachePath
            try await repository.deleteArtwork(gameID: game.id, slot: slot)

            if let oldPath = previousCachePath,
               let stillReferenced = try? await repository.fetchReferencedArtworkCachePaths(),
               !stillReferenced.contains(oldPath) {
                await cache.removeFileIfPresent(relativePath: oldPath)
            }
        }

        var strippedArtwork = game.artwork
        strippedArtwork.removeValue(forKey: slot)
        let refreshedGame = LibraryGame(
            game: game.game,
            installations: game.installations,
            override: game.override,
            artwork: strippedArtwork,
            totalPlaytimeSeconds: game.totalPlaytimeSeconds,
            lastPlayedAt: game.lastPlayedAt
        )

        let report = await fetchCandidates(for: refreshedGame, slot: slot, configs: configs)
        for candidate in report.candidates {
            if let applied = try? await applyCandidate(candidate, for: refreshedGame, isUserOverride: false) {
                return applied
            }
        }
        return nil
    }

    public enum CoverHydrationOutcome: Sendable, Equatable {
        case updated
        case definitiveNotFound
        case transientFailure
    }

    /// Fast single-slot cover hydration for startup scans: fetches ONLY `.cover`, stops on the
    /// first working provider candidate (skipping hero/logo/icon until Game Details is opened),
    /// and distinguishes definitive not-found from transient network/HTTP errors so offline launches
    /// NEVER permanently suppress cover hydration.
    public func scrapeCoverOnly(
        for game: LibraryGame,
        configs: [ArtworkProviderConfig]
    ) async -> CoverHydrationOutcome {
        if let existing = game.artwork[.cover] {
            if existing.isUserOverride { return .definitiveNotFound }
            if let rel = existing.localCachePath, !rel.isEmpty {
                let abs = cache.rootDirectory.appendingPathComponent(rel).path
                if FileManager.default.fileExists(atPath: abs) {
                    return .definitiveNotFound
                }
            }
            if let src = existing.sourceURL, src.hasPrefix("/"),
               FileManager.default.fileExists(atPath: src) {
                return .definitiveNotFound
            }
        }

        let ordered = ArtworkProviderConfig.reconciled(configs)
            .filter(\.isEnabled)

        var sawTransientError = false

        for cfg in ordered {
            guard let provider = providersByID[cfg.providerID],
                  provider.isAvailable(secrets: secrets)
            else { continue }

            // Fast path for Steam CDN covers: stop on the very first reachable variant.
            if cfg.providerID == .steamCDN, let appID = game.game.steamAppID {
                let base = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(appID)"
                for (path, label, w, h) in [
                    ("library_600x900_2x.jpg", "Vertical Cover (2x)", 600, 900),
                    ("library_capsule.jpg", "Library Capsule", 600, 900),
                    ("header.jpg", "Header Banner", 460, 215),
                ] {
                    guard let url = URL(string: "\(base)/\(path)") else { continue }
                    let candidate = ArtworkCandidate(
                        providerID: .steamCDN,
                        slot: .cover,
                        source: .remoteURL(url),
                        previewURL: url,
                        label: label,
                        width: w,
                        height: h
                    )
                    do {
                        _ = try await applyCandidate(candidate, for: game, isUserOverride: false)
                        return .updated
                    } catch let ArtworkHTTPError.httpStatus(code, _) where code == 404 || code == 410 {
                        continue
                    } catch {
                        sawTransientError = true
                    }
                }
                continue
            }

            do {
                let candidates = try await provider.candidates(
                    for: game,
                    slot: .cover,
                    secrets: secrets,
                    httpClient: httpClient
                )
                for candidate in candidates {
                    do {
                        _ = try await applyCandidate(candidate, for: game, isUserOverride: false)
                        return .updated
                    } catch let ArtworkHTTPError.httpStatus(code, _) where code == 404 || code == 410 {
                        continue
                    } catch {
                        sawTransientError = true
                    }
                }
            } catch let ArtworkHTTPError.httpStatus(code, _) where code == 404 || code == 410 {
                continue
            } catch {
                sawTransientError = true
            }
        }
        return sawTransientError ? .transientFailure : .definitiveNotFound
    }

    /// Scrapes all four artwork slots (`cover`, `hero`, `logo`, `icon`) for a game using enabled providers
    /// in priority order. Always preserves `is_user_override = true` slots.
    public func scrapeAllSlots(
        for game: LibraryGame,
        configs: [ArtworkProviderConfig],
        overwriteNonUser: Bool = true
    ) async -> ArtworkScrapeSummary {
        var updated: [ArtworkSlot] = []
        var skippedOverrides: [ArtworkSlot] = []
        var failedProviders: [ArtworkProviderID: String] = [:]

        for slot in ArtworkSlot.allCases {
            if let existing = game.artwork[slot] {
                if existing.isUserOverride {
                    skippedOverrides.append(slot)
                    continue
                }
                if !overwriteNonUser, let rel = existing.localCachePath, !rel.isEmpty {
                    let abs = cache.rootDirectory.appendingPathComponent(rel).path
                    if FileManager.default.fileExists(atPath: abs) {
                        continue
                    }
                }
            }

            let report = await fetchCandidates(for: game, slot: slot, configs: configs)
            for (pid, msg) in report.providerErrors {
                failedProviders[pid] = msg
            }

            for candidate in report.candidates {
                if (try? await applyCandidate(candidate, for: game, isUserOverride: false)) != nil {
                    updated.append(slot)
                    break
                }
            }
        }

        return ArtworkScrapeSummary(
            updatedSlots: updated,
            skippedUserOverrides: skippedOverrides,
            failedProviders: failedProviders
        )
    }

    /// Re-hydrates non-override remote artwork (including authenticated ScreenScraper URLs via Keychain)
    /// and embedded ROM artwork (`embedded://`) whose local cache files were cleared or evicted.
    public func hydrateClearedRemoteArtwork() async -> Int {
        guard let missing = try? await repository.fetchUnhydratedRemoteArtwork(), !missing.isEmpty else {
            return 0
        }
        guard let allGames = try? await repository.fetchLibraryGames() else { return 0 }
        let gamesByID = Dictionary(uniqueKeysWithValues: allGames.map { ($0.id, $0) })

        var restored = 0
        for record in missing {
            guard let game = gamesByID[record.gameID],
                  let urlStr = record.sourceURL,
                  let providerID = ArtworkProviderID(rawValue: record.providerID)
            else { continue }

            // Re-extract embedded PSP/GameCube art locally from the ROM ISO if its cache was cleared.
            if urlStr.hasPrefix("embedded://"),
               let localProvider = providersByID[.local],
               let localCandidates = try? await localProvider.candidates(
                for: game, slot: record.slot, secrets: secrets, httpClient: httpClient
               ),
               let embeddedMatch = localCandidates.first(where: {
                   if case .embeddedData = $0.source { return true }
                   return false
               }) {
                if (try? await applyCandidate(embeddedMatch, for: game, isUserOverride: false)) != nil {
                    restored += 1
                }
                continue
            }

            guard let storedURL = URL(string: urlStr),
                  storedURL.scheme?.lowercased() == "https"
            else { continue }

            let downloadURL: URL
            if providerID == .screenScraper {
                guard let authed = ScreenScraperArtworkProvider.authenticatedDownloadURL(for: storedURL, secrets: secrets) else {
                    continue
                }
                downloadURL = authed
            } else {
                downloadURL = storedURL
            }

            let candidate = ArtworkCandidate(
                providerID: providerID,
                slot: record.slot,
                source: .remoteURL(downloadURL),
                previewURL: downloadURL,
                label: "Restored Artwork",
                width: record.width,
                height: record.height
            )
            if (try? await applyCandidate(candidate, for: game, isUserOverride: false)) != nil {
                restored += 1
            }
        }
        return restored
    }

    public func cacheDiskUsage() async -> ArtworkCacheDiskUsage {
        let activeCustom = try? await repository.fetchReferencedCustomArtworkCachePaths()
        return await cache.diskUsageSummary(activeCustomPaths: activeCustom)
    }

    public func cacheDiskUsageBytes() async -> Int64 {
        await cacheDiskUsage().totalBytes
    }

    public func unhydratedRemoteArtworkCount() async -> Int {
        (try? await repository.fetchUnhydratedRemoteArtwork().count) ?? 0
    }

    public func clearAutomatedCache() async throws {
        try await withCacheMutationLock {
            cacheEpoch &+= 1
            let activeCustom = try await repository.fetchReferencedCustomArtworkCachePaths()
            try await cache.clearCache(includeUserOverrides: false, activeCustomRelativePaths: activeCustom)
            try await repository.clearNonOverrideArtworkCachePaths()
        }
    }
}

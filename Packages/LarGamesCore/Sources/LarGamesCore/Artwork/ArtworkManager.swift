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

    /// Downloads (if remote) or reads (if local/embedded) a candidate, caches a downsampled copy inside
    /// `ArtworkCache/`, and persists the `GameArtworkRecord` into SQLite.
    @discardableResult
    public func applyCandidate(
        _ candidate: ArtworkCandidate,
        for game: LibraryGame,
        isUserOverride: Bool
    ) async throws -> GameArtworkRecord {
        let startEpoch = cacheEpoch
        let previousCachePath = game.artwork[candidate.slot]?.localCachePath

        // Download any remote bytes BEFORE querying protected paths and writing to disk.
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

        // If `clearAutomatedCache()` ran while an automated download was in flight, abort publishing stale cache.
        if !isUserOverride && cacheEpoch != startEpoch {
            throw CancellationError()
        }

        // Propagate DB errors rather than silently falling back to an empty protected set!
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
            // Keep source file fingerprint so passive rescans don't see a false mismatch vs cached JPEG.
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

        // Immediately reclaim a replaced custom file if no other game references it.
        if let oldPath = previousCachePath, oldPath != cached.relativePath {
            let stillReferenced = (try? await repository.fetchReferencedArtworkCachePaths()) ?? []
            if !stillReferenced.contains(oldPath) {
                await cache.removeFileIfPresent(relativePath: oldPath)
            }
        }

        return record
    }

    /// Validates, downsamples, caches, and persists a user-picked or drag-and-dropped local image as an override.
    @discardableResult
    public func applyCustomLocalImage(
        at fileURL: URL,
        for game: LibraryGame,
        slot: ArtworkSlot
    ) async throws -> GameArtworkRecord {
        let previousCachePath = game.artwork[slot]?.localCachePath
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

        if let oldPath = previousCachePath, oldPath != cached.relativePath {
            let stillReferenced = (try? await repository.fetchReferencedArtworkCachePaths()) ?? []
            if !stillReferenced.contains(oldPath) {
                await cache.removeFileIfPresent(relativePath: oldPath)
            }
        }
        return record
    }

    /// Clears a slot's user override, reclaims any detached custom cache file, and populates the slot
    /// automatically from enabled providers.
    public func resetSlot(
        _ slot: ArtworkSlot,
        for game: LibraryGame,
        configs: [ArtworkProviderConfig]
    ) async throws -> GameArtworkRecord? {
        let previousCachePath = game.artwork[slot]?.localCachePath
        try await repository.deleteArtwork(gameID: game.id, slot: slot)

        if let oldPath = previousCachePath {
            let stillReferenced = (try? await repository.fetchReferencedArtworkCachePaths()) ?? []
            if !stillReferenced.contains(oldPath) {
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
                if !overwriteNonUser && existing.localCachePath != nil {
                    continue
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

    /// Re-downloads any non-override remote artwork records whose local cache files were cleared or evicted.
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
                  let url = URL(string: urlStr),
                  url.scheme?.lowercased() == "https",
                  let providerID = ArtworkProviderID(rawValue: record.providerID)
            else { continue }

            let candidate = ArtworkCandidate(
                providerID: providerID,
                slot: record.slot,
                source: .remoteURL(url),
                previewURL: url,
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
        let activeCustom = (try? await repository.fetchReferencedCustomArtworkCachePaths()) ?? []
        return await cache.diskUsageSummary(activeCustomPaths: activeCustom)
    }

    public func cacheDiskUsageBytes() async -> Int64 {
        await cacheDiskUsage().totalBytes
    }

    public func unhydratedRemoteArtworkCount() async -> Int {
        (try? await repository.fetchUnhydratedRemoteArtwork().count) ?? 0
    }

    public func clearAutomatedCache() async throws {
        cacheEpoch &+= 1
        let activeCustom = try await repository.fetchReferencedCustomArtworkCachePaths()
        try await cache.clearCache(includeUserOverrides: false, activeCustomRelativePaths: activeCustom)
        try await repository.clearNonOverrideArtworkCachePaths()
    }
}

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
/// Zero idle polling: executes strictly on user-triggered requests (Change Artwork, Re-scrape, Settings).
public actor ArtworkManager {
    private let repository: LibraryRepository
    private let cache: ArtworkDiskCache
    private let secrets: any SecretStore
    private let httpClient: any ArtworkHTTPClient
    private let providersByID: [ArtworkProviderID: any ArtworkProvider]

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
        let protected = (try? await repository.fetchReferencedArtworkCachePaths()) ?? []
        let cached: CachedArtworkEntry

        switch candidate.source {
        case let .localFile(path):
            let url = URL(fileURLWithPath: path)
            cached = try await cache.storeImageFile(
                at: url,
                slot: candidate.slot,
                isUserOverride: isUserOverride,
                protectedRelativePaths: protected
            )
        case let .remoteURL(url):
            let response = try await httpClient.send(URLRequest(url: url), maxBytes: 15 * 1024 * 1024)
            guard (200..<300).contains(response.statusCode) else {
                throw ArtworkHTTPError.httpStatus(response.statusCode, url)
            }
            cached = try await cache.storeImageData(
                response.data,
                slot: candidate.slot,
                isUserOverride: isUserOverride,
                protectedRelativePaths: protected
            )
        case let .embeddedData(data, _):
            cached = try await cache.storeImageData(
                data,
                slot: candidate.slot,
                isUserOverride: isUserOverride,
                protectedRelativePaths: protected
            )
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
        try await repository.upsertArtwork(record, sourceFingerprint: cached.sha256)
        return record
    }

    /// Validates, downsamples, caches, and persists a user-picked or drag-and-dropped local image as an override.
    @discardableResult
    public func applyCustomLocalImage(
        at fileURL: URL,
        for game: LibraryGame,
        slot: ArtworkSlot
    ) async throws -> GameArtworkRecord {
        let protected = (try? await repository.fetchReferencedArtworkCachePaths()) ?? []
        let cached = try await cache.storeImageFile(
            at: fileURL,
            slot: slot,
            isUserOverride: true,
            protectedRelativePaths: protected
        )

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
        return record
    }

    /// Clears a slot's user override and attempts to populate it automatically from enabled providers.
    public func resetSlot(
        _ slot: ArtworkSlot,
        for game: LibraryGame,
        configs: [ArtworkProviderConfig]
    ) async throws -> GameArtworkRecord? {
        try await repository.deleteArtwork(gameID: game.id, slot: slot)

        // Create a view of the game without the deleted slot so providers re-resolve fresh.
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

    public func cacheDiskUsageBytes() async -> Int64 {
        await cache.totalDiskUsageBytes()
    }

    public func clearAutomatedCache() async throws {
        try await cache.clearCache(includeUserOverrides: false)
        try await repository.clearNonOverrideArtworkCachePaths()
    }
}

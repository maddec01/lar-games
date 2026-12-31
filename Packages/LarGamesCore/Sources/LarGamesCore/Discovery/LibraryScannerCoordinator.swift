import Foundation

/// Coordinates all read-only library scanners (Steam, standalone macOS apps, ROM folders)
/// and reconciles discovered titles + mount-safe removal pruning into `LibraryRepository`
/// in a single transaction.
public struct LibraryScanSummary: Sendable, Equatable {
    public let steamCount: Int
    public let standaloneCount: Int
    public let romCount: Int
    public let durationSeconds: Double

    public var totalCount: Int { steamCount + standaloneCount + romCount }
}

public actor LibraryScannerCoordinator {
    private let repository: LibraryRepository
    private let steamScanner: SteamLibraryScanner
    private let standaloneScanner: StandaloneAppScanner
    private let romScanner: ROMScanner

    public init(
        repository: LibraryRepository,
        steamScanner: SteamLibraryScanner = SteamLibraryScanner(),
        standaloneScanner: StandaloneAppScanner = StandaloneAppScanner(),
        romScanner: ROMScanner = ROMScanner()
    ) {
        self.repository = repository
        self.steamScanner = steamScanner
        self.standaloneScanner = standaloneScanner
        self.romScanner = romScanner
    }

    public func scanAll() async throws -> LibraryScanSummary {
        let start = Date()
        let folders = try await repository.fetchLibraryFolders()

        let extraSteamFolders: [(url: URL, folderID: String?)] = folders
            .filter { $0.kind == .steam }
            .map { (url: URL(fileURLWithPath: $0.path, isDirectory: true), folderID: $0.id) }

        let steamBatch = steamScanner.scanWithRoots(extraFolders: extraSteamFolders)
        let standaloneBatch = standaloneScanner.scanWithRoots(folders: folders)
        let romBatch = romScanner.scanWithRoots(folders: folders)

        let combinedItems = steamBatch.items + standaloneBatch.items + romBatch.items
        let combinedScopes = steamBatch.scannedScopes + standaloneBatch.scannedScopes + romBatch.scannedScopes

        // Always reconcile when either items OR successfully enumerated roots exist so emptied
        // folders cleanly retire removed installations while unmounted drives remain untouched.
        if !combinedItems.isEmpty || !combinedScopes.isEmpty {
            try await repository.reconcileDiscoveredItems(combinedItems, scannedScopes: combinedScopes)
        }

        return LibraryScanSummary(
            steamCount: steamBatch.items.count,
            standaloneCount: standaloneBatch.items.count,
            romCount: romBatch.items.count,
            durationSeconds: Date().timeIntervalSince(start)
        )
    }
}

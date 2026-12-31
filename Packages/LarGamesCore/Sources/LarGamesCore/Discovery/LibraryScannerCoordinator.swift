import Foundation

/// Coordinates all read-only library scanners (Steam, standalone macOS apps, ROM folders)
/// and reconciles discovered titles into `LibraryRepository` in a single transaction.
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

        let extraSteamRoots = folders
            .filter { $0.kind == .steam }
            .map { URL(fileURLWithPath: $0.path, isDirectory: true) }

        let steamItems = steamScanner.scan(extraRoots: extraSteamRoots)
        let standaloneItems = standaloneScanner.scan(folders: folders)
        let romItems = romScanner.scan(folders: folders)

        let combined = steamItems + standaloneItems + romItems
        if !combined.isEmpty {
            try await repository.reconcileDiscoveredItems(combined)
        }

        return LibraryScanSummary(
            steamCount: steamItems.count,
            standaloneCount: standaloneItems.count,
            romCount: romItems.count,
            durationSeconds: Date().timeIntervalSince(start)
        )
    }
}

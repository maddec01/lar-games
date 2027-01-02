import Foundation

/// Exact geometry and colour constants copied from `lar-brand/tools/build.mjs` and `brand/SPEC.md`.
public enum LarBrandGeometry: Sendable {
    /// Brand accent colour (#355292, oklch 0.45 0.11 264).
    public static let accentHex = "#355292"
    public static let accentSRGB: (r: Double, g: Double, b: Double) = (0x35 / 255.0, 0x52 / 255.0, 0x92 / 255.0)

    /// Dedicated unused OKLCH hue for Lar Games.
    public static let gamesTileHueDegrees: Double = 345.0

    /// Outer corner ratio relative to bar thickness (`3 / 27.52`).
    public static let cornerRatio: Double = 3.0 / 27.52
    /// Corner radius ratio for the tucked rounded block (`0.14`).
    public static let blockCornerRatio: Double = 0.14

    /// 100-unit mark geometry constants.
    public static let markBarWidth: Double = 27.52
    public static let markBlockOriginX: Double = 42.65
    public static let markBlockSize: Double = 57.35
    public static let markBlockCornerRadius: Double = 8.03
    public static let lockupGapEm: Double = 0.07
}

/// Checks host OS capabilities for native macOS games, emulators, and ARM64 FEX Windows runtimes.
public struct HostCapabilities: Sendable, Equatable {
    public let macOSMajorVersion: Int
    public let macOSMinorVersion: Int
    public let isAppleSilicon: Bool

    public init(macOSMajorVersion: Int, macOSMinorVersion: Int, isAppleSilicon: Bool) {
        self.macOSMajorVersion = macOSMajorVersion
        self.macOSMinorVersion = macOSMinorVersion
        self.isAppleSilicon = isAppleSilicon
    }

    public static var current: HostCapabilities {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let arm64 = true
        #else
        let arm64 = false
        #endif
        return HostCapabilities(
            macOSMajorVersion: version.majorVersion,
            macOSMinorVersion: version.minorVersion,
            isAppleSilicon: arm64
        )
    }

    /// Native macOS games and emulators require macOS 26+.
    public var supportsNativeAndEmulators: Bool {
        isAppleSilicon && macOSMajorVersion >= 26
    }

    /// Windows Steam games via the native ARM64 FEX runtime require macOS 27+.
    public var supportsWindowsARM64Runtime: Bool {
        isAppleSilicon && macOSMajorVersion >= 27
    }
}

/// Canonical local storage paths under `~/Library/Application Support/Lar Games/` with an optional
/// user-chosen unified App Storage Location (e.g. an external SSD `/Volumes/MySSD/LarGames`).
///
/// When a custom storage location is chosen, everything Lar Games downloads or generates for games
/// and emulators lives inside that folder (`Runtimes/`, `Cores/`, `EmulatorData/`, `SaveVault/`,
/// `Prefixes/`, `Library/`, `ArtworkCache/`) so the Mac keeps a minimal footprint and switching or
/// removing runtimes leaves zero trash behind.
///
/// Only small machine-local state that cannot safely live on removable drives stays on this Mac
/// under `applicationSupportRoot` (`library.sqlite`, `RestoreRecovery/`, `RunTmp/`, `SteamSession/`,
/// `Auth/`, and `compatibility-overrides.json`).
public struct LarGamesPaths: Sendable, Equatable {
    public let applicationSupportRoot: URL
    /// Optional user-chosen storage root folder for all portable/managed app data
    /// (`Runtimes/`, `Cores/`, `EmulatorData/`, `SaveVault/`, `Prefixes/`, `Library/`, `ArtworkCache/`).
    public let storageRoot: URL?

    /// Backwards-compatible alias for `storageRoot`.
    public var customRuntimesRoot: URL? { storageRoot }

    public init(applicationSupportRoot: URL, storageRoot: URL? = nil) {
        self.applicationSupportRoot = applicationSupportRoot
        self.storageRoot = storageRoot
    }

    public init(applicationSupportRoot: URL, customRuntimesRoot: URL?) {
        self.applicationSupportRoot = applicationSupportRoot
        self.storageRoot = customRuntimesRoot
    }

    public static func defaultLocal(
        storageRoot: URL? = nil,
        fileManager: FileManager = .default
    ) -> LarGamesPaths {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return LarGamesPaths(
            applicationSupportRoot: base.appendingPathComponent("Lar Games", isDirectory: true),
            storageRoot: storageRoot
        )
    }

    public static func defaultLocal(
        customRuntimesRoot: URL?,
        fileManager: FileManager = .default
    ) -> LarGamesPaths {
        defaultLocal(storageRoot: customRuntimesRoot, fileManager: fileManager)
    }

    public func withStorageRoot(_ root: URL?) -> LarGamesPaths {
        LarGamesPaths(applicationSupportRoot: applicationSupportRoot, storageRoot: root)
    }

    public func withCustomRuntimesRoot(_ root: URL?) -> LarGamesPaths {
        withStorageRoot(root)
    }

    /// Active root for all portable/managed data (`storageRoot` when set, otherwise `applicationSupportRoot`).
    public var dataRoot: URL {
        storageRoot ?? applicationSupportRoot
    }

    /// Strictly local SQLite WAL database path (never placed on removable drives or iCloud Drive).
    public var databaseURL: URL {
        applicationSupportRoot.appendingPathComponent("library.sqlite", isDirectory: false)
    }

    public var isUsingCustomStorageRoot: Bool {
        storageRoot != nil
    }

    public var isUsingCustomRuntimesRoot: Bool {
        isUsingCustomStorageRoot
    }

    /// Returns `true` if using local storage OR if the configured storage folder/volume is currently mounted.
    public var isStorageRootAvailable: Bool {
        guard let root = storageRoot else { return true }
        let path = root.standardizedFileURL.path
        if path.hasPrefix("/Volumes/") {
            let comps = path.split(separator: "/", omittingEmptySubsequences: true)
            if comps.count >= 2 {
                let volumePath = "/\(comps[0])/\(comps[1])"
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: volumePath, isDirectory: &isDir) && isDir.boolValue
            }
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir) {
            return isDir.boolValue
        }
        let parent = root.deletingLastPathComponent().path
        return FileManager.default.fileExists(atPath: parent, isDirectory: &isDir) && isDir.boolValue
    }

    public var isCustomRuntimesRootAvailable: Bool {
        isStorageRootAvailable
    }

    // MARK: - Portable / Data Root Subdirectories

    public var runtimesDirectory: URL {
        dataRoot.appendingPathComponent("Runtimes", isDirectory: true)
    }

    /// Managed RetroArch cores directory: `<dataRoot>/Cores`.
    /// (Legacy `~/Library/Application Support/RetroArch/cores` is still checked as a read-only fallback
    /// when resolving cores for existing user installations.)
    public var retroArchCoresDirectory: URL {
        dataRoot.appendingPathComponent("Cores", isDirectory: true)
    }

    /// Root folder for isolated per-emulator configs, saves, states, memory cards, and shader caches.
    public var emulatorDataRootDirectory: URL {
        dataRoot.appendingPathComponent("EmulatorData", isDirectory: true)
    }

    /// Isolated user-data directory for a specific runtime/emulator ID inside `<dataRoot>/EmulatorData/<id>`.
    public func emulatorDataDirectory(for runtimeID: String) -> URL {
        let sanitized = runtimeID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        let safeSegment = sanitized.isEmpty ? "unknown" : sanitized
        return emulatorDataRootDirectory.appendingPathComponent(safeSegment, isDirectory: true)
    }

    /// Isolated per-game Windows Wine prefixes inside `<dataRoot>/Prefixes`.
    public var prefixesDirectory: URL {
        dataRoot.appendingPathComponent("Prefixes", isDirectory: true)
    }

    /// Resolves the active default Wine prefix directory for `gameID`.
    /// Prefers `<dataRoot>/Prefixes/<gameID>`, but if a user upgraded from an older version where
    /// `customRuntimesPath` kept prefixes in local Application Support, preserves an existing verified
    /// local prefix instead of silently creating a blank prefix on external storage.
    public func effectiveDefaultPrefixDirectory(forGameID gameID: String) -> (url: URL, anchorRoot: URL) {
        let primary = prefixesDirectory.appendingPathComponent(gameID, isDirectory: true)
        guard isUsingCustomStorageRoot else {
            return (primary, dataRoot)
        }
        let fm = FileManager.default
        if isStorageRootAvailable, fm.fileExists(atPath: primary.path) {
            return (primary, dataRoot)
        }
        let legacyLocal = applicationSupportRoot
            .appendingPathComponent("Prefixes", isDirectory: true)
            .appendingPathComponent(gameID, isDirectory: true)
        if fm.fileExists(atPath: legacyLocal.path),
           (try? ConfigFileWriter.verifyContainedDirectory(legacyLocal, inside: applicationSupportRoot)) != nil {
            return (legacyLocal, applicationSupportRoot)
        }
        return (primary, dataRoot)
    }

    /// Lar-managed Steam depot game installs inside `<dataRoot>/Library`.
    public var managedLibraryDirectory: URL {
        dataRoot.appendingPathComponent("Library", isDirectory: true)
    }

    /// Default Save Vault root inside `<dataRoot>/SaveVault`.
    public var defaultSaveVaultDirectory: URL {
        dataRoot.appendingPathComponent("SaveVault", isDirectory: true)
    }

    /// Artwork thumbnail/cover cache inside `<dataRoot>/ArtworkCache`.
    public var artworkCacheDirectory: URL {
        dataRoot.appendingPathComponent("ArtworkCache", isDirectory: true)
    }

    // MARK: - Strictly Machine-Local Subdirectories (Always on This Mac)

    /// Strictly local recovery staging for Save Vault restores (never evicted by iCloud or disconnected drives).
    public var restoreRecoveryDirectory: URL {
        applicationSupportRoot.appendingPathComponent("RestoreRecovery", isDirectory: true)
    }

    /// App-private 0700 directory for ephemeral per-session emulator configs containing RA tokens.
    public var ephemeralRunDirectory: URL {
        applicationSupportRoot.appendingPathComponent("RunTmp", isDirectory: true)
    }

    /// App-private 0700 directory used as child HOME for DepotDownloader IsolatedStorage.
    public var steamSessionDirectory: URL {
        applicationSupportRoot.appendingPathComponent("SteamSession", isDirectory: true)
    }

    public var compatibilityOverridesURL: URL {
        applicationSupportRoot.appendingPathComponent("compatibility-overrides.json", isDirectory: false)
    }
}

/// Disk-usage summary for each managed category under `LarGamesPaths.dataRoot`.
public struct StorageLocationUsage: Sendable, Equatable {
    public struct CategoryUsage: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let folderName: String
        public let path: String
        public let bytes: Int64

        public init(id: String, title: String, folderName: String, path: String, bytes: Int64) {
            self.id = id
            self.title = title
            self.folderName = folderName
            self.path = path
            self.bytes = bytes
        }
    }

    public let rootPath: String
    public let isAvailable: Bool
    public let categories: [CategoryUsage]
    public let totalBytes: Int64

    public init(rootPath: String, isAvailable: Bool, categories: [CategoryUsage]) {
        self.rootPath = rootPath
        self.isAvailable = isAvailable
        self.categories = categories
        self.totalBytes = categories.reduce(0) { $0 + $1.bytes }
    }

    public static func measure(paths: LarGamesPaths, saveVaultRoot: URL? = nil) -> StorageLocationUsage {
        let isAvail = paths.isStorageRootAvailable
        let entries: [(String, String, String, URL)] = [
            ("runtimes", "Runtimes & Emulators", "Runtimes", paths.runtimesDirectory),
            ("cores", "RetroArch Cores", "Cores", paths.retroArchCoresDirectory),
            ("emulator-data", "Emulator Configs & Saves", "EmulatorData", paths.emulatorDataRootDirectory),
            ("save-vault", "Save Vault Snapshots", "SaveVault", saveVaultRoot ?? paths.defaultSaveVaultDirectory),
            ("prefixes", "Windows Prefixes", "Prefixes", paths.prefixesDirectory),
            ("library", "Managed Windows Games", "Library", paths.managedLibraryDirectory),
            ("artwork", "Artwork Cache", "ArtworkCache", paths.artworkCacheDirectory),
        ]

        let categories: [CategoryUsage] = entries.map { id, title, folder, url in
            let size = isAvail ? Self.directorySize(at: url) : 0
            return CategoryUsage(id: id, title: title, folderName: folder, path: url.path, bytes: size)
        }
        return StorageLocationUsage(
            rootPath: paths.dataRoot.path,
            isAvailable: isAvail,
            categories: categories
        )
    }

    private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey],
            options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  vals.isSymbolicLink != true,
                  vals.isRegularFile == true
            else { continue }
            total += Int64(vals.fileSize ?? 0)
        }
        return total
    }
}

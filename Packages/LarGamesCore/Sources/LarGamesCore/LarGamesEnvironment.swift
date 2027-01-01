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

    /// Native macOS games and emulators require macOS 15+.
    public var supportsNativeAndEmulators: Bool {
        isAppleSilicon && macOSMajorVersion >= 15
    }

    /// Windows Steam games via the native ARM64 FEX runtime require macOS 27+.
    public var supportsWindowsARM64Runtime: Bool {
        isAppleSilicon && macOSMajorVersion >= 27
    }
}

/// Canonical local storage paths under `~/Library/Application Support/Lar Games/`.
/// SQLite and recovery journals remain strictly local (never placed in iCloud Drive).
public struct LarGamesPaths: Sendable, Equatable {
    public let applicationSupportRoot: URL

    public init(applicationSupportRoot: URL) {
        self.applicationSupportRoot = applicationSupportRoot
    }

    public static func defaultLocal(fileManager: FileManager = .default) -> LarGamesPaths {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return LarGamesPaths(applicationSupportRoot: base.appendingPathComponent("Lar Games", isDirectory: true))
    }

    /// Strictly local SQLite WAL database path.
    public var databaseURL: URL {
        applicationSupportRoot.appendingPathComponent("library.sqlite", isDirectory: false)
    }

    public var runtimesDirectory: URL {
        applicationSupportRoot.appendingPathComponent("Runtimes", isDirectory: true)
    }

    public var prefixesDirectory: URL {
        applicationSupportRoot.appendingPathComponent("Prefixes", isDirectory: true)
    }

    public var managedLibraryDirectory: URL {
        applicationSupportRoot.appendingPathComponent("Library", isDirectory: true)
    }

    public var defaultSaveVaultDirectory: URL {
        applicationSupportRoot.appendingPathComponent("SaveVault", isDirectory: true)
    }

    /// Strictly local recovery staging for Save Vault restores (never evicted by iCloud).
    public var restoreRecoveryDirectory: URL {
        applicationSupportRoot.appendingPathComponent("RestoreRecovery", isDirectory: true)
    }

    /// App-private 0700 directory for ephemeral per-session emulator configs.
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

    public var artworkCacheDirectory: URL {
        applicationSupportRoot.appendingPathComponent("ArtworkCache", isDirectory: true)
    }
}

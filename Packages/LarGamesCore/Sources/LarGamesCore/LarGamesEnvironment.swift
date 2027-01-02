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

/// Canonical local storage paths under `~/Library/Application Support/Lar Games/` with optional
/// portable/custom root for managed runtimes & RetroArch cores (e.g. an external SSD `/Volumes/MySSD/LarGames`).
/// SQLite and recovery journals always remain strictly local (never placed in iCloud Drive).
public struct LarGamesPaths: Sendable, Equatable {
    public let applicationSupportRoot: URL
    /// Optional portable/custom root folder for runtimes (`<root>/Runtimes`) and RetroArch cores (`<root>/Cores`).
    /// When set on a portable drive, plugging that drive into another Mac makes all installed emulators and cores
    /// immediately playable with zero re-downloading.
    public let customRuntimesRoot: URL?

    public init(applicationSupportRoot: URL, customRuntimesRoot: URL? = nil) {
        self.applicationSupportRoot = applicationSupportRoot
        self.customRuntimesRoot = customRuntimesRoot
    }

    public static func defaultLocal(
        customRuntimesRoot: URL? = nil,
        fileManager: FileManager = .default
    ) -> LarGamesPaths {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return LarGamesPaths(
            applicationSupportRoot: base.appendingPathComponent("Lar Games", isDirectory: true),
            customRuntimesRoot: customRuntimesRoot
        )
    }

    public func withCustomRuntimesRoot(_ root: URL?) -> LarGamesPaths {
        LarGamesPaths(applicationSupportRoot: applicationSupportRoot, customRuntimesRoot: root)
    }

    /// Strictly local SQLite WAL database path.
    public var databaseURL: URL {
        applicationSupportRoot.appendingPathComponent("library.sqlite", isDirectory: false)
    }

    public var isUsingCustomRuntimesRoot: Bool {
        customRuntimesRoot != nil
    }

    /// Returns `true` if using local storage OR if the configured portable drive/volume is currently mounted.
    public var isCustomRuntimesRootAvailable: Bool {
        guard let root = customRuntimesRoot else { return true }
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

    public var runtimesDirectory: URL {
        if let customRuntimesRoot {
            return customRuntimesRoot.appendingPathComponent("Runtimes", isDirectory: true)
        }
        return applicationSupportRoot.appendingPathComponent("Runtimes", isDirectory: true)
    }

    /// Managed RetroArch cores directory: `<customRuntimesRoot>/Cores` when portable mode is active,
    /// otherwise `~/Library/Application Support/RetroArch/cores`.
    public var retroArchCoresDirectory: URL {
        if let customRuntimesRoot {
            return customRuntimesRoot.appendingPathComponent("Cores", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch/cores", isDirectory: true)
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

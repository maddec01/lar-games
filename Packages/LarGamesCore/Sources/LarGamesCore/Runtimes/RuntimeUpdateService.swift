import Foundation

/// Update state comparing an installed runtime/tool/app version against its latest upstream release.
public enum RuntimeUpdateState: Sendable, Equatable {
    case unchecked
    case checking
    case upToDate(latestVersion: String)
    case installedUnknownVersion(latestVersion: String, releasePageURL: URL?)
    case updateAvailable(latestVersion: String, downloadURL: URL?, releasePageURL: URL?, expectedSHA256: String? = nil)
    case installAvailable(latestVersion: String, downloadURL: URL?, releasePageURL: URL?, expectedSHA256: String? = nil)
    case manualRecommendation(latestVersion: String?, releasePageURL: URL, note: String)
    case checkFailed(String)

    public var latestVersion: String? {
        switch self {
        case let .upToDate(v),
             let .installedUnknownVersion(v, _),
             let .updateAvailable(v, _, _, _),
             let .installAvailable(v, _, _, _):
            return v
        case let .manualRecommendation(v, _, _):
            return v
        case .unchecked, .checking, .checkFailed:
            return nil
        }
    }

    public var hasUpdate: Bool {
        if case .updateAvailable = self { return true }
        return false
    }

    public var canAutoInstallOrUpdate: Bool {
        switch self {
        case let .updateAvailable(_, url, _, _), let .installAvailable(_, url, _, _):
            return url != nil
        default:
            return false
        }
    }
}

public struct RuntimeUpdateInfo: Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let installedVersion: String?
    public let state: RuntimeUpdateState
    public let checkedAt: Date

    public init(
        id: String,
        displayName: String,
        installedVersion: String?,
        state: RuntimeUpdateState,
        checkedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.installedVersion = installedVersion
        self.state = state
        self.checkedAt = checkedAt
    }
}

public enum RuntimeInstallOperation: String, Sendable, Equatable {
    case install
    case update
    case reinstall
    case coreInstall

    public var activeVerb: String {
        switch self {
        case .install, .coreInstall: return "Installing"
        case .update: return "Updating"
        case .reinstall: return "Reinstalling"
        }
    }

    public var completedVerb: String {
        switch self {
        case .install, .coreInstall: return "Installed"
        case .update: return "Updated"
        case .reinstall: return "Reinstalled"
        }
    }
}

public struct RuntimeInstallOutcome: Sendable, Equatable {
    public let installedDirectory: URL
    /// Non-nil if the runtime was verified and installed, but post-install configuration failed.
    public let configurationError: String?

    public init(installedDirectory: URL, configurationError: String? = nil) {
        self.installedDirectory = installedDirectory
        self.configurationError = configurationError
    }
}

public struct RuntimeInstallProgress: Sendable, Equatable {
    public let runtimeID: String
    public let displayName: String
    public let message: String
    public let fractionCompleted: Double?
    public let downloadedBytes: Int64?
    public let expectedBytes: Int64?
    public let bytesPerSecond: Int64?
    public let stage: String
    public let operation: RuntimeInstallOperation

    public init(
        runtimeID: String,
        displayName: String,
        message: String,
        fractionCompleted: Double? = nil,
        downloadedBytes: Int64? = nil,
        expectedBytes: Int64? = nil,
        bytesPerSecond: Int64? = nil,
        stage: String = "Preparing",
        operation: RuntimeInstallOperation = .install
    ) {
        self.runtimeID = runtimeID
        self.displayName = displayName
        self.message = message
        self.fractionCompleted = fractionCompleted
        self.downloadedBytes = downloadedBytes
        self.expectedBytes = expectedBytes
        self.bytesPerSecond = bytesPerSecond
        self.stage = stage
        self.operation = operation
    }
}

public struct PortableDriveInspection: Sendable, Equatable {
    public let rootPath: String
    public let foundRuntimes: [String]
    public let coreCount: Int
    public let hasSaveVault: Bool
    public let emulatorDataCount: Int
    public let prefixCount: Int

    public init(
        rootPath: String,
        foundRuntimes: [String],
        coreCount: Int,
        hasSaveVault: Bool,
        emulatorDataCount: Int = 0,
        prefixCount: Int = 0
    ) {
        self.rootPath = rootPath
        self.foundRuntimes = foundRuntimes
        self.coreCount = coreCount
        self.hasSaveVault = hasSaveVault
        self.emulatorDataCount = emulatorDataCount
        self.prefixCount = prefixCount
    }

    public var isEmpty: Bool {
        foundRuntimes.isEmpty && coreCount == 0 && !hasSaveVault && emulatorDataCount == 0 && prefixCount == 0
    }

    public var summaryText: String {
        var readyParts: [String] = []
        if !foundRuntimes.isEmpty {
            readyParts.append(foundRuntimes.joined(separator: ", "))
        }
        if coreCount > 0 {
            readyParts.append("\(coreCount) emulator \(coreCount == 1 ? "core" : "cores")")
        }
        if emulatorDataCount > 0 {
            readyParts.append("\(emulatorDataCount) configured \(emulatorDataCount == 1 ? "emulator profile" : "emulator profiles")")
        }
        if prefixCount > 0 {
            readyParts.append("\(prefixCount) Windows \(prefixCount == 1 ? "prefix" : "prefixes")")
        }
        var segments: [String] = []
        if !readyParts.isEmpty {
            segments.append("Found in this folder: \(readyParts.joined(separator: " · ")) — ready to use.")
        }
        if hasSaveVault {
            segments.append("Existing Save Vault folder detected.")
        }
        if segments.isEmpty {
            return "Ready to use — runtimes, cores, emulator configs & saves, Save Vault, prefixes, and artwork cache will be kept here."
        }
        return segments.joined(separator: " ")
    }
}

/// Checks latest upstream releases for Lar Games, managed runtimes, and Switch recommendations,
/// and downloads/installs missing managed runtimes & libretro cores in the background with strict
/// HTTPS host allowlisting, independently verified Developer ID Team signatures or pinned/GitHub SHA-256 digests,
/// zip-slip protection, and atomic `current`/`previous` swap.
public actor RuntimeUpdateService {
    public static let macGlantineReleasesURL = URL(string: "https://github.com/ScriptType/MacGlantine/releases")!
    public static let protiumReleasesURL = URL(string: "https://github.com/0xLeathery/protium/releases")!
    public static let larGamesReleasesURL = URL(string: "https://github.com/maddec01/lar-games/releases")!

    /// Official upstream Apple Developer ID Team IDs for macOS emulator bundles.
    public static let retroArchExpectedTeamID = "UK699V5ZS8"
    public static let dolphinExpectedTeamID = "97835T4369"
    public static let ppssppExpectedTeamID = "97NS59EENG"

    /// Pinned SHA-256 digests for upstream archives that do not yet publish a GitHub release `digest` field.
    private static let pinnedDepotDownloaderSHA256ByVersion: [String: String] = [
        "3.4.0": "60e80c7c496f3f9a079cd3c62036b35d088c27bc0149baf38f009eb57a52f6a5",
    ]

    private static let allowedDownloadHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "buildbot.libretro.com",
        "dl.dolphin-emu.org",
    ]

    private static let maxRuntimeDownloadBytes: Int64 = 1024 * 1024 * 1024
    private static let maxCoreDownloadBytes: Int64 = 64 * 1024 * 1024

    private let runtimeManager: RuntimeManager
    private let httpClient: any ArtworkHTTPClient
    private let explicitCoresDirectory: URL?
    /// In-memory ETag cache for GitHub API metadata requests (`304 Not Modified` does not consume GitHub API rate limit quota).
    private var metadataETagCache: [String: (etag: String, data: Data)] = [:]

    public init(
        runtimeManager: RuntimeManager,
        httpClient: (any ArtworkHTTPClient)? = nil,
        retroArchCoresDirectory: URL? = nil
    ) {
        self.runtimeManager = runtimeManager
        self.httpClient = httpClient ?? AllowedHostsHTTPClient(allowedHosts: Self.allowedDownloadHosts)
        self.explicitCoresDirectory = retroArchCoresDirectory
    }

    // MARK: - Version Normalization & Comparison

    /// Normalizes release tags like `"v2.0.2"`, `"DepotDownloader_3.4.0"`, `"0.7.5b4"`, `"2609b"`
    /// by stripping known repo tag prefixes.
    public nonisolated static func normalizedVersionString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["DepotDownloader_", "depotdownloader_", "v", "V"] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
            }
        }
        return s
    }

    /// Compares two normalized version strings:
    /// - Numeric dot-separated components first (`2.0.2` > `1.19.3`)
    /// - Post-release single-letter hotfix suffixes (`2609b` > `2609a` > `2609`)
    /// - Prerelease suffixes (`0.7.5` > `0.7.5b4` > `0.7.5b3`, `1.0.0` > `1.0.0-rc.2` > `1.0.0-beta.1` > `1.0.0-alpha.1`)
    public nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lClean = normalizedVersionString(lhs)
        let iClean = normalizedVersionString(rhs)
        if lClean.caseInsensitiveCompare(iClean) == .orderedSame {
            return .orderedSame
        }
        let lp = parseVersion(lClean)
        let rp = parseVersion(iClean)

        let maxCount = max(lp.numbers.count, rp.numbers.count)
        for idx in 0..<maxCount {
            let lv = idx < lp.numbers.count ? lp.numbers[idx] : 0
            let rv = idx < rp.numbers.count ? rp.numbers[idx] : 0
            if lv != rv {
                return lv > rv ? .orderedDescending : .orderedAscending
            }
        }

        // Compare suffix category: prerelease (-1) < final (0) < hotfix letter (+1)
        if lp.rank != rp.rank {
            return lp.rank > rp.rank ? .orderedDescending : .orderedAscending
        }
        if lp.suffixTag != rp.suffixTag {
            return lp.suffixTag.compare(rp.suffixTag, options: [.caseInsensitive, .numeric])
        }
        if lp.suffixNumber != rp.suffixNumber {
            return lp.suffixNumber > rp.suffixNumber ? .orderedDescending : .orderedAscending
        }
        return .orderedSame
    }

    /// Returns `true` when `latest` is strictly newer than `installed`.
    public nonisolated static func isNewerVersion(_ latest: String, than installed: String) -> Bool {
        let lClean = normalizedVersionString(latest)
        let iClean = normalizedVersionString(installed)
        guard !lClean.isEmpty, !iClean.isEmpty else { return false }
        return compareVersions(lClean, iClean) == .orderedDescending
    }

    private struct ParsedVersion {
        let numbers: [Int]
        /// -1 = prerelease (`alpha`, `beta`, `rc`, `b4`, `-pre`), 0 = release, +1 = post-release hotfix (`2609a`, `2609b`)
        let rank: Int
        let suffixTag: String
        let suffixNumber: Int
    }

    private nonisolated static func parseVersion(_ version: String) -> ParsedVersion {
        let lower = version.lowercased()
        let dashParts = lower.split(separator: "-", maxSplits: 1)
        let coreStr = String(dashParts[0])
        let dashSuffix = dashParts.count > 1 ? String(dashParts[1]) : nil

        var numbers: [Int] = []
        var trailingSuffix = ""

        for segment in coreStr.split(separator: ".") {
            let digits = segment.prefix(while: \.isNumber)
            if let num = Int(digits) {
                numbers.append(num)
            }
            let remainder = segment.dropFirst(digits.count)
            if !remainder.isEmpty {
                trailingSuffix = String(remainder)
                break
            }
        }

        let effectiveSuffix = dashSuffix ?? trailingSuffix
        guard !effectiveSuffix.isEmpty else {
            return ParsedVersion(numbers: numbers, rank: 0, suffixTag: "", suffixNumber: 0)
        }

        // Single trailing letter without digits (e.g. Dolphin `2609a`, `2609b`) is a post-release hotfix.
        if dashSuffix == nil, effectiveSuffix.count == 1, effectiveSuffix.first?.isLetter == true {
            return ParsedVersion(numbers: numbers, rank: 1, suffixTag: effectiveSuffix, suffixNumber: 0)
        }

        // Otherwise treat as prerelease (e.g. `b4`, `rc1`, `beta.2`, `alpha1`, `pre3`).
        let tagChars = String(effectiveSuffix.prefix(while: { !$0.isNumber }))
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
        let numChars = String(effectiveSuffix.drop(while: { !$0.isNumber }).prefix(while: \.isNumber))
        let numVal = Int(numChars) ?? 0

        let normalizedTag: String
        switch tagChars {
        case "a", "alpha": normalizedTag = "1_alpha"
        case "b", "beta": normalizedTag = "2_beta"
        case "pre", "preview": normalizedTag = "3_pre"
        case "rc": normalizedTag = "4_rc"
        default: normalizedTag = "5_\(tagChars)"
        }
        return ParsedVersion(numbers: numbers, rank: -1, suffixTag: normalizedTag, suffixNumber: numVal)
    }

    private nonisolated static func isSafeURLVersionSegment(_ version: String) -> Bool {
        !version.isEmpty
            && !version.contains("..")
            && version.allSatisfy { $0.isNumber || $0.isLetter || $0 == "." || $0 == "-" || $0 == "_" }
    }

    // MARK: - Check Updates (On-Demand — Zero Idle Polling)

    public func checkAllUpdates(
        appVersion: String,
        summaries: [DetectedRuntimeSummary],
        depotDownloaderStatus: RuntimeStatus
    ) async -> [String: RuntimeUpdateInfo] {
        var results: [String: RuntimeUpdateInfo] = [:]

        async let appInfo = checkLarGamesUpdate(installedVersion: appVersion)
        async let depotInfo = checkDepotDownloaderUpdate(status: depotDownloaderStatus)
        async let protonInfo = checkProtiumUpdate(status: summaries.first { $0.runnerID == .windowsProton }?.status)

        let base = await [appInfo, depotInfo, protonInfo]
        for item in base {
            results[item.id] = item
        }

        // Check updates for installed emulators only so we never exhaust GitHub's unauthenticated rate limit
        // querying dozens of uninstalled optional emulator suggestions. Uninstalled suggestions are checked
        // on demand when the user explicitly selects one to install.
        let installedEmulators = summaries.filter { $0.runnerID.isEmulator && $0.status.isReady }
        await withTaskGroup(of: RuntimeUpdateInfo?.self) { group in
            for summary in installedEmulators {
                group.addTask {
                    await self.checkEmulatorUpdate(for: summary.runnerID, status: summary.status)
                }
            }
            for await item in group {
                if let item {
                    results[item.id] = item
                }
            }
        }
        return results
    }

    /// Checks upstream release availability for ANY suggested Apple Silicon native emulator on demand.
    public func checkEmulatorUpdate(for runnerID: RunnerID, status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        switch runnerID {
        case .retroArch:
            return await checkRetroArchUpdate(status: status)
        case .ppsspp:
            return await checkPPSSPPUpdate(status: status)
        case .dolphin:
            return await checkDolphinUpdate(status: status)
        case .switchMetal:
            return await checkSwitchRecommendation(status: status)
        default:
            break
        }

        let now = Date()
        guard let suggestion = EmulatorSuggestionCatalog.suggestion(for: runnerID) else {
            return RuntimeUpdateInfo(
                id: runnerID.rawValue,
                displayName: runnerID.displayName,
                installedVersion: status.flatMap(Self.installedVersionString(from:)),
                state: .checkFailed("Unknown emulator."),
                checkedAt: now
            )
        }

        let installed = status.flatMap(Self.installedVersionString(from:))
        let isReady = status?.isReady ?? false

        switch suggestion.upstreamSource {
        case .retroArchStableMetal:
            return await checkRetroArchUpdate(status: status)
        case .dolphinStableTags:
            return await checkDolphinUpdate(status: status)
        case let .externalReleasesPage(url):
            let state: RuntimeUpdateState = isReady
                ? .installedUnknownVersion(latestVersion: "Installed", releasePageURL: url)
                : .manualRecommendation(
                    latestVersion: nil,
                    releasePageURL: url,
                    note: "Download \(suggestion.displayName) from its official releases page and place it in /Applications."
                )
            return RuntimeUpdateInfo(
                id: runnerID.rawValue,
                displayName: suggestion.displayName,
                installedVersion: installed,
                state: state,
                checkedAt: now
            )
        case let .githubRelease(owner, repo, includePrereleases, assetNameSubstrings, allowedExtensions):
            do {
                let fetch = try await fetchLatestGitHubRelease(
                    owner: owner,
                    repo: repo,
                    allowPrereleaseFallback: true,
                    scanRecentReleases: true,
                    includePrereleases: includePrereleases,
                    assetFilter: { release in
                        Self.selectAppleSiliconAsset(
                            from: release.assets,
                            substrings: assetNameSubstrings,
                            allowedExtensions: allowedExtensions,
                            requireSHA256: true
                        ) != nil
                    }
                )
                guard case let .found(release) = fetch else {
                    return RuntimeUpdateInfo(
                        id: runnerID.rawValue,
                        displayName: suggestion.displayName,
                        installedVersion: installed,
                        state: .manualRecommendation(
                            latestVersion: nil,
                            releasePageURL: suggestion.releasesPageURL,
                            note: "No verified macOS Apple Silicon release could be checked automatically. Open the official releases page to download."
                        ),
                        checkedAt: now
                    )
                }
                let latest = Self.normalizedVersionString(release.tagName)
                if let asset = Self.selectAppleSiliconAsset(
                    from: release.assets,
                    substrings: assetNameSubstrings,
                    allowedExtensions: allowedExtensions,
                    requireSHA256: true
                ), let sha = asset.sha256Digest, !sha.isEmpty {
                    let state = Self.computeManagedState(
                        isReady: isReady,
                        installed: installed,
                        latest: latest,
                        downloadURL: asset.downloadURL,
                        releasePageURL: release.htmlURL,
                        expectedSHA256: sha
                    )
                    return RuntimeUpdateInfo(
                        id: runnerID.rawValue,
                        displayName: suggestion.displayName,
                        installedVersion: installed,
                        state: state,
                        checkedAt: now
                    )
                }
                if isReady, let installed, !Self.isNewerVersion(latest, than: installed) {
                    return RuntimeUpdateInfo(
                        id: runnerID.rawValue,
                        displayName: suggestion.displayName,
                        installedVersion: installed,
                        state: .upToDate(latestVersion: latest),
                        checkedAt: now
                    )
                }
                return RuntimeUpdateInfo(
                    id: runnerID.rawValue,
                    displayName: suggestion.displayName,
                    installedVersion: installed,
                    state: .manualRecommendation(
                        latestVersion: latest,
                        releasePageURL: release.htmlURL,
                        note: "Version \(latest) doesn't publish an automated SHA-256 digest yet. Download directly from the official releases page."
                    ),
                    checkedAt: now
                )
            } catch {
                return RuntimeUpdateInfo(
                    id: runnerID.rawValue,
                    displayName: suggestion.displayName,
                    installedVersion: installed,
                    state: .checkFailed("Couldn't check for updates right now."),
                    checkedAt: now
                )
            }
        }
    }

    /// Selects the best Apple Silicon native (`arm64` / `universal`) release asset, strictly rejecting
    /// Intel/x86_64-only builds so Rosetta binaries are never downloaded.
    private nonisolated static func selectAppleSiliconAsset(
        from assets: [GitHubAsset],
        substrings: [String],
        allowedExtensions: [String],
        requireSHA256: Bool
    ) -> GitHubAsset? {
        let disallowedArchTokens = ["x86_64", "x86-64", "amd64", "intel", "win64", "win32", "windows", "linux", "android", "appimage", "flatpak", "ios"]
        let candidates = assets.filter { asset in
            let lower = asset.name.lowercased()
            if requireSHA256 && (asset.sha256Digest?.isEmpty ?? true) {
                return false
            }
            guard allowedExtensions.contains(where: { lower.hasSuffix(".\($0)") }) else {
                return false
            }
            if disallowedArchTokens.contains(where: { lower.contains($0) }) {
                return false
            }
            if lower.contains("x64") && !lower.contains("universal") && !lower.contains("arm64") {
                return false
            }
            return substrings.contains { lower.contains($0.lowercased()) }
        }
        guard !candidates.isEmpty else { return nil }
        return candidates.max { lhs, rhs in
            assetScore(lhs.name.lowercased()) < assetScore(rhs.name.lowercased())
        }
    }

    private nonisolated static func assetScore(_ lowerName: String) -> Int {
        var score = 0
        if lowerName.contains("arm64") || lowerName.contains("aarch64") || lowerName.contains("apple-silicon") {
            score += 50
        } else if lowerName.contains("universal") {
            score += 40
        } else if lowerName.contains("macos") || lowerName.contains("osx") || lowerName.contains("mac") {
            score += 20
        }
        if lowerName.hasSuffix(".dmg") { score += 10 }
        if lowerName.hasSuffix(".zip") { score += 8 }
        if lowerName.hasSuffix(".tar.xz") || lowerName.hasSuffix(".tar.gz") { score += 5 }
        if lowerName.contains("qt") { score += 2 }
        if lowerName.contains("debug") || lowerName.contains("symbols") || lowerName.contains("dsym") {
            score -= 100
        }
        return score
    }

    public func checkLarGamesUpdate(installedVersion: String) async -> RuntimeUpdateInfo {
        let now = Date()
        do {
            let fetch = try await fetchLatestGitHubRelease(owner: "maddec01", repo: "lar-games", allowPrereleaseFallback: true)
            switch fetch {
            case let .found(release):
                let latest = Self.normalizedVersionString(release.tagName)
                let state: RuntimeUpdateState = Self.isNewerVersion(latest, than: installedVersion)
                    ? .updateAvailable(latestVersion: latest, downloadURL: nil, releasePageURL: release.htmlURL)
                    : .upToDate(latestVersion: latest)
                return RuntimeUpdateInfo(
                    id: "lar-games-app",
                    displayName: "Lar Games",
                    installedVersion: installedVersion,
                    state: state,
                    checkedAt: now
                )
            case .noPublishedRelease:
                return RuntimeUpdateInfo(
                    id: "lar-games-app",
                    displayName: "Lar Games",
                    installedVersion: installedVersion,
                    state: .checkFailed("No published release found yet."),
                    checkedAt: now
                )
            case let .httpError(status):
                let note = status == 403 || status == 429
                    ? "GitHub rate limit reached. Try again in a few minutes."
                    : "Couldn't check for updates right now."
                return RuntimeUpdateInfo(
                    id: "lar-games-app",
                    displayName: "Lar Games",
                    installedVersion: installedVersion,
                    state: .checkFailed(note),
                    checkedAt: now
                )
            }
        } catch {
            return RuntimeUpdateInfo(
                id: "lar-games-app",
                displayName: "Lar Games",
                installedVersion: installedVersion,
                state: .checkFailed("Couldn't check for updates right now."),
                checkedAt: now
            )
        }
    }

    public func checkDepotDownloaderUpdate(status: RuntimeStatus) async -> RuntimeUpdateInfo {
        let installed = Self.installedVersionString(from: status)
        let isReady = status.isReady
        let now = Date()
        do {
            // Scan recent non-draft releases so if the newest release omits a verifiable SHA-256 digest
            // (and is not pinned), Lar Games cleanly falls back to the newest verifiable release.
            let fetch = try await fetchLatestGitHubRelease(
                owner: "SteamRE",
                repo: "DepotDownloader",
                scanRecentReleases: true,
                includePrereleases: false,
                assetFilter: { release in
                    let ver = Self.normalizedVersionString(release.tagName)
                    return release.assets.contains { asset in
                        let lower = asset.name.lowercased()
                        guard lower.contains("macos") && lower.contains("arm64") && lower.hasSuffix(".zip") else {
                            return false
                        }
                        let sha = asset.sha256Digest ?? Self.pinnedDepotDownloaderSHA256ByVersion[ver]
                        return sha?.isEmpty == false
                    }
                }
            )
            guard case let .found(release) = fetch else {
                return RuntimeUpdateInfo(id: "depotdownloader-arm64", displayName: "Windows Steam Downloader", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
            }
            let latest = Self.normalizedVersionString(release.tagName)
            let asset = release.assets.first {
                let lower = $0.name.lowercased()
                return lower.contains("macos") && lower.contains("arm64") && lower.hasSuffix(".zip")
            }
            let trustedSHA = asset?.sha256Digest ?? Self.pinnedDepotDownloaderSHA256ByVersion[latest]
            let state: RuntimeUpdateState
            if let asset, let trustedSHA, !trustedSHA.isEmpty {
                state = Self.computeManagedState(
                    isReady: isReady,
                    installed: installed,
                    latest: latest,
                    downloadURL: asset.downloadURL,
                    releasePageURL: release.htmlURL,
                    expectedSHA256: trustedSHA
                )
            } else if isReady, let installed, !Self.isNewerVersion(latest, than: installed) {
                state = .upToDate(latestVersion: latest)
            } else {
                state = .checkFailed("Version \(latest) does not publish a verifiable checksum yet. Try again later.")
            }
            return RuntimeUpdateInfo(id: "depotdownloader-arm64", displayName: "Windows Steam Downloader", installedVersion: installed, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(id: "depotdownloader-arm64", displayName: "Windows Steam Downloader", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
        }
    }

    public func checkRetroArchUpdate(status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        let installed = status.flatMap(Self.installedVersionString(from:))
        let isReady = status?.isReady ?? false
        let now = Date()
        do {
            let fetch = try await fetchLatestGitHubRelease(owner: "libretro", repo: "RetroArch")
            guard case let .found(release) = fetch else {
                return RuntimeUpdateInfo(id: RunnerID.retroArch.rawValue, displayName: "RetroArch", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
            }
            let latest = Self.normalizedVersionString(release.tagName)
            guard Self.isSafeURLVersionSegment(latest) else {
                return RuntimeUpdateInfo(id: RunnerID.retroArch.rawValue, displayName: "RetroArch", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
            }
            let dmgURL = URL(string: "https://buildbot.libretro.com/stable/\(latest)/apple/osx/universal/RetroArch_Metal.dmg")
            let state = Self.computeManagedState(
                isReady: isReady,
                installed: installed,
                latest: latest,
                downloadURL: dmgURL,
                releasePageURL: release.htmlURL,
                expectedSHA256: nil
            )
            return RuntimeUpdateInfo(id: RunnerID.retroArch.rawValue, displayName: "RetroArch", installedVersion: installed, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(id: RunnerID.retroArch.rawValue, displayName: "RetroArch", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
        }
    }

    public func checkPPSSPPUpdate(status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        let installed = status.flatMap(Self.installedVersionString(from:))
        let isReady = status?.isReady ?? false
        let now = Date()
        do {
            // Scan recent non-draft releases so if the newest release omits a GitHub SHA-256 digest,
            // Lar Games falls back to the newest verifiable release.
            let fetch = try await fetchLatestGitHubRelease(
                owner: "hrydgard",
                repo: "ppsspp",
                scanRecentReleases: true,
                includePrereleases: false,
                assetFilter: { release in
                    release.assets.contains { asset in
                        let lower = asset.name.lowercased()
                        return (lower.contains("macos") || lower.contains("osx"))
                            && lower.hasSuffix(".zip")
                            && (asset.sha256Digest?.isEmpty == false)
                    }
                }
            )
            guard case let .found(release) = fetch else {
                return RuntimeUpdateInfo(id: RunnerID.ppsspp.rawValue, displayName: "PPSSPP", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
            }
            let latest = Self.normalizedVersionString(release.tagName)
            let asset = release.assets.first {
                let lower = $0.name.lowercased()
                return (lower.contains("macos") || lower.contains("osx")) && lower.hasSuffix(".zip")
            }
            let state: RuntimeUpdateState
            if let asset, let sha = asset.sha256Digest, !sha.isEmpty {
                state = Self.computeManagedState(
                    isReady: isReady,
                    installed: installed,
                    latest: latest,
                    downloadURL: asset.downloadURL,
                    releasePageURL: release.htmlURL,
                    expectedSHA256: sha
                )
            } else if isReady, let installed, !Self.isNewerVersion(latest, than: installed) {
                state = .upToDate(latestVersion: latest)
            } else {
                state = .checkFailed("Version \(latest) does not publish a verifiable checksum yet. Try again later.")
            }
            return RuntimeUpdateInfo(id: RunnerID.ppsspp.rawValue, displayName: "PPSSPP", installedVersion: installed, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(id: RunnerID.ppsspp.rawValue, displayName: "PPSSPP", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
        }
    }

    public func checkDolphinUpdate(status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        let installed = status.flatMap(Self.installedVersionString(from:))
        let isReady = status?.isReady ?? false
        let now = Date()
        do {
            let tags = try await fetchGitHubTags(owner: "dolphin-emu", repo: "dolphin")
            let validTags = tags.filter { tag in
                Self.isSafeURLVersionSegment(tag) && tag.first?.isNumber == true
            }
            guard let latest = validTags.max(by: { Self.compareVersions($0, $1) == .orderedAscending }) else {
                return RuntimeUpdateInfo(id: RunnerID.dolphin.rawValue, displayName: "Dolphin", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
            }
            let dmgURL = URL(string: "https://dl.dolphin-emu.org/releases/\(latest)/dolphin-\(latest)-universal.dmg")
            let pageURL = URL(string: "https://dolphin-emu.org/download/")
            let state = Self.computeManagedState(
                isReady: isReady,
                installed: installed,
                latest: latest,
                downloadURL: dmgURL,
                releasePageURL: pageURL,
                expectedSHA256: nil
            )
            return RuntimeUpdateInfo(id: RunnerID.dolphin.rawValue, displayName: "Dolphin", installedVersion: installed, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(id: RunnerID.dolphin.rawValue, displayName: "Dolphin", installedVersion: installed, state: .checkFailed("Couldn't check for updates right now."), checkedAt: now)
        }
    }

    public func checkProtiumUpdate(status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        let installed: String? = {
            if let v = status.flatMap(Self.installedVersionString(from:)), !v.isEmpty {
                return v
            }
            if let path = status?.resolvedPath {
                let appURL = URL(fileURLWithPath: path)
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                if let ver = RuntimeManager.bundleVersionString(at: appURL), !ver.isEmpty {
                    return ver
                }
            }
            return nil
        }()
        let isReady = status?.isReady ?? false
        let now = Date()
        do {
            let fetch = try await fetchLatestGitHubRelease(
                owner: "0xLeathery",
                repo: "protium",
                allowPrereleaseFallback: true,
                includePrereleases: true,
                assetFilter: { release in
                    release.assets.contains { $0.name.lowercased().hasSuffix(".dmg") }
                }
            )
            guard case let .found(release) = fetch else {
                return RuntimeUpdateInfo(
                    id: RunnerID.windowsProton.rawValue,
                    displayName: "Windows Runtime",
                    installedVersion: installed,
                    state: .checkFailed("Couldn't check for updates right now."),
                    checkedAt: now
                )
            }
            let latest = Self.normalizedVersionString(release.tagName)
            let asset = release.assets.first {
                let lower = $0.name.lowercased()
                return lower.hasSuffix(".dmg") && lower.contains("protium")
            } ?? release.assets.first { $0.name.lowercased().hasSuffix(".dmg") }

            let state: RuntimeUpdateState
            if let asset {
                // Protium DMG is verified via GitHub SHA-256 digest (when present) AND Developer ID Team
                // + full Protium.app bundle + Apple FEX entitlements on `bin/wine`, `bin/wineserver`, and `lsteamclient.so`.
                state = Self.computeManagedState(
                    isReady: isReady,
                    installed: installed,
                    latest: latest,
                    downloadURL: asset.downloadURL,
                    releasePageURL: release.htmlURL,
                    expectedSHA256: asset.sha256Digest
                )
            } else if isReady, let installed, !Self.isNewerVersion(latest, than: installed) {
                state = .upToDate(latestVersion: latest)
            } else {
                state = .checkFailed("No macOS disk image was found on the latest Protium release.")
            }
            return RuntimeUpdateInfo(id: RunnerID.windowsProton.rawValue, displayName: "Windows Runtime", installedVersion: installed, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(
                id: RunnerID.windowsProton.rawValue,
                displayName: "Windows Runtime",
                installedVersion: installed,
                state: .checkFailed("Couldn't check for updates right now."),
                checkedAt: now
            )
        }
    }

    public func checkSwitchRecommendation(status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        let installed = status.flatMap(Self.installedVersionString(from:))
        let now = Date()
        let isMacGlantine = status?.resolvedPath?.lowercased().contains("glantine") ?? false
        let isReady = status?.isReady ?? false
        let macGlantineInstalledVersion = isMacGlantine ? installed : nil
        do {
            let fetch = try await fetchLatestGitHubRelease(
                owner: "ScriptType",
                repo: "MacGlantine",
                allowPrereleaseFallback: true,
                includePrereleases: true,
                assetFilter: { release in
                    release.assets.contains { asset in
                        let lower = asset.name.lowercased()
                        let isMacZip = (lower.contains("macos") || lower.contains("osx")) && lower.hasSuffix(".zip")
                        return isMacZip && (asset.sha256Digest?.isEmpty == false)
                    }
                }
            )
            guard case let .found(release) = fetch else {
                return RuntimeUpdateInfo(
                    id: RunnerID.switchMetal.rawValue,
                    displayName: "Switch Emulator (MacGlantine)",
                    installedVersion: macGlantineInstalledVersion,
                    state: .checkFailed("Couldn't check for updates right now."),
                    checkedAt: now
                )
            }
            let latest = Self.normalizedVersionString(release.tagName)
            let asset = release.assets.first {
                let lower = $0.name.lowercased()
                return lower.contains("macos") && lower.contains("arm64") && lower.hasSuffix(".zip") && ($0.sha256Digest?.isEmpty == false)
            } ?? release.assets.first {
                let lower = $0.name.lowercased()
                return (lower.contains("macos") || lower.contains("osx")) && lower.hasSuffix(".zip") && ($0.sha256Digest?.isEmpty == false)
            }

            let state: RuntimeUpdateState
            if isReady && !isMacGlantine {
                // User installed Ryujinx/Eden/Sudachi in /Applications: treat as ready without nagging.
                state = .installedUnknownVersion(latestVersion: latest, releasePageURL: release.htmlURL)
            } else if let asset, let sha = asset.sha256Digest, !sha.isEmpty {
                state = Self.computeManagedState(
                    isReady: isMacGlantine && isReady,
                    installed: macGlantineInstalledVersion,
                    latest: latest,
                    downloadURL: asset.downloadURL,
                    releasePageURL: release.htmlURL,
                    expectedSHA256: sha
                )
            } else if isMacGlantine, let installed, !Self.isNewerVersion(latest, than: installed) {
                state = .upToDate(latestVersion: latest)
            } else {
                state = .checkFailed("No verifiable MacGlantine release was found right now.")
            }
            return RuntimeUpdateInfo(id: RunnerID.switchMetal.rawValue, displayName: "Switch Emulator (MacGlantine)", installedVersion: macGlantineInstalledVersion, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(
                id: RunnerID.switchMetal.rawValue,
                displayName: "Switch Emulator (MacGlantine)",
                installedVersion: macGlantineInstalledVersion,
                state: .checkFailed("Couldn't check for updates right now."),
                checkedAt: now
            )
        }
    }

    // MARK: - Background Managed Runtime & Core Installation

    /// Installs or updates a managed runtime (`depotdownloader-arm64`, `proton-arm64`, `ppsspp`, `retroarch`, `dolphin`, `switch-metal`, etc.)
    /// from its strict-HTTPS allowlisted upstream release into `<StorageRoot>/Runtimes/<id>/<version>/`,
    /// then automatically applies its modular post-install configuration via `RuntimeConfigurationService`.
    /// Every install requires an independently trusted SHA-256 digest and/or verified Developer ID Team signature.
    ///
    /// If post-install configuration fails AFTER atomic promotion, the runtime remains installed and
    /// `RuntimeInstallOutcome.configurationError` reports the exact failure so the caller can refresh state
    /// and offer a retry instead of falsely reporting a failed install.
    @discardableResult
    public func installManagedRuntime(
        id: String,
        version: String,
        downloadURL: URL,
        expectedSHA256: String? = nil,
        operation: RuntimeInstallOperation = .install,
        appSettingsProvider: (@Sendable () async -> AppRuntimeSettings)? = nil,
        progress: @escaping @Sendable (RuntimeInstallProgress) -> Void
    ) async throws -> RuntimeInstallOutcome {
        let currentPaths = await runtimeManager.paths
        if currentPaths.isUsingCustomStorageRoot && !currentPaths.isStorageRootAvailable {
            throw RuntimeManagerError.downloadFailed("Your storage location isn't available. Reconnect the drive or choose another location before installing or updating runtimes.")
        }

        guard downloadURL.scheme?.lowercased() == "https",
              let host = downloadURL.host?.lowercased(),
              Self.allowedDownloadHosts.contains(host)
        else {
            throw RuntimeManagerError.invalidDownloadURL(downloadURL.absoluteString)
        }

        let safeVersion = Self.normalizedVersionString(version)
        let displayName = Self.displayName(for: id)
        let verification = Self.verificationPolicy(for: id, version: safeVersion, providedSHA256: expectedSHA256)
        guard verification.expectedSHA256 != nil || (!verification.requiredBinaries.isEmpty && verification.expectedTeamID != nil) else {
            throw RuntimeManagerError.codeSignatureInvalid(
                "No verified SHA-256 digest or Developer ID Team signature policy is available for \(displayName) \(safeVersion)."
            )
        }

        progress(RuntimeInstallProgress(
            runtimeID: id,
            displayName: displayName,
            message: "Connecting to download \(displayName) \(safeVersion)…",
            fractionCompleted: nil,
            stage: "Downloading",
            operation: operation
        ))

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-rt-dl-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let filename = downloadURL.lastPathComponent.isEmpty ? "archive.zip" : downloadURL.lastPathComponent
        let downloadedURL = tempRoot.appendingPathComponent(filename)
        try await downloadFileSafely(
            from: downloadURL,
            to: downloadedURL,
            maxBytes: Self.maxRuntimeDownloadBytes,
            onProgress: { frac, downloadedBytes, expectedBytes, bytesPerSecond in
                progress(RuntimeInstallProgress(
                    runtimeID: id,
                    displayName: displayName,
                    message: "Downloading \(displayName) \(safeVersion)…",
                    fractionCompleted: frac,
                    downloadedBytes: downloadedBytes,
                    expectedBytes: expectedBytes > 0 ? expectedBytes : nil,
                    bytesPerSecond: bytesPerSecond,
                    stage: "Downloading",
                    operation: operation
                ))
            }
        )

        try Task.checkCancellation()

        let ext = downloadedURL.pathExtension.lowercased()
        if ext == "dmg" {
            let installed = try await runtimeManager.installVerifiedDMG(
                dmgURL: downloadedURL,
                expectedSHA256: verification.expectedSHA256,
                runtimeID: id,
                version: safeVersion,
                requiredCodeSignBinaries: verification.requiredBinaries,
                expectedTeamID: verification.expectedTeamID,
                onStage: { stage, detail, frac in
                    progress(RuntimeInstallProgress(
                        runtimeID: id,
                        displayName: displayName,
                        message: detail,
                        fractionCompleted: frac,
                        stage: stage,
                        operation: operation
                    ))
                }
            )
            return await configurePromotedRuntime(
                id: id,
                safeVersion: safeVersion,
                installedDirectory: installed,
                displayName: displayName,
                operation: operation,
                appSettingsProvider: appSettingsProvider,
                progress: progress
            )
        }

        progress(RuntimeInstallProgress(
            runtimeID: id,
            displayName: displayName,
            message: "Verifying & extracting \(displayName) \(safeVersion)…",
            fractionCompleted: nil,
            stage: "Verifying",
            operation: operation
        ))
        try Task.checkCancellation()

        let dest = try await runtimeManager.installVerifiedArchive(
            archiveURL: downloadedURL,
            expectedSHA256: verification.expectedSHA256,
            runtimeID: id,
            version: safeVersion,
            requiredCodeSignBinaries: verification.requiredBinaries,
            expectedTeamID: verification.expectedTeamID
        )

        if id == "depotdownloader-arm64" {
            let binURL = dest.appendingPathComponent("DepotDownloader")
            if FileManager.default.fileExists(atPath: binURL.path) {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
            }
        }

        return await configurePromotedRuntime(
            id: id,
            safeVersion: safeVersion,
            installedDirectory: dest,
            displayName: displayName,
            operation: operation,
            appSettingsProvider: appSettingsProvider,
            progress: progress
        )
    }

    /// Shared post-promotion configurator hook for both DMG and archive installs.
    /// Protects pre-upgrade legacy managed installs: when updating or reinstalling an unconfigured runtime
    /// that already has saves in its standard macOS directory, preserves those saves instead of silently
    /// creating a fresh isolated profile.
    private func configurePromotedRuntime(
        id: String,
        safeVersion: String,
        installedDirectory: URL,
        displayName: String,
        operation: RuntimeInstallOperation,
        appSettingsProvider: (@Sendable () async -> AppRuntimeSettings)?,
        progress: @escaping @Sendable (RuntimeInstallProgress) -> Void
    ) async -> RuntimeInstallOutcome {
        let latestPaths = await runtimeManager.paths
        let effectiveSettings: AppRuntimeSettings
        if let appSettingsProvider {
            effectiveSettings = await appSettingsProvider()
        } else {
            effectiveSettings = AppRuntimeSettings(paths: latestPaths)
        }

        let configService = RuntimeConfigurationService()
        let hasExistingMarker = RuntimeConfigurationMarker.read(
            in: effectiveSettings.paths.emulatorDataDirectory(for: id)
        ) != nil
        if (operation == .update || operation == .reinstall),
           !hasExistingMarker,
           configService.hasExistingStandardMacOSData(runtimeID: id) {
            progress(RuntimeInstallProgress(
                runtimeID: id,
                displayName: displayName,
                message: "\(operation.completedVerb) \(displayName) \(safeVersion) (kept existing macOS saves).",
                fractionCompleted: 1.0,
                stage: "Done",
                operation: operation
            ))
            return RuntimeInstallOutcome(installedDirectory: installedDirectory, configurationError: nil)
        }

        progress(RuntimeInstallProgress(
            runtimeID: id,
            displayName: displayName,
            message: "Configuring \(displayName)…",
            fractionCompleted: 0.96,
            stage: "Configuring",
            operation: operation
        ))
        let appBundlePath = await runtimeManager.resolvedAppBundlePath(inside: installedDirectory) ?? installedDirectory.path
        var configErr: String?
        do {
            _ = try configService.apply(
                runtimeID: id,
                settings: effectiveSettings,
                installedRuntimePath: appBundlePath,
                installedVersion: safeVersion,
                installedSource: .managed
            )
        } catch {
            configErr = error.localizedDescription
        }

        progress(RuntimeInstallProgress(
            runtimeID: id,
            displayName: displayName,
            message: configErr == nil
                ? "\(operation.completedVerb) and configured \(displayName) \(safeVersion)."
                : "\(operation.completedVerb) \(displayName) \(safeVersion) (configuration needs retry).",
            fractionCompleted: 1.0,
            stage: "Done",
            operation: operation
        ))
        return RuntimeInstallOutcome(installedDirectory: installedDirectory, configurationError: configErr)
    }

    private struct VerificationPolicy {
        let expectedSHA256: String?
        let requiredBinaries: [RequiredCodeSignBinary]
        let expectedTeamID: String?
    }

    private nonisolated static func displayName(for runtimeID: String) -> String {
        switch runtimeID {
        case "depotdownloader-arm64": return "Windows Steam Downloader"
        case "proton-arm64": return "Windows Runtime (Protium)"
        default:
            if let runner = RunnerID(rawValue: runtimeID) {
                return runner.displayName
            }
            return runtimeID.capitalized
        }
    }

    private nonisolated static func verificationPolicy(
        for runtimeID: String,
        version: String,
        providedSHA256: String?
    ) -> VerificationPolicy {
        let cleanSHA = providedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveProvidedSHA = (cleanSHA?.isEmpty == false) ? cleanSHA : nil
        switch runtimeID {
        case "proton-arm64":
            return VerificationPolicy(
                expectedSHA256: effectiveProvidedSHA,
                requiredBinaries: [
                    RequiredCodeSignBinary(
                        path: "Protium.app",
                        requiredEntitlements: []
                    ),
                    RequiredCodeSignBinary(
                        path: "Protium.app/Contents/SharedSupport/runtime/bin/wine",
                        requiredEntitlements: RuntimeManager.protiumRequiredEntitlements
                    ),
                    RequiredCodeSignBinary(
                        path: "Protium.app/Contents/SharedSupport/runtime/bin/wineserver",
                        requiredEntitlements: []
                    ),
                    RequiredCodeSignBinary(
                        path: "Protium.app/Contents/SharedSupport/runtime/lib/wine/aarch64-unix/lsteamclient.so",
                        requiredEntitlements: []
                    ),
                ],
                expectedTeamID: RuntimeManager.protiumExpectedTeamID
            )
        case "retroarch":
            return VerificationPolicy(
                expectedSHA256: effectiveProvidedSHA,
                requiredBinaries: [RequiredCodeSignBinary(path: "RetroArch.app")],
                expectedTeamID: retroArchExpectedTeamID
            )
        case "dolphin":
            return VerificationPolicy(
                expectedSHA256: effectiveProvidedSHA,
                requiredBinaries: [RequiredCodeSignBinary(path: "Dolphin.app")],
                expectedTeamID: dolphinExpectedTeamID
            )
        case "ppsspp":
            // Authenticity is anchored by GitHub's official SHA-256 digest.
            return VerificationPolicy(
                expectedSHA256: effectiveProvidedSHA,
                requiredBinaries: [],
                expectedTeamID: nil
            )
        case "switch-metal":
            // Official GitHub MacGlantine arm64 zips are ad-hoc signed; authenticity is anchored by GitHub's official SHA-256 digest.
            return VerificationPolicy(
                expectedSHA256: effectiveProvidedSHA,
                requiredBinaries: [],
                expectedTeamID: nil
            )
        case "depotdownloader-arm64":
            let pinned = effectiveProvidedSHA ?? pinnedDepotDownloaderSHA256ByVersion[version]
            return VerificationPolicy(expectedSHA256: pinned, requiredBinaries: [], expectedTeamID: nil)
        default:
            return VerificationPolicy(expectedSHA256: effectiveProvidedSHA, requiredBinaries: [], expectedTeamID: nil)
        }
    }

    /// Downloads and installs a missing arm64 libretro core (e.g. `mgba_libretro.dylib`) into RetroArch's cores directory,
    /// using `RuntimeManager.extractArchiveSafely` to inspect every archive entry BEFORE extraction (zip-slip & symlink safe)
    /// and never overwriting a core that appeared concurrently.
    public func ensureRetroArchCore(
        for system: PlatformSystem,
        progress: @escaping @Sendable (RuntimeInstallProgress) -> Void
    ) async throws -> URL? {
        let currentPaths = await runtimeManager.paths
        if currentPaths.isUsingCustomRuntimesRoot && !currentPaths.isCustomRuntimesRootAvailable {
            throw RuntimeManagerError.downloadFailed("Your runtime location isn't available. Reconnect the drive or choose another location before installing emulator cores.")
        }

        guard let coreName = RetroArchRunner.coreFilename(for: system) else { return nil }
        let fm = FileManager.default
        let targetCoresDir: URL
        if let explicitCoresDirectory {
            targetCoresDir = explicitCoresDirectory
        } else {
            targetCoresDir = try await runtimeManager.anchoredRetroArchCoresDirectory()
        }
        let destURL = targetCoresDir.appendingPathComponent(coreName)
        if fm.fileExists(atPath: destURL.path) {
            return destURL
        }

        guard let url = URL(string: "https://buildbot.libretro.com/nightly/apple/osx/arm64/latest/\(coreName).zip") else {
            return nil
        }

        progress(RuntimeInstallProgress(
            runtimeID: "retroarch-core:\(coreName)",
            displayName: "\(system.displayName) Core",
            message: "Downloading \(system.displayName) core…",
            fractionCompleted: nil,
            stage: "Downloading",
            operation: .coreInstall
        ))

        let tempRoot = fm.temporaryDirectory.appendingPathComponent("lar-core-\(UUID().uuidString.lowercased())", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let zipURL = tempRoot.appendingPathComponent("\(coreName).zip")
        try await downloadFileSafely(
            from: url,
            to: zipURL,
            maxBytes: Self.maxCoreDownloadBytes,
            onProgress: { frac, downloadedBytes, expectedBytes, bytesPerSecond in
                progress(RuntimeInstallProgress(
                    runtimeID: "retroarch-core:\(coreName)",
                    displayName: "\(system.displayName) Core",
                    message: "Downloading \(system.displayName) core…",
                    fractionCompleted: frac,
                    downloadedBytes: downloadedBytes,
                    expectedBytes: expectedBytes > 0 ? expectedBytes : nil,
                    bytesPerSecond: bytesPerSecond,
                    stage: "Downloading",
                    operation: .coreInstall
                ))
            }
        )

        progress(RuntimeInstallProgress(
            runtimeID: "retroarch-core:\(coreName)",
            displayName: "\(system.displayName) Core",
            message: "Extracting \(system.displayName) core…",
            fractionCompleted: nil,
            stage: "Installing",
            operation: .coreInstall
        ))
        try Task.checkCancellation()

        // Revalidate anchored cores destination immediately before committing extracted core!
        let finalCoresDir: URL
        if let explicitCoresDirectory {
            finalCoresDir = explicitCoresDirectory
        } else {
            finalCoresDir = try await runtimeManager.anchoredRetroArchCoresDirectory()
        }
        guard finalCoresDir.standardizedFileURL == targetCoresDir.standardizedFileURL else {
            throw RuntimeManagerError.downloadFailed("Runtime location changed while installing emulator core. Try again.")
        }

        return try Self.installCoreFromArchive(
            zipURL: zipURL,
            coreName: coreName,
            destinationDirectory: finalCoresDir,
            displayName: "\(system.displayName) Core",
            progress: progress
        )
    }

    /// Safely extracts a libretro core `.zip` using `RuntimeManager.extractArchiveSafely` (pre-validates
    /// all archive entries for traversal, hardlinks, and symlinks) and moves the core into `destinationDirectory`
    /// without overwriting an already-present destination.
    public nonisolated static func installCoreFromArchive(
        zipURL: URL,
        coreName: String,
        destinationDirectory: URL,
        displayName: String = "Libretro Core",
        progress: (@Sendable (RuntimeInstallProgress) -> Void)? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let destURL = destinationDirectory.appendingPathComponent(coreName)
        if fm.fileExists(atPath: destURL.path) {
            return destURL
        }

        let extractDir = fm.temporaryDirectory.appendingPathComponent("lar-core-ext-\(UUID().uuidString.lowercased())", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: extractDir) }

        try RuntimeManager.extractArchiveSafely(archiveURL: zipURL, into: extractDir)

        let extractedCore = extractDir.appendingPathComponent(coreName)
        guard fm.fileExists(atPath: extractedCore.path) else {
            throw RuntimeManagerError.extractionFailed("Expected \(coreName) inside downloaded archive.")
        }

        let attrs = try fm.attributesOfItem(atPath: extractedCore.path)
        guard (attrs[.type] as? FileAttributeType) == .typeRegular else {
            throw RuntimeManagerError.unsafeArchiveEntry(coreName)
        }

        try Task.checkCancellation()
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        // Never overwrite a core that a user or concurrent task installed while we were downloading.
        if !fm.fileExists(atPath: destURL.path) {
            try fm.moveItem(at: extractedCore, to: destURL)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destURL.path)
        }

        progress?(RuntimeInstallProgress(
            runtimeID: "retroarch-core:\(coreName)",
            displayName: displayName,
            message: "Installed \(displayName).",
            fractionCompleted: 1.0,
            stage: "Done",
            operation: .coreInstall
        ))
        return destURL
    }

    // MARK: - Helpers

    private struct GitHubAsset {
        let name: String
        let downloadURL: URL
        let sha256Digest: String?
    }

    private struct GitHubRelease {
        let tagName: String
        let htmlURL: URL
        let assets: [GitHubAsset]
    }

    private enum GitHubReleaseFetchResult {
        case found(GitHubRelease)
        case noPublishedRelease
        case httpError(Int)
    }

    /// Sends a conditional GitHub API metadata request with `If-None-Match` ETag caching so repeated
    /// update checks return cached JSON on `304 Not Modified` without burning GitHub's unauthenticated rate limit.
    private func sendGitHubMetadataRequest(url: URL, maxBytes: Int) async throws -> ArtworkHTTPResponse {
        let key = url.absoluteString
        var req = URLRequest(url: url)
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let cached = metadataETagCache[key] {
            req.setValue(cached.etag, forHTTPHeaderField: "If-None-Match")
        }
        let resp = try await httpClient.send(req, maxBytes: maxBytes)
        if resp.statusCode == 304, let cached = metadataETagCache[key] {
            return ArtworkHTTPResponse(statusCode: 200, headers: resp.headers, data: cached.data)
        }
        if (200..<300).contains(resp.statusCode),
           let etag = resp.headers["etag"], !etag.isEmpty {
            metadataETagCache[key] = (etag: etag, data: resp.data)
        }
        return resp
    }

    private func fetchLatestGitHubRelease(
        owner: String,
        repo: String,
        allowPrereleaseFallback: Bool = false,
        scanRecentReleases: Bool = false,
        includePrereleases: Bool = false,
        assetFilter: ((GitHubRelease) -> Bool)? = nil
    ) async throws -> GitHubReleaseFetchResult {
        if includePrereleases || scanRecentReleases,
           let listURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases?per_page=10") {
            let listResp = try await sendGitHubMetadataRequest(url: listURL, maxBytes: 1 * 1024 * 1024)
            if (200..<300).contains(listResp.statusCode),
               let arr = try? JSONSerialization.jsonObject(with: listResp.data) as? [[String: Any]] {
                let candidates = arr.filter { entry in
                    guard (entry["draft"] as? Bool) != true else { return false }
                    if !includePrereleases && (entry["prerelease"] as? Bool) == true {
                        return false
                    }
                    return true
                }.compactMap(parseGitHubRelease)
                let matching = assetFilter.map { filter in candidates.filter(filter) } ?? candidates
                let pool = matching.isEmpty ? candidates : matching
                if let newest = pool.max(by: {
                    Self.compareVersions(
                        Self.normalizedVersionString($0.tagName),
                        Self.normalizedVersionString($1.tagName)
                    ) == .orderedAscending
                }) {
                    return .found(newest)
                }
                return .noPublishedRelease
            }
            if listResp.statusCode != 404 {
                return .httpError(listResp.statusCode)
            }
        }
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            return .noPublishedRelease
        }
        let resp = try await sendGitHubMetadataRequest(url: url, maxBytes: 1 * 1024 * 1024)
        if (200..<300).contains(resp.statusCode),
           let obj = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
           let parsed = parseGitHubRelease(obj) {
            return .found(parsed)
        }
        if resp.statusCode != 404 {
            return .httpError(resp.statusCode)
        }
        if allowPrereleaseFallback,
           let listURL = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases?per_page=3") {
            let listResp = try await sendGitHubMetadataRequest(url: listURL, maxBytes: 1 * 1024 * 1024)
            if (200..<300).contains(listResp.statusCode),
               let arr = try? JSONSerialization.jsonObject(with: listResp.data) as? [[String: Any]] {
                if let first = arr.first, let parsed = parseGitHubRelease(first) {
                    return .found(parsed)
                }
                return .noPublishedRelease
            }
            if listResp.statusCode != 404 {
                return .httpError(listResp.statusCode)
            }
        }
        return .noPublishedRelease
    }

    private func parseGitHubRelease(_ obj: [String: Any]) -> GitHubRelease? {
        guard let tag = obj["tag_name"] as? String, !tag.isEmpty,
              let htmlStr = obj["html_url"] as? String,
              let htmlURL = URL(string: htmlStr)
        else { return nil }
        let rawAssets = (obj["assets"] as? [[String: Any]]) ?? []
        let assets: [GitHubAsset] = rawAssets.compactMap { a in
            guard let name = a["name"] as? String,
                  let dlStr = a["browser_download_url"] as? String,
                  let dlURL = URL(string: dlStr),
                  dlURL.scheme?.lowercased() == "https"
            else { return nil }
            let digestStr = (a["digest"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let sha256: String?
            if let digestStr, digestStr.lowercased().hasPrefix("sha256:") {
                let hex = String(digestStr.dropFirst("sha256:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                sha256 = (hex.count == 64 && hex.allSatisfy(\.isHexDigit)) ? hex.lowercased() : nil
            } else {
                sha256 = nil
            }
            return GitHubAsset(name: name, downloadURL: dlURL, sha256Digest: sha256)
        }
        return GitHubRelease(tagName: tag, htmlURL: htmlURL, assets: assets)
    }

    private func fetchGitHubTags(owner: String, repo: String) async throws -> [String] {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/tags?per_page=25") else {
            return []
        }
        let resp = try await sendGitHubMetadataRequest(url: url, maxBytes: 512 * 1024)
        guard (200..<300).contains(resp.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: resp.data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { $0["name"] as? String }
    }

    /// High-speed streaming download using `URLSessionDownloadTask` (zero byte-by-byte CPU overhead)
    /// while strictly enforcing HTTPS + `allowedDownloadHosts` on redirects, enforcing `maxBytes` during
    /// transfer, emitting real-time byte & transfer-rate progress (`nil` fraction when server omits Content-Length),
    /// and supporting immediate `Task` cancellation with zero pre-resume race windows.
    private func downloadFileSafely(
        from url: URL,
        to destination: URL,
        maxBytes: Int64,
        onProgress: (@Sendable (_ fraction: Double?, _ downloadedBytes: Int64, _ expectedBytes: Int64, _ bytesPerSecond: Int64?) -> Void)? = nil
    ) async throws {
        var req = URLRequest(url: url)
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        try Task.checkCancellation()

        let delegate = StreamingDownloadDelegate(
            allowedHosts: Self.allowedDownloadHosts,
            destination: destination,
            maxBytes: maxBytes,
            onProgress: onProgress
        )
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task = session.downloadTask(with: req)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
                delegate.setContinuation(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private static func installedVersionString(from status: RuntimeStatus) -> String? {
        if case let .ready(version, _, _, _) = status {
            let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.lowercased() == "installed" || trimmed.lowercased() == "homebrew" || trimmed.lowercased() == "managed" {
                return nil
            }
            return trimmed
        }
        return nil
    }

    private static func computeManagedState(
        isReady: Bool,
        installed: String?,
        latest: String,
        downloadURL: URL?,
        releasePageURL: URL?,
        expectedSHA256: String?
    ) -> RuntimeUpdateState {
        if !isReady {
            return .installAvailable(
                latestVersion: latest,
                downloadURL: downloadURL,
                releasePageURL: releasePageURL,
                expectedSHA256: expectedSHA256
            )
        }
        guard let installed else {
            // Runtime is installed and ready (e.g. Homebrew formula) without a parseable version string.
            return .installedUnknownVersion(latestVersion: latest, releasePageURL: releasePageURL)
        }
        if isNewerVersion(latest, than: installed) {
            return .updateAvailable(
                latestVersion: latest,
                downloadURL: downloadURL,
                releasePageURL: releasePageURL,
                expectedSHA256: expectedSHA256
            )
        }
        return .upToDate(latestVersion: latest)
    }
}

/// Strict HTTPS + host-allowlisted HTTP client for upstream release metadata queries
/// (prevents redirects from GitHub API endpoints to untrusted HTTPS origins).
private struct AllowedHostsHTTPClient: ArtworkHTTPClient, Sendable {
    let allowedHosts: Set<String>

    func send(_ request: URLRequest, maxBytes: Int) async throws -> ArtworkHTTPResponse {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host)
        else {
            throw RuntimeManagerError.invalidDownloadURL(request.url?.absoluteString ?? "")
        }

        let guardDelegate = MetadataRedirectGuardDelegate(allowedHosts: allowedHosts)
        let session = URLSession(configuration: .ephemeral, delegate: guardDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if let rejectedURL = guardDelegate.rejectedURL {
                throw RuntimeManagerError.invalidDownloadURL(rejectedURL)
            }
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw RuntimeManagerError.downloadFailed("Invalid server response.")
        }
        if let rejectedURL = guardDelegate.rejectedURL {
            throw RuntimeManagerError.invalidDownloadURL(rejectedURL)
        }
        guard data.count <= maxBytes else {
            throw RuntimeManagerError.downloadFailed("Metadata response exceeded size limit.")
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k).lowercased()] = String(describing: v)
        }
        return ArtworkHTTPResponse(statusCode: http.statusCode, headers: headers, data: data)
    }
}

private final class MetadataRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowedHosts: Set<String>
    private let lock = NSLock()
    private var _rejectedURL: String?

    var rejectedURL: String? { lock.withLock { _rejectedURL } }

    init(allowedHosts: Set<String>) {
        self.allowedHosts = allowedHosts
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host)
        else {
            lock.withLock { _rejectedURL = request.url?.absoluteString ?? response.url?.absoluteString ?? "" }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Strict URLSession download delegate enforcing HTTPS + host allowlist on redirects,
/// real-time `maxBytes` caps, throttled byte & speed progress, and race-free cancellation.
internal final class StreamingDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let allowedHosts: Set<String>
    private let destination: URL
    private let maxBytes: Int64
    private let onProgress: (@Sendable (_ fraction: Double?, _ downloadedBytes: Int64, _ expectedBytes: Int64, _ bytesPerSecond: Int64?) -> Void)?

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var completedResult: Result<Void, any Error>?
    private var rejectedError: (any Error)?
    private var movedFile = false
    private let startTime = CFAbsoluteTimeGetCurrent()
    private var lastReportTime: CFAbsoluteTime = 0
    private var lastSampleTime: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeed: Double = 0

    init(
        allowedHosts: Set<String>,
        destination: URL,
        maxBytes: Int64,
        onProgress: (@Sendable (_ fraction: Double?, _ downloadedBytes: Int64, _ expectedBytes: Int64, _ bytesPerSecond: Int64?) -> Void)?
    ) {
        self.allowedHosts = allowedHosts
        self.destination = destination
        self.maxBytes = maxBytes
        self.onProgress = onProgress
    }

    func setContinuation(_ cont: CheckedContinuation<Void, any Error>) {
        let earlyResult: Result<Void, any Error>? = lock.withLock {
            if let existing = completedResult {
                completedResult = nil
                return existing
            }
            continuation = cont
            return nil
        }
        if let earlyResult {
            switch earlyResult {
            case .success:
                cont.resume()
            case let .failure(error):
                cont.resume(throwing: error)
            }
        }
    }

    private func finish(with result: Result<Void, any Error>) {
        let cont: CheckedContinuation<Void, any Error>? = lock.withLock {
            if let c = continuation {
                continuation = nil
                return c
            }
            if completedResult == nil {
                completedResult = result
            }
            return nil
        }
        guard let cont else { return }
        switch result {
        case .success:
            cont.resume()
        case let .failure(error):
            cont.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedHosts.contains(host)
        else {
            lock.withLock {
                if rejectedError == nil {
                    rejectedError = RuntimeManagerError.invalidDownloadURL(request.url?.absoluteString ?? "")
                }
            }
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
            lock.withLock {
                if rejectedError == nil {
                    rejectedError = RuntimeManagerError.downloadFailed(
                        "The download exceeded the maximum allowed size (\(maxBytes / (1024 * 1024)) MB)."
                    )
                }
            }
            downloadTask.cancel()
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        let shouldReport: (emit: Bool, speed: Int64?) = lock.withLock {
            let dt = now - lastSampleTime
            if dt >= 0.25 {
                let instSpeed = Double(totalBytesWritten - lastSampleBytes) / dt
                smoothedSpeed = smoothedSpeed == 0 ? instSpeed : (smoothedSpeed * 0.65 + instSpeed * 0.35)
                lastSampleTime = now
                lastSampleBytes = totalBytesWritten
            } else if smoothedSpeed == 0, now - startTime >= 0.1 {
                smoothedSpeed = Double(totalBytesWritten) / (now - startTime)
            }
            let emit = (now - lastReportTime >= 0.10) || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
            if emit {
                lastReportTime = now
            }
            let bps: Int64? = smoothedSpeed > 1 ? Int64(smoothedSpeed) : nil
            return (emit, bps)
        }

        if shouldReport.emit {
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : -1
            let frac: Double? = expected > 0 ? min(1.0, Double(totalBytesWritten) / Double(expected)) : nil
            onProgress?(frac, totalBytesWritten, expected, shouldReport.speed)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let alreadyRejected = lock.withLock { rejectedError != nil }
        if alreadyRejected { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            lock.withLock {
                if rejectedError == nil {
                    rejectedError = RuntimeManagerError.downloadFailed("Couldn't download the file (HTTP \(http.statusCode)). Try again later.")
                }
            }
            return
        }

        let fm = FileManager.default
        let fileSize = ((try? fm.attributesOfItem(atPath: location.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            lock.withLock {
                if rejectedError == nil {
                    rejectedError = RuntimeManagerError.downloadFailed("The downloaded file was empty. Try again later.")
                }
            }
            return
        }
        guard fileSize <= maxBytes else {
            lock.withLock {
                if rejectedError == nil {
                    rejectedError = RuntimeManagerError.downloadFailed(
                        "The download exceeded the maximum allowed size (\(maxBytes / (1024 * 1024)) MB)."
                    )
                }
            }
            return
        }

        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            let finalSpeed: Int64? = lock.withLock {
                movedFile = true
                return smoothedSpeed > 1 ? Int64(smoothedSpeed) : nil
            }
            let expected = downloadTask.countOfBytesExpectedToReceive > 0
                ? downloadTask.countOfBytesExpectedToReceive
                : fileSize
            onProgress?(1.0, fileSize, expected, finalSpeed)
        } catch {
            lock.withLock {
                if rejectedError == nil {
                    rejectedError = RuntimeManagerError.downloadFailed("Couldn't save the downloaded file: \(error.localizedDescription)")
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let state = lock.withLock { (rejectedError, movedFile) }
        if let rejected = state.0 {
            finish(with: .failure(rejected))
            return
        }
        if let error {
            if (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled {
                finish(with: .failure(CancellationError()))
            } else {
                finish(with: .failure(RuntimeManagerError.downloadFailed("Couldn't download the file: \(error.localizedDescription)")))
            }
            return
        }
        if state.1 {
            finish(with: .success(()))
        } else {
            finish(with: .failure(RuntimeManagerError.downloadFailed("The download didn't complete. Try again later.")))
        }
    }
}

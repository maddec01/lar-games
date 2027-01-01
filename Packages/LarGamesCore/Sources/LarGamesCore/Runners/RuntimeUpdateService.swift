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

public struct RuntimeInstallProgress: Sendable, Equatable {
    public let runtimeID: String
    public let displayName: String
    public let message: String
    public let fractionCompleted: Double?
    public let downloadedBytes: Int64?
    public let expectedBytes: Int64?
    public let stage: String

    public init(
        runtimeID: String,
        displayName: String,
        message: String,
        fractionCompleted: Double? = nil,
        downloadedBytes: Int64? = nil,
        expectedBytes: Int64? = nil,
        stage: String = "Preparing"
    ) {
        self.runtimeID = runtimeID
        self.displayName = displayName
        self.message = message
        self.fractionCompleted = fractionCompleted
        self.downloadedBytes = downloadedBytes
        self.expectedBytes = expectedBytes
        self.stage = stage
    }
}

public struct PortableDriveInspection: Sendable, Equatable {
    public let rootPath: String
    public let foundRuntimes: [String]
    public let coreCount: Int
    public let hasSaveVault: Bool

    public init(rootPath: String, foundRuntimes: [String], coreCount: Int, hasSaveVault: Bool) {
        self.rootPath = rootPath
        self.foundRuntimes = foundRuntimes
        self.coreCount = coreCount
        self.hasSaveVault = hasSaveVault
    }

    public var isEmpty: Bool {
        foundRuntimes.isEmpty && coreCount == 0 && !hasSaveVault
    }

    public var summaryText: String {
        var readyParts: [String] = []
        if !foundRuntimes.isEmpty {
            readyParts.append(foundRuntimes.joined(separator: ", "))
        }
        if coreCount > 0 {
            readyParts.append("\(coreCount) emulator \(coreCount == 1 ? "core" : "cores")")
        }
        var segments: [String] = []
        if !readyParts.isEmpty {
            segments.append("Found in this folder: \(readyParts.joined(separator: " · ")) — ready to use.")
        }
        if hasSaveVault {
            segments.append("Existing Save Vault folder detected.")
        }
        if segments.isEmpty {
            return "Ready to use — emulators and cores will be installed in this folder."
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

    private static let maxRuntimeDownloadBytes: Int64 = 512 * 1024 * 1024
    private static let maxCoreDownloadBytes: Int64 = 64 * 1024 * 1024

    private let runtimeManager: RuntimeManager
    private let httpClient: any ArtworkHTTPClient
    private let explicitCoresDirectory: URL?

    public init(
        runtimeManager: RuntimeManager,
        httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient(),
        retroArchCoresDirectory: URL? = nil
    ) {
        self.runtimeManager = runtimeManager
        self.httpClient = httpClient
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
        return lClean.compare(iClean, options: [.caseInsensitive, .numeric])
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
        async let raInfo = checkRetroArchUpdate(status: summaries.first { $0.runnerID == .retroArch }?.status)
        async let ppssppInfo = checkPPSSPPUpdate(status: summaries.first { $0.runnerID == .ppsspp }?.status)
        async let dolphinInfo = checkDolphinUpdate(status: summaries.first { $0.runnerID == .dolphin }?.status)
        async let protonInfo = checkProtiumUpdate(status: summaries.first { $0.runnerID == .windowsProton }?.status)
        async let switchInfo = checkSwitchRecommendation(status: summaries.first { $0.runnerID == .switchMetal }?.status)

        let all = await [appInfo, depotInfo, raInfo, ppssppInfo, dolphinInfo, protonInfo, switchInfo]
        for item in all {
            results[item.id] = item
        }
        return results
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
            let fetch = try await fetchLatestGitHubRelease(owner: "SteamRE", repo: "DepotDownloader")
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
                state = .manualRecommendation(
                    latestVersion: latest,
                    releasePageURL: release.htmlURL,
                    note: "This version can't be installed automatically. Download it from GitHub Releases."
                )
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
            let fetch = try await fetchLatestGitHubRelease(owner: "hrydgard", repo: "ppsspp")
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
                state = .manualRecommendation(
                    latestVersion: latest,
                    releasePageURL: release.htmlURL,
                    note: "This version can't be installed automatically. Download it from GitHub Releases."
                )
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
            if let path = status?.resolvedPath {
                let appURL = URL(fileURLWithPath: path)
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
                if let data = try? Data(contentsOf: plistURL),
                   let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                   let ver = plist["CFBundleShortVersionString"] as? String, !ver.isEmpty {
                    return ver
                }
            }
            return status.flatMap(Self.installedVersionString(from:))
        }()
        let now = Date()
        do {
            let fetch = try await fetchLatestGitHubRelease(owner: "0xLeathery", repo: "protium", allowPrereleaseFallback: true)
            let release: GitHubRelease? = if case let .found(r) = fetch { r } else { nil }
            let latest = release.map { Self.normalizedVersionString($0.tagName) }
            let page = release?.htmlURL ?? Self.protiumReleasesURL
            let state: RuntimeUpdateState
            if let installed, let latest {
                if Self.isNewerVersion(latest, than: installed) {
                    state = .manualRecommendation(
                        latestVersion: latest,
                        releasePageURL: page,
                        note: "Protium \(latest) is available on GitHub Releases."
                    )
                } else {
                    state = .upToDate(latestVersion: latest)
                }
            } else {
                state = .manualRecommendation(
                    latestVersion: latest,
                    releasePageURL: page,
                    note: "Install Protium to play Windows Steam games on Apple silicon (macOS 27+)."
                )
            }
            return RuntimeUpdateInfo(id: RunnerID.windowsProton.rawValue, displayName: "Windows Runtime", installedVersion: installed, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(
                id: RunnerID.windowsProton.rawValue,
                displayName: "Windows Runtime",
                installedVersion: installed,
                state: .manualRecommendation(latestVersion: nil, releasePageURL: Self.protiumReleasesURL, note: "Install Protium to play Windows Steam games on Apple silicon."),
                checkedAt: now
            )
        }
    }

    public func checkSwitchRecommendation(status: RuntimeStatus?) async -> RuntimeUpdateInfo {
        let installed = status.flatMap(Self.installedVersionString(from:))
        let now = Date()
        let isMacGlantine = status?.resolvedPath?.lowercased().contains("glantine") ?? false
        let macGlantineInstalledVersion = isMacGlantine ? installed : nil
        do {
            let fetch = try await fetchLatestGitHubRelease(owner: "ScriptType", repo: "MacGlantine", allowPrereleaseFallback: true)
            let release: GitHubRelease? = if case let .found(r) = fetch { r } else { nil }
            let latest = release.map { Self.normalizedVersionString($0.tagName) }
            let page = release?.htmlURL ?? Self.macGlantineReleasesURL
            let state: RuntimeUpdateState
            if isMacGlantine, let installed, let latest, !Self.isNewerVersion(latest, than: installed) {
                state = .upToDate(latestVersion: latest)
            } else if isMacGlantine, let latest {
                state = .manualRecommendation(
                    latestVersion: latest,
                    releasePageURL: page,
                    note: "MacGlantine \(latest) is available on GitHub Releases."
                )
            } else if status?.isReady == true {
                state = .manualRecommendation(
                    latestVersion: nil,
                    releasePageURL: page,
                    note: "Switch emulator detected. MacGlantine is also available on GitHub Releases."
                )
            } else {
                state = .manualRecommendation(
                    latestVersion: latest,
                    releasePageURL: page,
                    note: "We recommend MacGlantine for Switch 1 & 2 on Apple silicon. Install it in /Applications."
                )
            }
            return RuntimeUpdateInfo(id: RunnerID.switchMetal.rawValue, displayName: "Switch Emulator", installedVersion: macGlantineInstalledVersion, state: state, checkedAt: now)
        } catch {
            return RuntimeUpdateInfo(
                id: RunnerID.switchMetal.rawValue,
                displayName: "Switch Emulator",
                installedVersion: macGlantineInstalledVersion,
                state: .manualRecommendation(
                    latestVersion: nil,
                    releasePageURL: Self.macGlantineReleasesURL,
                    note: "We recommend MacGlantine for Switch 1 & 2 on Apple silicon. Install it in /Applications."
                ),
                checkedAt: now
            )
        }
    }

    // MARK: - Background Managed Runtime & Core Installation

    /// Installs or updates a managed runtime (`depotdownloader-arm64`, `ppsspp`, `retroarch`, `dolphin`)
    /// from its strict-HTTPS allowlisted upstream release into `~/Library/Application Support/Lar Games/Runtimes/<id>/<version>/`.
    /// Every install requires an independently trusted SHA-256 digest and/or verified Developer ID Team signature.
    public func installManagedRuntime(
        id: String,
        version: String,
        downloadURL: URL,
        expectedSHA256: String? = nil,
        progress: @escaping @Sendable (RuntimeInstallProgress) -> Void
    ) async throws -> URL {
        let currentPaths = await runtimeManager.paths
        if currentPaths.isUsingCustomRuntimesRoot && !currentPaths.isCustomRuntimesRootAvailable {
            throw RuntimeManagerError.downloadFailed("Your runtime location isn't available. Reconnect the drive or choose another location before installing or updating runtimes.")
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
            fractionCompleted: 0.05,
            stage: "Downloading"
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
            onProgress: { frac, downloadedBytes, expectedBytes in
                let pct = 0.08 + frac * 0.64
                let sizeLabel: String
                if expectedBytes > 0 {
                    sizeLabel = " (\(ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: expectedBytes, countStyle: .file)))"
                } else {
                    sizeLabel = " (\(ByteCountFormatter.string(fromByteCount: downloadedBytes, countStyle: .file)))"
                }
                progress(RuntimeInstallProgress(
                    runtimeID: id,
                    displayName: displayName,
                    message: "Downloading \(displayName) \(safeVersion)\(sizeLabel)…",
                    fractionCompleted: pct,
                    downloadedBytes: downloadedBytes,
                    expectedBytes: expectedBytes > 0 ? expectedBytes : nil,
                    stage: "Downloading"
                ))
            }
        )

        let ext = downloadedURL.pathExtension.lowercased()
        if ext == "dmg" {
            progress(RuntimeInstallProgress(
                runtimeID: id,
                displayName: displayName,
                message: "Verifying signature & installing \(displayName) \(safeVersion)…",
                fractionCompleted: 0.78,
                stage: "Installing"
            ))
            let installed = try await installAppFromDMG(
                dmgURL: downloadedURL,
                runtimeID: id,
                version: safeVersion,
                requiredCodeSignBinaries: verification.requiredBinaries,
                expectedTeamID: verification.expectedTeamID
            )
            progress(RuntimeInstallProgress(
                runtimeID: id,
                displayName: displayName,
                message: "Installed \(displayName) \(safeVersion).",
                fractionCompleted: 1.0,
                stage: "Done"
            ))
            return installed
        }

        progress(RuntimeInstallProgress(
            runtimeID: id,
            displayName: displayName,
            message: "Verifying & extracting \(displayName) \(safeVersion)…",
            fractionCompleted: 0.78,
            stage: "Installing"
        ))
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

        progress(RuntimeInstallProgress(runtimeID: id, displayName: displayName, message: "Installed \(displayName) \(safeVersion).", fractionCompleted: 1.0, stage: "Done"))
        return dest
    }

    private struct VerificationPolicy {
        let expectedSHA256: String?
        let requiredBinaries: [RequiredCodeSignBinary]
        let expectedTeamID: String?
    }

    private nonisolated static func displayName(for runtimeID: String) -> String {
        switch runtimeID {
        case "depotdownloader-arm64": return "Windows Steam Downloader"
        case "retroarch": return "RetroArch"
        case "ppsspp": return "PPSSPP"
        case "dolphin": return "Dolphin"
        default: return runtimeID.capitalized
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
            // Official GitHub PPSSPP macOS zips are ad-hoc signed; authenticity is anchored by GitHub's official SHA-256 digest.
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
            targetCoresDir = await runtimeManager.effectiveRetroArchCoresDirectory()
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
            fractionCompleted: 0.12,
            stage: "Downloading"
        ))

        let tempRoot = fm.temporaryDirectory.appendingPathComponent("lar-core-\(UUID().uuidString.lowercased())", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let zipURL = tempRoot.appendingPathComponent("\(coreName).zip")
        try await downloadFileSafely(
            from: url,
            to: zipURL,
            maxBytes: Self.maxCoreDownloadBytes,
            onProgress: { frac, downloadedBytes, expectedBytes in
                progress(RuntimeInstallProgress(
                    runtimeID: "retroarch-core:\(coreName)",
                    displayName: "\(system.displayName) Core",
                    message: "Downloading \(system.displayName) core…",
                    fractionCompleted: 0.10 + frac * 0.65,
                    downloadedBytes: downloadedBytes,
                    expectedBytes: expectedBytes > 0 ? expectedBytes : nil,
                    stage: "Downloading"
                ))
            }
        )

        return try Self.installCoreFromArchive(
            zipURL: zipURL,
            coreName: coreName,
            destinationDirectory: targetCoresDir,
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
            stage: "Done"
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

    private func fetchLatestGitHubRelease(
        owner: String,
        repo: String,
        allowPrereleaseFallback: Bool = false
    ) async throws -> GitHubReleaseFetchResult {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            return .noPublishedRelease
        }
        var req = URLRequest(url: url)
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let resp = try await httpClient.send(req, maxBytes: 1 * 1024 * 1024)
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
            var listReq = URLRequest(url: listURL)
            listReq.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            listReq.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let listResp = try await httpClient.send(listReq, maxBytes: 1 * 1024 * 1024)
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
        var req = URLRequest(url: url)
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let resp = try await httpClient.send(req, maxBytes: 512 * 1024)
        guard (200..<300).contains(resp.statusCode),
              let arr = try? JSONSerialization.jsonObject(with: resp.data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { $0["name"] as? String }
    }

    /// Streams the download to disk while enforcing `maxBytes` DURING transfer (never allowing an oversized
    /// response to fill temporary disk before checking) and emitting real byte-level download progress.
    private func downloadFileSafely(
        from url: URL,
        to destination: URL,
        maxBytes: Int64,
        onProgress: (@Sendable (_ fraction: Double, _ downloadedBytes: Int64, _ expectedBytes: Int64) -> Void)? = nil
    ) async throws {
        var req = URLRequest(url: url)
        req.setValue("LarGames/1.0 (macOS)", forHTTPHeaderField: "User-Agent")

        let delegate = HTTPSHostGuardDelegate(allowedHosts: Self.allowedDownloadHosts)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (bytesStream, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw RuntimeManagerError.downloadFailed("Couldn't download the file. Try again later.")
        }
        let expectedBytes = response.expectedContentLength
        if expectedBytes > maxBytes {
            throw RuntimeManagerError.downloadFailed("The download exceeded the maximum allowed size (\(maxBytes / (1024 * 1024)) MB).")
        }

        let fm = FileManager.default
        let partURL = destination.appendingPathExtension("part")
        try? fm.removeItem(at: partURL)
        fm.createFile(atPath: partURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partURL)
        defer {
            try? handle.close()
            if fm.fileExists(atPath: partURL.path) {
                try? fm.removeItem(at: partURL)
            }
        }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var totalWritten: Int64 = 0
        var lastReportedBytes: Int64 = 0

        for try await byte in bytesStream {
            buffer.append(byte)
            if buffer.count >= 64 * 1024 {
                totalWritten += Int64(buffer.count)
                if totalWritten > maxBytes {
                    throw RuntimeManagerError.downloadFailed("The download exceeded the maximum allowed size (\(maxBytes / (1024 * 1024)) MB).")
                }
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                if totalWritten - lastReportedBytes >= 256 * 1024 {
                    lastReportedBytes = totalWritten
                    let frac = expectedBytes > 0 ? min(1.0, Double(totalWritten) / Double(expectedBytes)) : 0.35
                    onProgress?(frac, totalWritten, expectedBytes)
                }
            }
        }
        if !buffer.isEmpty {
            totalWritten += Int64(buffer.count)
            if totalWritten > maxBytes {
                throw RuntimeManagerError.downloadFailed("The download exceeded the maximum allowed size (\(maxBytes / (1024 * 1024)) MB).")
            }
            try handle.write(contentsOf: buffer)
        }
        try handle.close()

        guard totalWritten > 0 else {
            throw RuntimeManagerError.downloadFailed("The downloaded file was empty. Try again later.")
        }
        onProgress?(1.0, totalWritten, expectedBytes)

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: partURL, to: destination)
    }

    private func installAppFromDMG(
        dmgURL: URL,
        runtimeID: String,
        version: String,
        requiredCodeSignBinaries: [RequiredCodeSignBinary],
        expectedTeamID: String?
    ) async throws -> URL {
        let fm = FileManager.default
        let mountDir = fm.temporaryDirectory.appendingPathComponent("lar-dmg-\(UUID().uuidString.lowercased())", isDirectory: true)
        try fm.createDirectory(at: mountDir, withIntermediateDirectories: true)
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", "-quiet", "-force", mountDir.path]
            _ = ProcessPipeReader.runAndDrain(detach)
            try? fm.removeItem(at: mountDir)
        }

        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        // `-nobrowse -noverify -noautoopen` keeps DMG staging 100% silent with zero Finder or DiskImageMounter popups
        // while preserving stderr diagnostics if mounting fails (we independently verify Developer ID Team signature after).
        attach.arguments = ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-mountpoint", mountDir.path, dmgURL.path]
        let attachRes = ProcessPipeReader.runAndDrain(attach)
        guard attachRes.exitCode == 0 else {
            throw RuntimeManagerError.extractionFailed("Could not mount DMG: \(attachRes.stderr)")
        }

        guard let entries = try? fm.contentsOfDirectory(at: mountDir, includingPropertiesForKeys: nil),
              let appBundle = entries.first(where: { $0.pathExtension.lowercased() == "app" })
        else {
            throw RuntimeManagerError.extractionFailed("No .app bundle found inside downloaded DMG.")
        }

        // Verify the `.app` bundle inside the mounted DMG is a real directory (never a symlink escape!).
        let bundleAttrs = try fm.attributesOfItem(atPath: appBundle.path)
        guard (bundleAttrs[.type] as? FileAttributeType) == .typeDirectory else {
            throw RuntimeManagerError.unsafeArchiveEntry(appBundle.lastPathComponent)
        }

        // Package the .app into a clean zip and pass through `runtimeManager.installVerifiedArchive`
        // with Developer ID Team signature verification, zip-slip protection, active-session pinning,
        // and atomic `current`/`previous` rollback!
        let tempZip = fm.temporaryDirectory.appendingPathComponent("lar-dmg-stage-\(UUID().uuidString.lowercased()).zip")
        defer { try? fm.removeItem(at: tempZip) }

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", appBundle.path, tempZip.path]
        let dittoRes = ProcessPipeReader.runAndDrain(ditto)
        guard dittoRes.exitCode == 0 else {
            throw RuntimeManagerError.extractionFailed("Could not stage app from DMG: \(dittoRes.stderr)")
        }

        return try await runtimeManager.installVerifiedArchive(
            archiveURL: tempZip,
            expectedSHA256: nil,
            runtimeID: runtimeID,
            version: version,
            requiredCodeSignBinaries: requiredCodeSignBinaries,
            expectedTeamID: expectedTeamID
        )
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

/// Strict URLSession redirect guard blocking HTTP downgrades and any host outside `allowedHosts`.
private final class HTTPSHostGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let allowedHosts: Set<String>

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
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

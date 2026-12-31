import Foundation

public struct SteamOwnedGame: Sendable, Equatable {
    public let appID: Int
    public let title: String
    public let playtimeSeconds: Int

    public init(appID: Int, title: String, playtimeSeconds: Int) {
        self.appID = appID
        self.title = title
        self.playtimeSeconds = playtimeSeconds
    }
}

public struct SteamPlatformSupport: Sendable, Equatable {
    public let supportsMacOS: Bool
    public let supportsWindows: Bool

    public init(supportsMacOS: Bool, supportsWindows: Bool) {
        self.supportsMacOS = supportsMacOS
        self.supportsWindows = supportsWindows
    }

    public var buildVariants: [BuildVariant] {
        var result: [BuildVariant] = []
        if supportsMacOS { result.append(.macOS) }
        if supportsWindows { result.append(.windows) }
        return result
    }
}

/// First-party Valve Steam Web API & Store `appdetails` client (zero third-party proxies, zero `config.vdf` hacks).
/// Uses the same guarded HTTPS client (`URLSessionArtworkHTTPClient` / `ArtworkHTTPClient`).
public actor SteamWebAPIClient {
    private let httpClient: any ArtworkHTTPClient
    private var platformCache: [Int: SteamPlatformSupport] = [:]
    private var lastStoreQueryAt: Date = .distantPast

    public init(httpClient: any ArtworkHTTPClient = URLSessionArtworkHTTPClient()) {
        self.httpClient = httpClient
    }

    /// Queries `IPlayerService/GetOwnedGames/v1/` for owned titles + playtime baselines using Keychain-stored credentials.
    public func fetchOwnedGames(steamID64: String, apiKey: String) async throws -> [SteamOwnedGame] {
        let trimmedID = steamID64.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedKey.isEmpty else { return [] }

        var comps = URLComponents(string: "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/")
        comps?.percentEncodedQuery = ScreenScraperArtworkProvider.formEncode([
            ("key", trimmedKey),
            ("steamid", trimmedID),
            ("include_appinfo", "1"),
            ("include_played_free_games", "1"),
            ("format", "json"),
        ])
        guard let url = comps?.url else { return [] }

        let resp = try await httpClient.send(URLRequest(url: url), maxBytes: 8 * 1024 * 1024)
        guard (200..<300).contains(resp.statusCode) else {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let games = response["games"] as? [[String: Any]]
        else { return [] }

        return games.compactMap { entry in
            guard let appID = entry["appid"] as? Int,
                  let name = entry["name"] as? String,
                  !name.isEmpty
            else { return nil }
            let minutes = (entry["playtime_forever"] as? Int) ?? 0
            return SteamOwnedGame(appID: appID, title: name, playtimeSeconds: max(0, minutes * 60))
        }
    }

    /// Lazily fetches single-app platform availability (`mac` vs `windows`) from Valve's first-party Store API
    /// (`https://store.steampowered.com/api/appdetails?appids=<appID>&filters=platforms`, zero API key required),
    /// with in-memory caching and gentle throttling so bulk requests never trigger Valve rate limits.
    public func fetchPlatformAvailability(appID: Int, minIntervalSeconds: TimeInterval = 0.35) async throws -> SteamPlatformSupport? {
        if let cached = platformCache[appID] {
            return cached
        }
        let elapsed = Date().timeIntervalSince(lastStoreQueryAt)
        if elapsed < minIntervalSeconds && minIntervalSeconds > 0 {
            try? await Task.sleep(for: .milliseconds(Int((minIntervalSeconds - elapsed) * 1000)))
        }
        lastStoreQueryAt = Date()

        guard let url = URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appID)&filters=platforms") else {
            return nil
        }
        let resp = try await httpClient.send(URLRequest(url: url), maxBytes: 256 * 1024)
        guard (200..<300).contains(resp.statusCode) else {
            throw ArtworkHTTPError.httpStatus(resp.statusCode, url)
        }
        guard let root = try? JSONSerialization.jsonObject(with: resp.data) as? [String: Any],
              let appObj = root["\(appID)"] as? [String: Any],
              (appObj["success"] as? Bool) == true,
              let data = appObj["data"] as? [String: Any],
              let platforms = data["platforms"] as? [String: Any]
        else { return nil }

        let support = SteamPlatformSupport(
            supportsMacOS: (platforms["mac"] as? Bool) ?? false,
            supportsWindows: (platforms["windows"] as? Bool) ?? false
        )
        platformCache[appID] = support
        return support
    }
}

/// Managed ARM64 `DepotDownloader` wrapper (`docs/ARCHITECTURE.md` §2):
/// - Uses `-os windows` / `-os macos`, `-remember-password`, and interactive `-qr` login (never passes passwords in argv!).
/// - Routes child-only `HOME` strictly inside app-private `0700` `SteamSession/` so .NET `IsolatedStorage` never pollutes `~`.
/// - Writes depots strictly into `~/Library/Application Support/Lar Games/Library/Steam/<appId>/<os>/` (`install_owner = lar`).
public struct DepotDownloaderInstaller: Sendable {
    public let depotDownloaderPath: String
    public let paths: LarGamesPaths

    public init(depotDownloaderPath: String, paths: LarGamesPaths = .defaultLocal()) {
        self.depotDownloaderPath = depotDownloaderPath
        self.paths = paths
    }

    public struct ProcessSpec: Sendable, Equatable {
        public let executableURL: URL
        public let arguments: [String]
        public let environment: [String: String]
        public let installDirectory: URL
        public let steamSessionDirectory: URL
    }

    /// Builds the isolated `DepotDownloader` command spec (pure & testable without launching network downloads).
    public func prepareProcessSpec(appID: Int, buildVariant: BuildVariant) throws -> ProcessSpec {
        let fm = FileManager.default
        let sessionDir = paths.steamSessionDirectory
        try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDir.path)

        let osFlag: String = (buildVariant == .windows) ? "windows" : "macos"
        let installDir = paths.managedLibraryDirectory
            .appendingPathComponent("Steam/\(appID)/\(osFlag)", isDirectory: true)
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)

        var env = ProcessInfo.processInfo.environment
        // Isolate .NET IsolatedStorage session credentials strictly inside app-private 0700 directory.
        env["HOME"] = sessionDir.path
        env["XDG_CONFIG_HOME"] = sessionDir.appendingPathComponent(".config").path
        env["XDG_DATA_HOME"] = sessionDir.appendingPathComponent(".local/share").path

        let args = [
            "-app", "\(appID)",
            "-os", osFlag,
            "-dir", installDir.path,
            "-remember-password",
            "-qr",
        ]

        return ProcessSpec(
            executableURL: URL(fileURLWithPath: depotDownloaderPath),
            arguments: args,
            environment: env,
            installDirectory: installDir,
            steamSessionDirectory: sessionDir
        )
    }

    /// Runs `DepotDownloader` in a child process streaming progress lines, supporting task cancellation.
    public func installDepot(
        appID: Int,
        gameID: String,
        title: String,
        buildVariant: BuildVariant,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        let spec = try prepareProcessSpec(appID: appID, buildVariant: buildVariant)
        guard FileManager.default.isExecutableFile(atPath: spec.executableURL.path) else {
            throw RunnerError.runtimeUnavailable("DepotDownloader binary not found at \(spec.executableURL.path).")
        }

        let proc = Process()
        proc.executableURL = spec.executableURL
        proc.arguments = spec.arguments
        proc.environment = spec.environment
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        let stateLock = NSLock()
        final class StreamBox: @unchecked Sendable {
            var resumed = false
            var utf8Buffer = Data()
        }
        let box = StreamBox()

        let emitCompleteLines: @Sendable (Data, Bool) -> Void = { chunk, flushAll in
            var linesToEmit: [String] = []
            stateLock.withLock {
                if !chunk.isEmpty {
                    box.utf8Buffer.append(chunk)
                }
                while let nlIdx = box.utf8Buffer.firstIndex(of: 0x0A) {
                    let lineData = box.utf8Buffer[box.utf8Buffer.startIndex..<nlIdx]
                    box.utf8Buffer.removeSubrange(box.utf8Buffer.startIndex...nlIdx)
                    let decoded = String(decoding: lineData, as: UTF8.self)
                        .replacingOccurrences(of: "\r", with: "")
                    linesToEmit.append(decoded)
                }
                if flushAll && !box.utf8Buffer.isEmpty {
                    let decoded = String(decoding: box.utf8Buffer, as: UTF8.self)
                        .replacingOccurrences(of: "\r", with: "")
                    box.utf8Buffer.removeAll()
                    linesToEmit.append(decoded)
                }
            }
            for line in linesToEmit {
                let summary = line.trimmingCharacters(in: .whitespacesAndNewlines)
                progress(InstallProgress(
                    fractionCompleted: nil,
                    message: summary.isEmpty ? "Installing Steam #\(appID)…" : summary,
                    terminalLine: line
                ))
            }
        }

        let exitStatus: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, any Error>) in
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        emitCompleteLines(Data(), true)
                        return
                    }
                    emitCompleteLines(data, false)
                }
                proc.terminationHandler = { finished in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    let tail = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                    emitCompleteLines(tail, true)
                    let shouldResume = stateLock.withLock {
                        let first = !box.resumed
                        box.resumed = true
                        return first
                    }
                    if shouldResume {
                        continuation.resume(returning: finished.terminationStatus)
                    }
                }
                do {
                    try proc.run()
                    progress(InstallProgress(fractionCompleted: nil, message: "Starting DepotDownloader for Steam #\(appID)…"))
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    let shouldResume = stateLock.withLock {
                        let first = !box.resumed
                        box.resumed = true
                        return first
                    }
                    if shouldResume {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            if proc.isRunning {
                proc.terminate()
            }
        }

        if Task.isCancelled {
            return .cancelled
        }
        guard exitStatus == 0 else {
            throw RunnerError.launchFailed("DepotDownloader exited with status \(exitStatus).")
        }

        let ranked = ExecutableResolver.rankedCandidates(
            in: spec.installDirectory.path,
            variant: buildVariant,
            gameTitle: title
        )
        let installation = GameInstallation(
            gameID: gameID,
            buildVariant: buildVariant,
            installOwner: .lar,
            installPath: spec.installDirectory.path,
            executablePath: ranked.count == 1 ? ranked[0] : nil,
            lastVerifiedAt: Date()
        )
        return .installed(installation)
    }
}

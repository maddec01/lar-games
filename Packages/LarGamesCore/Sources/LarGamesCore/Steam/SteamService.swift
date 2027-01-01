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
        try Task.checkCancellation()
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
            var cancelled = false
            var started = false
            var utf8Buffer = Data()
        }
        let box = StreamBox()

        try Task.checkCancellation()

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
                let cleaned = DepotQRParser.strippingANSI(line)
                let summary = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayMessage: String
                if DepotQRParser.isQRLine(cleaned) {
                    displayMessage = "Waiting for Steam Mobile App QR confirmation…"
                } else if summary.isEmpty {
                    displayMessage = "Installing Steam #\(appID)…"
                } else {
                    displayMessage = summary
                }
                progress(InstallProgress(
                    fractionCompleted: nil,
                    message: displayMessage,
                    terminalLine: cleaned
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

                // Atomically check cancellation before spawning so a pre-cancelled task NEVER runs DepotDownloader!
                let shouldSpawn: Bool = stateLock.withLock {
                    if box.cancelled || Task.isCancelled {
                        box.cancelled = true
                        box.resumed = true
                        return false
                    }
                    box.started = true
                    return true
                }
                guard shouldSpawn else {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: -1)
                    return
                }

                do {
                    try proc.run()
                    // Re-check if `onCancel` raced with `proc.run()`.
                    let cancelledDuringRun = stateLock.withLock { box.cancelled }
                    if cancelledDuringRun && proc.isRunning {
                        proc.terminate()
                    } else {
                        progress(InstallProgress(fractionCompleted: nil, message: "Starting DepotDownloader for Steam #\(appID)…"))
                    }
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
            let shouldTerminate = stateLock.withLock { () -> Bool in
                box.cancelled = true
                return box.started
            }
            if shouldTerminate && proc.isRunning {
                proc.terminate()
            }
        }

        if Task.isCancelled || stateLock.withLock({ box.cancelled }) {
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

/// Parses Unicode block QR codes emitted by `DepotDownloader -qr` into a clean 2D boolean module matrix
/// (`true` = dark module, `false` = light module) so the macOS UI can render a crisp, dark-on-white
/// scannable QR image regardless of QR version (21×21, 25×25, 29×29, 33×33, 37×37) or Dark/Light appearance.
public enum DepotQRParser: Sendable {
    public struct QRMatrix: Sendable, Equatable {
        public let width: Int
        public let height: Int
        /// Row-major `modules[row][col]` where `true` means dark (black) module.
        public let modules: [[Bool]]

        public init(modules: [[Bool]]) {
            self.modules = modules
            self.height = modules.count
            self.width = modules.first?.count ?? 0
        }
    }

    private static let qrGlyphs: Set<Character> = ["█", "▀", "▄", " "]

    /// Strips ANSI CSI escape sequences (e.g. terminal color/cursor resets) before QR detection or display.
    public static func strippingANSI(_ line: String) -> String {
        guard line.contains("\u{1B}") else { return line }
        var result = ""
        result.reserveCapacity(line.count)
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "\u{1B}" {
                let next = line.index(after: i)
                if next < line.endIndex && line[next] == "[" {
                    var j = line.index(after: next)
                    while j < line.endIndex {
                        let scalar = line[j].unicodeScalars.first?.value ?? 0
                        j = line.index(after: j)
                        if scalar >= 0x40 && scalar <= 0x7E {
                            break
                        }
                    }
                    i = j
                    continue
                }
            }
            result.append(line[i])
            i = line.index(after: i)
        }
        return result
    }

    /// Returns true if a terminal output line consists strictly of QR block glyphs + spaces (with >= 1 block glyph).
    public static func isQRLine(_ line: String) -> Bool {
        let cleaned = strippingANSI(line)
        guard cleaned.count >= 15 else { return false }
        var hasBlock = false
        for ch in cleaned {
            guard qrGlyphs.contains(ch) else { return false }
            if ch != " " { hasBlock = true }
        }
        return hasBlock
    }

    /// Returns true while a QR code has been emitted AND no post-authentication download/progress line
    /// has arrived after the most recent QR block.
    public static func isAwaitingQRSignIn(lines: [String]) -> Bool {
        guard extractQRMatrix(from: lines) != nil else { return false }
        guard let lastQRIndex = lines.lastIndex(where: { isQRLine($0) }) else { return false }
        let trailing = lines.suffix(from: lines.index(after: lastQRIndex))
        let postAuthMarkers = [
            "logged in", "got depot", "downloading", "processing depot",
            "pre-allocating", "validating", "total downloaded", "% "
        ]
        for raw in trailing {
            let lower = strippingANSI(raw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !lower.isEmpty else { continue }
            if postAuthMarkers.contains(where: { lower.contains($0) }) {
                return false
            }
        }
        return true
    }

    /// Extracts the most recent QR block from `lines` (handling both full-block 2-char-wide `██`/`  `
    /// and compact half-block `▀`/`▄`/`█`/` ` encodings, with auto-inversion when white-on-black).
    public static func extractQRMatrix(from lines: [String]) -> QRMatrix? {
        // Collect contiguous runs of lines composed strictly of QR block glyphs + spaces (with at least 1 block glyph).
        var blocks: [[String]] = []
        var current: [String] = []

        for rawLine in lines {
            let line = strippingANSI(rawLine)
            if isQRLine(line) {
                current.append(line)
            } else if !current.isEmpty {
                blocks.append(current)
                current = []
            }
        }
        if !current.isEmpty {
            blocks.append(current)
        }

        guard let rawBlock = blocks.last(where: { $0.count >= 10 }) else {
            return nil
        }

        let usesHalfBlocks = rawBlock.contains { $0.contains("▀") || $0.contains("▄") }
        let maxLen = rawBlock.map(\.count).max() ?? 0
        guard maxLen >= 15 else { return nil }

        // Pad all lines to uniform width.
        let padded = rawBlock.map { line -> [Character] in
            let chars = Array(line)
            if chars.count < maxLen {
                return chars + Array(repeating: " ", count: maxLen - chars.count)
            }
            return chars
        }

        var rows: [[Bool]] = []
        if usesHalfBlocks {
            // Each character encodes 2 vertical modules: top (`█` or `▀`) and bottom (`█` or `▄`).
            for charRow in padded {
                var topRow: [Bool] = []
                var bottomRow: [Bool] = []
                topRow.reserveCapacity(maxLen)
                bottomRow.reserveCapacity(maxLen)
                for ch in charRow {
                    topRow.append(ch == "█" || ch == "▀")
                    bottomRow.append(ch == "█" || ch == "▄")
                }
                rows.append(topRow)
                rows.append(bottomRow)
            }
        } else {
            // Full-block format: detect 2-char horizontal scaling (`██` / `  `) typical of terminal QR printers.
            let isDoubledHorizontally: Bool = {
                guard maxLen % 2 == 0 else { return false }
                for charRow in padded {
                    for i in stride(from: 0, to: maxLen, by: 2) {
                        if charRow[i] != charRow[i + 1] { return false }
                    }
                }
                return true
            }()
            let step = isDoubledHorizontally ? 2 : 1
            for charRow in padded {
                var row: [Bool] = []
                for i in stride(from: 0, to: maxLen, by: step) {
                    row.append(charRow[i] == "█")
                }
                rows.append(row)
            }
        }

        guard let firstRow = rows.first, !firstRow.isEmpty else { return nil }

        // Auto-detect polarity: a QR quiet zone border is light (`false`), whereas `DepotDownloader` on dark
        // terminals often prints light quiet zone using `█` (`true`) so dark modules are spaces (`false`).
        // A normal QR code with zero quiet zone has white separator gaps on top/left/right (~65-72% dark),
        // whereas an inverted QR code with a quiet zone has >= 95% `true` along all of top, left, and right edges!
        let h = rows.count
        let w = firstRow.count
        let topTrue = rows[0].filter { $0 }.count
        let leftTrue = rows.filter { $0[0] }.count
        let rightTrue = rows.filter { $0[w - 1] }.count
        if Double(topTrue) / Double(w) >= 0.95
            && Double(leftTrue) / Double(h) >= 0.95
            && Double(rightTrue) / Double(h) >= 0.95 {
            rows = rows.map { $0.map { !$0 } }
        }

        // Trim any empty outer quiet-zone rows/columns so the renderer applies a clean uniform quiet zone.
        var minY = h
        var maxY = -1
        var minX = w
        var maxX = -1
        for y in 0..<h {
            for x in 0..<w where rows[y][x] {
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                if x < minX { minX = x }
                if x > maxX { maxX = x }
            }
        }
        guard minY <= maxY, minX <= maxX else { return nil }
        let cropped = (minY...maxY).map { y in Array(rows[y][minX...maxX]) }
        let cw = cropped[0].count
        let ch = cropped.count
        guard cw >= 15, ch >= 15 else { return nil }
        return QRMatrix(modules: cropped)
    }
}

import Darwin
import Foundation

/// AppKit bridge protocol so `LarGamesCore` stays pure Foundation/Darwin while the macOS app wires
/// real `NSWorkspace` notifications (`didLaunchApplication`, `didTerminateApplication`, `willSleep`, `didWake`)
/// with strictly ZERO idle polling!
public protocol WorkspaceSessionBridge: Sendable {
    func openURL(_ url: URL) async -> Bool
    func openApplication(bundleURL: URL, arguments: [String], environment: [String: String]) async throws -> Int32?
    func runningApplicationPID(bundleIdentifier: String) async -> Int32?
    func installObservers(
        onAppLaunched: @escaping @Sendable (_ bundleID: String?, _ pid: Int32) -> Void,
        onAppTerminated: @escaping @Sendable (_ bundleID: String?, _ pid: Int32) -> Void,
        onSystemWillSleep: @escaping @Sendable () -> Void,
        onSystemDidWake: @escaping @Sendable () -> Void
    ) async
}

/// No-op headless workspace bridge used in pure Core unit tests.
public struct HeadlessWorkspaceBridge: WorkspaceSessionBridge, Sendable {
    public init() {}
    public func openURL(_ url: URL) async -> Bool { true }
    public func openApplication(bundleURL: URL, arguments: [String], environment: [String: String]) async throws -> Int32? { nil }
    public func runningApplicationPID(bundleIdentifier: String) async -> Int32? { nil }
    public func installObservers(
        onAppLaunched: @escaping @Sendable (_ bundleID: String?, _ pid: Int32) -> Void,
        onAppTerminated: @escaping @Sendable (_ bundleID: String?, _ pid: Int32) -> Void,
        onSystemWillSleep: @escaping @Sendable () -> Void,
        onSystemDidWake: @escaping @Sendable () -> Void
    ) async {}
}

/// Live UI-facing state for an active or launching game session.
public struct ActiveSessionState: Sendable, Equatable, Identifiable {
    public var id: String { sessionID }
    public let sessionID: String
    public let gameID: String
    public let runnerID: RunnerID
    public let status: PlaySessionStatus
    public let launchStrategy: LaunchStrategyKind
    public let startedAt: Date
    public let pid: Int32?
    public let uiDismissedLaunchBanner: Bool

    public init(
        sessionID: String,
        gameID: String,
        runnerID: RunnerID,
        status: PlaySessionStatus,
        launchStrategy: LaunchStrategyKind,
        startedAt: Date,
        pid: Int32?,
        uiDismissedLaunchBanner: Bool = false
    ) {
        self.sessionID = sessionID
        self.gameID = gameID
        self.runnerID = runnerID
        self.status = status
        self.launchStrategy = launchStrategy
        self.startedAt = startedAt
        self.pid = pid
        self.uiDismissedLaunchBanner = uiDismissedLaunchBanner
    }
}

/// Darwin `proc_pidinfo` helpers for PID start-time verification (defeating PID reuse) and live process checks.
public enum DarwinProcessInspector: Sendable {
    /// Returns the kernel process start timestamp (Unix seconds) via `PROC_PIDTBSDINFO`, or `nil` if the PID is dead.
    public static func processStartTime(pid: Int32) -> Double? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard res == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000.0
    }

    /// Returns `true` only if `pid` is alive AND its kernel start time matches `expectedStartTime` within 1.5s.
    public static func isSameLiveProcess(pid: Int32, expectedStartTime: Double?) -> Bool {
        guard let actualStart = processStartTime(pid: pid) else { return false }
        if let expectedStartTime {
            return abs(actualStart - expectedStartTime) <= 1.5
        }
        return true
    }
    /// Searches live OS processes for a session-unique argv marker (e.g. `RunTmp/<sessionId>`),
    /// returning a unique matching PID only when `processStartTime >= notBefore - 2.0`.
    public static func findUniqueProcessByArgvMarker(_ marker: String, notBefore: Date) -> Int32? {
        guard !marker.isEmpty else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,args="]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return nil }

        let minStart = notBefore.timeIntervalSince1970 - 2.0
        var matches: [Int32] = []
        let myPID = ProcessInfo.processInfo.processIdentifier
        for rawLine in output.split(separator: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard let spaceIdx = trimmed.firstIndex(where: \.isWhitespace),
                  let pid = Int32(trimmed[..<spaceIdx]),
                  pid > 0, pid != myPID
            else { continue }
            let argsPart = trimmed[spaceIdx...]
            guard argsPart.contains(marker) else { continue }
            if let start = processStartTime(pid: pid), start >= minStart {
                matches.append(pid)
            }
        }
        return matches.count == 1 ? matches[0] : nil
    }
}

/// Zero-polling, kernel event-driven game session launcher, playtime tracker, restart reattacher,
/// and duplicate-launch / save-container lock manager (`docs/ARCHITECTURE.md` §5).
public actor ProcessSessionMonitor {
    private let repository: LibraryRepository
    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let workspace: any WorkspaceSessionBridge
    private let nowProvider: @Sendable () -> Date
    private let onSessionChange: (@Sendable () -> Void)?

    private struct TrackedSession {
        var record: PlaySessionRecord
        var process: Process?
        var exitSource: (any DispatchSourceProcess)?
        var ephemeralDir: URL?
        var wineserverPath: String?
        var uiDismissedLaunchBanner: Bool = false
        var sleepStartedAt: Date?
    }

    private var activeSessions: [String: TrackedSession] = [:] // keyed by sessionID
    private var gameLocks: [String: String] = [:] // gameID -> sessionID
    private var saveContainerLocks: [String: Set<String>] = [:] // canonicalSaveRoot -> set of sessionIDs
    private var observersInstalled = false

    public init(
        repository: LibraryRepository,
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        workspace: any WorkspaceSessionBridge = HeadlessWorkspaceBridge(),
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        onSessionChange: (@Sendable () -> Void)? = nil
    ) {
        self.repository = repository
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.workspace = workspace
        self.nowProvider = nowProvider
        self.onSessionChange = onSessionChange
    }

    /// Installs event-driven `NSWorkspace` observers (app launch/terminate + system sleep/wake)
    /// and reconciles all unfinished `launching` / `running` sessions from SQLite BEFORE admitting launches.
    public func startupReconcile() async {
        if !observersInstalled {
            observersInstalled = true
            await workspace.installObservers(
                onAppLaunched: { [weak self] bundleID, pid in
                    Task { await self?.handleWorkspaceAppLaunched(bundleID: bundleID, pid: pid) }
                },
                onAppTerminated: { [weak self] bundleID, pid in
                    Task { await self?.handleWorkspaceAppTerminated(bundleID: bundleID, pid: pid) }
                },
                onSystemWillSleep: { [weak self] in
                    Task { await self?.handleSystemWillSleep() }
                },
                onSystemDidWake: { [weak self] in
                    Task { await self?.handleSystemDidWake() }
                }
            )
        }

        guard let unfinished = try? await repository.fetchUnfinishedPlaySessions() else { return }
        var aliveSessionIDs: Set<String> = []

        for session in unfinished {
            switch session.launchStrategy {
            case .childProcess, .winePrefix:
                let matchedPID: Int32?
                if let pid = session.trackedPID,
                   DarwinProcessInspector.isSameLiveProcess(pid: pid, expectedStartTime: session.trackedPIDStartTime) {
                    matchedPID = pid
                } else if session.trackedPID == nil,
                          let dir = ephemeralDirIfExists(sessionID: session.id),
                          let markerPID = DarwinProcessInspector.findUniqueProcessByArgvMarker(dir.path, notBefore: session.startedAt) {
                    // Crash-before-PID-persist recovery using durable session-unique ephemeral path marker.
                    matchedPID = markerPID
                } else {
                    matchedPID = nil
                }

                if let pid = matchedPID {
                    aliveSessionIDs.insert(session.id)
                    var updated = session
                    updated.status = .running
                    updated.trackedPID = pid
                    updated.trackedPIDStartTime = updated.trackedPIDStartTime ?? DarwinProcessInspector.processStartTime(pid: pid)
                    try? await repository.updatePlaySessionProcess(
                        sessionID: updated.id,
                        status: .running,
                        pid: pid,
                        pidStartTime: updated.trackedPIDStartTime,
                        now: nowProvider()
                    )
                    let tracked = TrackedSession(
                        record: updated,
                        process: nil,
                        exitSource: nil,
                        ephemeralDir: ephemeralDirIfExists(sessionID: session.id)
                    )
                    activeSessions[session.id] = tracked
                    acquireLocks(for: updated)
                    if let pinned = updated.pinnedRuntimePath {
                        await runtimeManager.pinRuntimePath(pinned)
                    }
                    attachExitDispatchSource(sessionID: session.id, pid: pid)
                } else {
                    // Confirmed dead direct child launch -> finalize as interrupted and clean ephemeral RunTmp.
                    await finalizeDeadSessionOnStartup(session)
                }

            case .appBundle, .steamHandoff:
                if let bundleID = session.trackedBundleID,
                   let pid = await workspace.runningApplicationPID(bundleIdentifier: bundleID) {
                    aliveSessionIDs.insert(session.id)
                    var updated = session
                    updated.status = .running
                    updated.trackedPID = pid
                    updated.trackedPIDStartTime = DarwinProcessInspector.processStartTime(pid: pid)
                    try? await repository.updatePlaySessionProcess(
                        sessionID: updated.id,
                        status: .running,
                        pid: pid,
                        pidStartTime: updated.trackedPIDStartTime
                    )
                    activeSessions[updated.id] = TrackedSession(record: updated)
                    acquireLocks(for: updated)
                } else if session.launchStrategy == .steamHandoff && session.status == .launching {
                    // Ambiguous steam:// handoff after restart (cold Steam start may still launch game):
                    // keep save-protection locks until app launches+exits OR user explicitly confirms cancel!
                    aliveSessionIDs.insert(session.id)
                    activeSessions[session.id] = TrackedSession(record: session, uiDismissedLaunchBanner: true)
                    acquireLocks(for: session)
                } else {
                    await finalizeDeadSessionOnStartup(session)
                }
            }
        }

        // Sweep any orphaned `RunTmp/<sessionId>` directories belonging to dead sessions.
        sweepOrphanedEphemeralDirs(keeping: aliveSessionIDs)
        onSessionChange?()
    }

    /// Queries currently active/launching sessions for UI status indicators.
    public func currentActiveSessions() -> [ActiveSessionState] {
        activeSessions.values
            .map { tracked in
                ActiveSessionState(
                    sessionID: tracked.record.id,
                    gameID: tracked.record.gameID,
                    runnerID: tracked.record.runnerID,
                    status: tracked.record.status,
                    launchStrategy: tracked.record.launchStrategy,
                    startedAt: tracked.record.startedAt,
                    pid: tracked.record.trackedPID,
                    uiDismissedLaunchBanner: tracked.uiDismissedLaunchBanner
                )
            }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func isGameLocked(_ gameID: String) -> Bool {
        gameLocks[gameID] != nil
    }

    public func isSaveContainerLocked(_ path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return !(saveContainerLocks[normalized]?.isEmpty ?? true)
    }

    /// Executes a `LaunchPlan` with pre-dispatch SQLite persistence, duplicate-launch & shared-container locking,
    /// managed runtime pinning, and zero-polling kernel/NSWorkspace exit monitoring.
    @discardableResult
    public func launch(plan: LaunchPlan) async throws -> ActiveSessionState {
        if gameLocks[plan.gameID] != nil {
            throw RunnerError.gameAlreadyRunning(gameID: plan.gameID)
        }
        for root in plan.protectedSaveRoots {
            let norm = URL(fileURLWithPath: root).standardizedFileURL.path
            if !(saveContainerLocks[norm]?.isEmpty ?? true) {
                throw RunnerError.saveContainerLocked(path: norm)
            }
        }

        // 1. Persist pre-dispatch intent (`status = launching`) BEFORE spawning any process or URL!
        let now = nowProvider()
        let record = PlaySessionRecord(
            id: plan.sessionID,
            gameID: plan.gameID,
            installationID: plan.installationID,
            runnerID: plan.runnerID,
            startedAt: now,
            status: .launching,
            launchStrategy: plan.completionStrategy.strategyKind,
            trackedBundleID: plan.trackedBundleID,
            trackedExecutablePath: plan.trackedExecutablePath,
            trackedWinePrefix: plan.winePrefixPath,
            pinnedRuntimePath: plan.pinnedRuntimePath,
            protectedSaveRoots: plan.protectedSaveRoots,
            updatedAt: now
        )
        try await repository.insertPlaySession(record)

        let wineserverPath: String?
        if case let .winePrefix(wsPath, _) = plan.completionStrategy {
            wineserverPath = wsPath
        } else {
            wineserverPath = nil
        }

        // Acquire in-memory locks & runtime pin immediately before dispatch.
        activeSessions[plan.sessionID] = TrackedSession(
            record: record,
            ephemeralDir: plan.ephemeralSessionDirectory,
            wineserverPath: wineserverPath
        )
        acquireLocks(for: record)
        if let pinned = plan.pinnedRuntimePath {
            await runtimeManager.pinRuntimePath(pinned)
        }
        onSessionChange?()

        do {
            switch plan.action {
            case let .spawnProcess(executableURL, arguments, workingDirectory, environment):
                let proc = Process()
                proc.executableURL = executableURL
                proc.arguments = arguments
                proc.currentDirectoryURL = workingDirectory
                proc.environment = environment
                // Redirect stdout/stderr to null device so child processes never block on unread pipes.
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try proc.run()

                let pid = proc.processIdentifier
                let startTime = DarwinProcessInspector.processStartTime(pid: pid)
                activeSessions[plan.sessionID]?.process = proc
                activeSessions[plan.sessionID]?.record.status = .running
                activeSessions[plan.sessionID]?.record.trackedPID = pid
                activeSessions[plan.sessionID]?.record.trackedPIDStartTime = startTime

                try? await repository.updatePlaySessionProcess(
                    sessionID: plan.sessionID,
                    status: .running,
                    pid: pid,
                    pidStartTime: startTime
                )

                if case let .winePrefix(wineserverPath, prefixPath) = plan.completionStrategy {
                    attachWinePrefixCompletion(
                        sessionID: plan.sessionID,
                        wineProcess: proc,
                        wineserverPath: wineserverPath,
                        prefixPath: prefixPath
                    )
                } else {
                    attachProcessCompletion(sessionID: plan.sessionID, process: proc)
                }

            case let .openURL(url):
                let opened = await workspace.openURL(url)
                guard opened else {
                    throw RunnerError.launchFailed("macOS could not open \(url.absoluteString).")
                }
                // Wait event-driven for `NSWorkspace.didLaunchApplicationNotification` matching `trackedBundleID`.

            case let .openApplication(bundleURL, arguments, environment):
                let pid = try await workspace.openApplication(bundleURL: bundleURL, arguments: arguments, environment: environment)
                if let pid {
                    let startTime = DarwinProcessInspector.processStartTime(pid: pid)
                    activeSessions[plan.sessionID]?.record.status = .running
                    activeSessions[plan.sessionID]?.record.trackedPID = pid
                    activeSessions[plan.sessionID]?.record.trackedPIDStartTime = startTime
                    try? await repository.updatePlaySessionProcess(
                        sessionID: plan.sessionID,
                        status: .running,
                        pid: pid,
                        pidStartTime: startTime
                    )
                    attachExitDispatchSource(sessionID: plan.sessionID, pid: pid)
                }
            }
        } catch {
            // Roll back locks, runtime pin, ephemeral dir, and finalize session as interrupted on dispatch failure!
            await finishSession(sessionID: plan.sessionID, exitCode: -1, status: .interrupted)
            throw error
        }

        onSessionChange?()
        guard let current = currentActiveSessions().first(where: { $0.sessionID == plan.sessionID }) else {
            return ActiveSessionState(
                sessionID: plan.sessionID,
                gameID: plan.gameID,
                runnerID: plan.runnerID,
                status: .running,
                launchStrategy: plan.completionStrategy.strategyKind,
                startedAt: now,
                pid: nil
            )
        }
        return current
    }

    /// Terminates a directly spawned child process (or Wine prefix via `wineserver -k`), cleanly finalizing the session.
    public func stopSession(gameID: String) async {
        guard let sessionID = gameLocks[gameID], let tracked = activeSessions[sessionID] else { return }
        if tracked.record.launchStrategy == .winePrefix,
           let wsPath = tracked.wineserverPath,
           let prefixPath = tracked.record.trackedWinePrefix,
           FileManager.default.isExecutableFile(atPath: wsPath) {
            let killProc = Process()
            killProc.executableURL = URL(fileURLWithPath: wsPath)
            killProc.arguments = ["-k"]
            var env = ProcessInfo.processInfo.environment
            env["WINEPREFIX"] = prefixPath
            killProc.environment = env
            killProc.standardOutput = FileHandle.nullDevice
            killProc.standardError = FileHandle.nullDevice
            try? killProc.run()
        }
        if let proc = tracked.process, proc.isRunning {
            proc.terminate()
            return
        }
        if let pid = tracked.record.trackedPID, pid > 0,
           DarwinProcessInspector.isSameLiveProcess(pid: pid, expectedStartTime: tracked.record.trackedPIDStartTime) {
            _ = Darwin.kill(pid, SIGTERM)
        } else {
            await finishSession(sessionID: sessionID, exitCode: nil, status: .interrupted)
        }
    }

    /// Dismisses the UI "Launching…" state for a `steam://` handoff WITHOUT prematurely releasing save locks
    /// unless `confirmAbortedByUser` is true (`docs/ARCHITECTURE.md` §5).
    public func cancelLaunchingUI(gameID: String, confirmAbortedByUser: Bool = false) async {
        guard let sessionID = gameLocks[gameID], var tracked = activeSessions[sessionID] else { return }
        if confirmAbortedByUser && tracked.record.status == .launching {
            await finishSession(sessionID: sessionID, exitCode: nil, status: .interrupted)
            return
        }
        tracked.uiDismissedLaunchBanner = true
        activeSessions[sessionID] = tracked
        onSessionChange?()
    }

    // MARK: - Event-Driven Completion Handlers (Zero Polling!)

    private func attachProcessCompletion(sessionID: String, process: Process) {
        let pid = process.processIdentifier
        process.terminationHandler = { [weak self] finished in
            let code = Int(finished.terminationStatus)
            Task {
                await self?.finishSession(sessionID: sessionID, exitCode: code, status: .completed)
            }
        }
        // Handle ultra-fast exit before terminationHandler registered.
        if !process.isRunning {
            let code = Int(process.terminationStatus)
            Task { await finishSession(sessionID: sessionID, exitCode: code, status: .completed) }
        } else {
            _ = pid
        }
    }

    /// Monitors the spawned `wine` process AND confirms `wineserver` startup before awaiting `wineserver -w`,
    /// accurately tracking games whose bootstrapper/launcher exits before the actual Windows game closes.
    private func attachWinePrefixCompletion(
        sessionID: String,
        wineProcess: Process,
        wineserverPath: String,
        prefixPath: String
    ) {
        let waitOnWineServer: @Sendable (Int) -> Void = { [weak self] initialExitCode in
            Task.detached(priority: .utility) { [weak self] in
                // After the initial wine process exits, run `wineserver -w` to wait (event-driven, zero polling)
                // for any remaining Windows child processes inside this isolated WINEPREFIX to exit.
                if FileManager.default.isExecutableFile(atPath: wineserverPath) {
                    let waitProc = Process()
                    waitProc.executableURL = URL(fileURLWithPath: wineserverPath)
                    waitProc.arguments = ["-w"]
                    var env = ProcessInfo.processInfo.environment
                    env["WINEPREFIX"] = prefixPath
                    waitProc.environment = env
                    waitProc.standardOutput = FileHandle.nullDevice
                    waitProc.standardError = FileHandle.nullDevice
                    if (try? waitProc.run()) != nil {
                        waitProc.waitUntilExit()
                    }
                }
                await self?.finishSession(sessionID: sessionID, exitCode: initialExitCode, status: .completed)
            }
        }
        wineProcess.terminationHandler = { finished in
            waitOnWineServer(Int(finished.terminationStatus))
        }
        if !wineProcess.isRunning {
            waitOnWineServer(Int(wineProcess.terminationStatus))
        }
    }

    private func attachExitDispatchSource(sessionID: String, pid: Int32) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            source.cancel()
            Task {
                await self?.finishSession(sessionID: sessionID, exitCode: nil, status: .completed)
            }
        }
        activeSessions[sessionID]?.exitSource = source
        source.resume()

        // Guard race where PID exited just before `resume()`.
        if DarwinProcessInspector.processStartTime(pid: pid) == nil {
            source.cancel()
            Task { await finishSession(sessionID: sessionID, exitCode: nil, status: .completed) }
        }
    }

    private func handleWorkspaceAppLaunched(bundleID: String?, pid: Int32) async {
        guard let bundleID, !bundleID.isEmpty else { return }
        for (sessionID, var tracked) in activeSessions {
            guard (tracked.record.launchStrategy == .steamHandoff || tracked.record.launchStrategy == .appBundle),
                  tracked.record.trackedBundleID == bundleID,
                  tracked.record.status == .launching
            else { continue }

            let startTime = DarwinProcessInspector.processStartTime(pid: pid)
            tracked.record.status = .running
            tracked.record.trackedPID = pid
            tracked.record.trackedPIDStartTime = startTime
            tracked.uiDismissedLaunchBanner = false
            activeSessions[sessionID] = tracked

            try? await repository.updatePlaySessionProcess(
                sessionID: sessionID,
                status: .running,
                pid: pid,
                pidStartTime: startTime
            )
            onSessionChange?()
        }
    }

    private func handleWorkspaceAppTerminated(bundleID: String?, pid: Int32) async {
        for (sessionID, tracked) in activeSessions {
            let matchesPID = (tracked.record.trackedPID == pid && pid > 0)
            let matchesBundle = (bundleID != nil && tracked.record.trackedBundleID == bundleID &&
                (tracked.record.launchStrategy == .appBundle || tracked.record.launchStrategy == .steamHandoff))
            if matchesPID || matchesBundle {
                await finishSession(sessionID: sessionID, exitCode: 0, status: .completed)
            }
        }
    }

    private func handleSystemWillSleep() {
        let now = nowProvider()
        for id in activeSessions.keys {
            if activeSessions[id]?.sleepStartedAt == nil {
                activeSessions[id]?.sleepStartedAt = now
            }
        }
    }

    private func handleSystemDidWake() {
        let now = nowProvider()
        for id in activeSessions.keys {
            if let sleepStart = activeSessions[id]?.sleepStartedAt {
                let delta = max(0, Int(now.timeIntervalSince(sleepStart)))
                activeSessions[id]?.record.sleepExcludedSeconds += delta
                activeSessions[id]?.sleepStartedAt = nil
            }
        }
    }

    private func finishSession(sessionID: String, exitCode: Int?, status: PlaySessionStatus) async {
        guard let tracked = activeSessions.removeValue(forKey: sessionID) else { return }
        tracked.exitSource?.cancel()
        releaseLocks(for: tracked.record)

        if let pinned = tracked.record.pinnedRuntimePath {
            await runtimeManager.unpinRuntimePath(pinned)
        }

        // Recursively delete ephemeral `RunTmp/<sessionId>/` directory (including RetroArch configs & tokens).
        if let dir = tracked.ephemeralDir ?? ephemeralDirIfExists(sessionID: sessionID) {
            try? FileManager.default.removeItem(at: dir)
        }

        let endedAt = nowProvider()
        var sleepExcluded = tracked.record.sleepExcludedSeconds
        if let sleepStart = tracked.sleepStartedAt {
            sleepExcluded += max(0, Int(endedAt.timeIntervalSince(sleepStart)))
        }
        let elapsed = max(0, Int(endedAt.timeIntervalSince(tracked.record.startedAt)))
        let duration = max(0, elapsed - sleepExcluded)

        try? await repository.finalizePlaySession(
            sessionID: sessionID,
            status: status,
            endedAt: endedAt,
            sleepExcludedSeconds: sleepExcluded,
            durationSeconds: duration,
            exitCode: exitCode,
            now: endedAt
        )
        onSessionChange?()
    }

    private func finalizeDeadSessionOnStartup(_ session: PlaySessionRecord) async {
        if let dir = ephemeralDirIfExists(sessionID: session.id) {
            try? FileManager.default.removeItem(at: dir)
        }
        let endedAt = nowProvider()
        let duration = max(0, Int(endedAt.timeIntervalSince(session.startedAt)) - session.sleepExcludedSeconds)
        try? await repository.finalizePlaySession(
            sessionID: session.id,
            status: .interrupted,
            endedAt: endedAt,
            sleepExcludedSeconds: session.sleepExcludedSeconds,
            durationSeconds: duration,
            exitCode: nil,
            now: endedAt
        )
    }

    private func acquireLocks(for record: PlaySessionRecord) {
        gameLocks[record.gameID] = record.id
        for root in record.protectedSaveRoots {
            let norm = URL(fileURLWithPath: root).standardizedFileURL.path
            saveContainerLocks[norm, default: []].insert(record.id)
        }
    }

    private func releaseLocks(for record: PlaySessionRecord) {
        if gameLocks[record.gameID] == record.id {
            gameLocks.removeValue(forKey: record.gameID)
        }
        for root in record.protectedSaveRoots {
            let norm = URL(fileURLWithPath: root).standardizedFileURL.path
            saveContainerLocks[norm]?.remove(record.id)
            if saveContainerLocks[norm]?.isEmpty == true {
                saveContainerLocks.removeValue(forKey: norm)
            }
        }
    }

    private func ephemeralDirIfExists(sessionID: String) -> URL? {
        let dir = paths.ephemeralRunDirectory.appendingPathComponent(sessionID, isDirectory: true)
        return FileManager.default.fileExists(atPath: dir.path) ? dir : nil
    }

    private func sweepOrphanedEphemeralDirs(keeping aliveSessionIDs: Set<String>) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.ephemeralRunDirectory.path),
              let entries = try? fm.contentsOfDirectory(at: paths.ephemeralRunDirectory, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries where !aliveSessionIDs.contains(entry.lastPathComponent) {
            try? fm.removeItem(at: entry)
        }
    }
}

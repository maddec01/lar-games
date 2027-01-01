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
        onSystemWillSleep: @escaping @Sendable (_ at: Date) -> Void,
        onSystemDidWake: @escaping @Sendable (_ at: Date) -> Void
    ) async
    func installVolumeMountObserver(onVolumeMounted: @escaping @Sendable () -> Void) async
}

public extension WorkspaceSessionBridge {
    func installVolumeMountObserver(onVolumeMounted: @escaping @Sendable () -> Void) async {}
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
        onSystemWillSleep: @escaping @Sendable (_ at: Date) -> Void,
        onSystemDidWake: @escaping @Sendable (_ at: Date) -> Void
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

/// Darwin `proc_pidinfo` and POSIX `F_GETLK` helpers for PID start-time verification (defeating PID reuse),
/// live Wine prefix `wineserver` detection, and crash-before-PID recovery.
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

    /// Returns the kernel executable path for a live PID via `proc_pidpath`, or `nil` if dead/inaccessible.
    public static func processExecutablePath(pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Returns `true` when `launchedPath` is the tracked executable or another binary inside the same
    /// Steam game install directory (for games whose Steam launch spawns a launcher before the game binary).
    public static func matchesTrackedExecutablePath(launchedPath: String, trackedPath: String) -> Bool {
        let canonicalLaunched = URL(fileURLWithPath: launchedPath).resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalTracked = URL(fileURLWithPath: trackedPath).resolvingSymlinksInPath().standardizedFileURL.path
        if canonicalLaunched == canonicalTracked || canonicalLaunched.hasPrefix(canonicalTracked + "/") {
            return true
        }
        let parentDir = URL(fileURLWithPath: canonicalTracked).deletingLastPathComponent().path
        if parentDir.contains("/steamapps/common/") && canonicalLaunched.hasPrefix(parentDir + "/") {
            return true
        }
        return false
    }

    /// Scans live processes via `proc_listallpids` + `proc_pidpath` for a process matching `trackedExecutablePath`
    /// (excluding `excludingPID`), returning a live PID started at or after `notBefore - 2.0`.
    public static func findLiveProcess(
        matchingTrackedExecutablePath trackedPath: String,
        excludingPID: Int32? = nil,
        notBefore: Date? = nil
    ) -> Int32? {
        guard !trackedPath.isEmpty else { return nil }
        let pids = enumerateAllLivePIDs()
        guard !pids.isEmpty else { return nil }

        let currentPID = getpid()
        for pid in pids {
            guard pid > 1, pid != currentPID, pid != excludingPID else { continue }
            guard let execPath = processExecutablePath(pid: pid),
                  matchesTrackedExecutablePath(launchedPath: execPath, trackedPath: trackedPath)
            else { continue }
            if let notBefore,
               let start = processStartTime(pid: pid),
               start < notBefore.timeIntervalSince1970 - 2.0 {
                continue
            }
            return pid
        }
        return nil
    }

    /// Enumerates all live PIDs on macOS using `proc_listallpids`.
    /// Note: `proc_listallpids(nil, 0)` returns a PID **count** (not byte count), while the second
    /// parameter expects a buffer size in **bytes**. Retries boundedly if new processes spawn mid-call.
    public static func enumerateAllLivePIDs() -> [Int32] {
        var capacity = max(256, Int(proc_listallpids(nil, 0)) + 128)
        for _ in 0..<3 {
            var pids = [Int32](repeating: 0, count: capacity)
            let byteCapacity = Int32(pids.count * MemoryLayout<Int32>.stride)
            let actualCount = pids.withUnsafeMutableBytes { raw -> Int32 in
                proc_listallpids(raw.baseAddress, byteCapacity)
            }
            guard actualCount > 0 else { return [] }
            let countInt = Int(actualCount)
            if countInt < capacity {
                return Array(pids.prefix(countInt))
            }
            capacity = countInt + 256
        }
        return []
    }

    /// Returns `true` only if `pid` is alive AND its kernel start time matches `expectedStartTime` within 1.5s.
    public static func isSameLiveProcess(pid: Int32, expectedStartTime: Double?) -> Bool {
        guard let actualStart = processStartTime(pid: pid) else { return false }
        if let expectedStartTime {
            return abs(actualStart - expectedStartTime) <= 1.5
        }
        return true
    }

    /// Non-destructively probes Wine's kernel lockfile `/tmp/.wine-<uid>/server-<devHex>-<inoHex>/lock`
    /// via `fcntl(fd, F_GETLK, &fl)` to check whether a real `wineserver` is actively serving `prefixPath`.
    /// Returns the live `wineserver` PID if locked and started at/after `notBefore - 2.0`, else `nil`.
    public static func findLiveWineServerPID(forPrefix prefixPath: String, notBefore: Date?) -> Int32? {
        let resolvedPrefix = URL(fileURLWithPath: prefixPath).resolvingSymlinksInPath().standardizedFileURL.path
        var st = stat()
        guard Darwin.lstat(resolvedPrefix, &st) == 0 else { return nil }

        let uid = Darwin.getuid()
        let devHex = String(format: "%lx", UInt64(UInt32(bitPattern: st.st_dev)))
        let inoHex = String(format: "%llx", UInt64(st.st_ino))
        let lockPath = "/tmp/.wine-\(uid)/server-\(devHex)-\(inoHex)/lock"

        let fd = Darwin.open(lockPath, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var fl = flock()
        fl.l_start = 0
        fl.l_len = 0
        fl.l_pid = 0
        fl.l_type = Int16(F_WRLCK)
        fl.l_whence = Int16(SEEK_SET)

        guard Darwin.fcntl(fd, F_GETLK, &fl) == 0,
              fl.l_type != Int16(F_UNLCK),
              fl.l_pid > 0
        else { return nil }

        if let notBefore,
           let start = processStartTime(pid: fl.l_pid),
           start < notBefore.timeIntervalSince1970 - 2.0 {
            return nil
        }
        return fl.l_pid
    }

    /// Searches live OS processes for a session-unique argv marker (e.g. `RunTmp/<sessionId>` or ROM path),
    /// returning a unique matching PID only when `processStartTime >= notBefore - 2.0`.
    public static func findUniqueProcessByArgvMarker(_ marker: String, notBefore: Date) -> Int32? {
        guard !marker.isEmpty else { return nil }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,args="]
        let res = ProcessPipeReader.runAndDrain(proc)
        guard res.exitCode == 0 else { return nil }

        let minStart = notBefore.timeIntervalSince1970 - 2.0
        var matches: [Int32] = []
        let myPID = ProcessInfo.processInfo.processIdentifier
        for rawLine in res.stdout.split(separator: "\n") {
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
    private let onSessionFinished: (@Sendable (PlaySessionRecord) -> Void)?

    private struct TrackedSession {
        var record: PlaySessionRecord
        var process: Process?
        var exitSource: (any DispatchSourceProcess)?
        var ephemeralDir: URL?
        var wineserverPath: String?
        var lockedCanonicalRoots: [String] = []
        var uiDismissedLaunchBanner: Bool = false
        var sleepStartedAt: Date?
    }

    private struct ExternalLockRecord {
        let ownerID: String
        let gameID: String
        let canonicalRoots: [String]
        let isPendingRecovery: Bool
    }

    private var activeSessions: [String: TrackedSession] = [:] // keyed by sessionID
    private var gameLocks: [String: String] = [:] // gameID -> sessionID
    private var saveContainerLocks: [String: Set<String>] = [:] // canonicalSaveRoot -> set of sessionIDs
    private var externalLocks: [String: ExternalLockRecord] = [:] // ownerID -> external Save Vault / recovery lock
    private var globalVaultRecoveryBarrierReason: String?
    private var observersInstalled = false
    private var lastWakeTimestamp: Date?
    private var startupReconcileState: ReconcileState = .notStarted
    private var reconcileWaiters: [CheckedContinuation<Void, Never>] = []
    private var preLaunchRecoveryHook: (@Sendable () async -> Void)?

    private enum ReconcileState {
        case notStarted
        case running
        case completed
    }

    public init(
        repository: LibraryRepository,
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        workspace: any WorkspaceSessionBridge = HeadlessWorkspaceBridge(),
        nowProvider: @escaping @Sendable () -> Date = { Date() },
        onSessionChange: (@Sendable () -> Void)? = nil,
        onSessionFinished: (@Sendable (PlaySessionRecord) -> Void)? = nil
    ) {
        self.repository = repository
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.workspace = workspace
        self.nowProvider = nowProvider
        self.onSessionChange = onSessionChange
        self.onSessionFinished = onSessionFinished
    }

    /// Installs event-driven `NSWorkspace` observers (app launch/terminate + system sleep/wake)
    /// and reconciles all unfinished `launching` / `running` sessions from SQLite BEFORE admitting launches.
    public func startupReconcile() async {
        switch startupReconcileState {
        case .completed:
            return
        case .running:
            await withCheckedContinuation { continuation in
                reconcileWaiters.append(continuation)
            }
            return
        case .notStarted:
            startupReconcileState = .running
        }

        defer {
            startupReconcileState = .completed
            let waiters = reconcileWaiters
            reconcileWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        if !observersInstalled {
            observersInstalled = true
            await workspace.installObservers(
                onAppLaunched: { [weak self] bundleID, pid in
                    Task { await self?.handleWorkspaceAppLaunched(bundleID: bundleID, pid: pid) }
                },
                onAppTerminated: { [weak self] bundleID, pid in
                    Task { await self?.handleWorkspaceAppTerminated(bundleID: bundleID, pid: pid) }
                },
                onSystemWillSleep: { [weak self] at in
                    Task { await self?.handleSystemWillSleep(at: at) }
                },
                onSystemDidWake: { [weak self] at in
                    Task { await self?.handleSystemDidWake(at: at) }
                }
            )
        }

        guard let unfinished = try? await repository.fetchUnfinishedPlaySessions() else { return }
        var aliveSessionIDs: Set<String> = []

        for session in unfinished {
            switch session.launchStrategy {
            case .winePrefix:
                let resolvedWS = await resolveWineserverPath(for: session)
                let liveLauncherPID: Int32? = {
                    if let pid = session.trackedPID,
                       DarwinProcessInspector.isSameLiveProcess(pid: pid, expectedStartTime: session.trackedPIDStartTime) {
                        return pid
                    }
                    return nil
                }()
                let liveWineServerPID: Int32? = {
                    guard let prefix = session.trackedWinePrefix, !prefix.isEmpty else { return nil }
                    return DarwinProcessInspector.findLiveWineServerPID(forPrefix: prefix, notBefore: session.startedAt)
                }()

                if let targetPID = liveLauncherPID ?? liveWineServerPID {
                    aliveSessionIDs.insert(session.id)
                    var updated = session
                    updated.status = .running
                    updated.trackedPID = targetPID
                    updated.trackedPIDStartTime = DarwinProcessInspector.processStartTime(pid: targetPID)
                    try? await repository.updatePlaySessionProcess(
                        sessionID: updated.id,
                        status: .running,
                        pid: targetPID,
                        pidStartTime: updated.trackedPIDStartTime,
                        now: nowProvider()
                    )
                    let lockedRoots = acquireLocks(for: updated)
                    let tracked = TrackedSession(
                        record: updated,
                        process: nil,
                        exitSource: nil,
                        ephemeralDir: ephemeralDirIfExists(sessionID: session.id),
                        wineserverPath: resolvedWS,
                        lockedCanonicalRoots: lockedRoots
                    )
                    activeSessions[session.id] = tracked
                    if let pinned = updated.pinnedRuntimePath {
                        await runtimeManager.pinRuntimePath(pinned, sessionID: updated.id)
                    }
                    if let prefix = updated.trackedWinePrefix, let wsPath = resolvedWS {
                        attachReattachedWinePrefixCompletion(
                            sessionID: updated.id,
                            pid: targetPID,
                            wineserverPath: wsPath,
                            prefixPath: prefix
                        )
                    } else {
                        attachExitDispatchSource(sessionID: updated.id, pid: targetPID)
                    }
                } else {
                    await finalizeDeadSessionOnStartup(session)
                }

            case .childProcess:
                let matchedPID: Int32?
                if let pid = session.trackedPID,
                   DarwinProcessInspector.isSameLiveProcess(pid: pid, expectedStartTime: session.trackedPIDStartTime) {
                    matchedPID = pid
                } else if session.trackedPID == nil {
                    if let dir = ephemeralDirIfExists(sessionID: session.id),
                       let markerPID = DarwinProcessInspector.findUniqueProcessByArgvMarker(dir.path, notBefore: session.startedAt) {
                        matchedPID = markerPID
                    } else if let exePath = session.trackedExecutablePath, !exePath.isEmpty,
                              let markerPID = DarwinProcessInspector.findUniqueProcessByArgvMarker(exePath, notBefore: session.startedAt) {
                        matchedPID = markerPID
                    } else {
                        matchedPID = nil
                    }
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
                    let lockedRoots = acquireLocks(for: updated)
                    let tracked = TrackedSession(
                        record: updated,
                        process: nil,
                        exitSource: nil,
                        ephemeralDir: ephemeralDirIfExists(sessionID: session.id),
                        lockedCanonicalRoots: lockedRoots
                    )
                    activeSessions[session.id] = tracked
                    if let pinned = updated.pinnedRuntimePath {
                        await runtimeManager.pinRuntimePath(pinned, sessionID: updated.id)
                    }
                    attachExitDispatchSource(sessionID: session.id, pid: pid)
                } else {
                    await finalizeDeadSessionOnStartup(session)
                }

            case .appBundle, .steamHandoff:
                let resolvedPID: Int32?
                if let bundleID = session.trackedBundleID,
                   let pid = await workspace.runningApplicationPID(bundleIdentifier: bundleID) {
                    resolvedPID = pid
                } else if let execPath = session.trackedExecutablePath,
                          let pid = DarwinProcessInspector.findLiveProcess(
                              matchingTrackedExecutablePath: execPath,
                              excludingPID: nil,
                              notBefore: session.startedAt
                          ) {
                    resolvedPID = pid
                } else {
                    resolvedPID = nil
                }

                if let pid = resolvedPID {
                    aliveSessionIDs.insert(session.id)
                    var updated = session
                    updated.status = .running
                    updated.trackedPID = pid
                    updated.trackedPIDStartTime = DarwinProcessInspector.processStartTime(pid: pid)
                    try? await repository.updatePlaySessionProcess(
                        sessionID: updated.id,
                        status: .running,
                        pid: pid,
                        pidStartTime: updated.trackedPIDStartTime,
                        now: nowProvider()
                    )
                    let lockedRoots = acquireLocks(for: updated)
                    activeSessions[updated.id] = TrackedSession(record: updated, lockedCanonicalRoots: lockedRoots)
                    attachExitDispatchSource(sessionID: updated.id, pid: pid)
                } else if session.launchStrategy == .steamHandoff && session.status == .launching {
                    // Ambiguous steam:// handoff after restart (cold Steam start may still launch game):
                    // keep save-protection locks until app launches+exits OR user explicitly confirms cancel!
                    aliveSessionIDs.insert(session.id)
                    let lockedRoots = acquireLocks(for: session)
                    activeSessions[session.id] = TrackedSession(
                        record: session,
                        lockedCanonicalRoots: lockedRoots,
                        uiDismissedLaunchBanner: true
                    )
                } else {
                    await finalizeDeadSessionOnStartup(session)
                }
            }
        }

        // Sweep any orphaned `RunTmp/<sessionId>` directories belonging to dead sessions.
        sweepOrphanedEphemeralDirs(keeping: aliveSessionIDs)
        onSessionChange?()
    }

    /// Persists an updated `updated_at` heartbeat for all active sessions (e.g. on clean app quit)
    /// so dead-session playtime recovery stays accurate if the game exits while Lar Games is closed.
    public func flushActiveSessionTimestamps() async {
        let now = nowProvider()
        for (_, tracked) in activeSessions where tracked.record.status == .running {
            try? await repository.updatePlaySessionSleep(
                sessionID: tracked.record.id,
                sleepExcludedSeconds: tracked.record.sleepExcludedSeconds,
                now: now
            )
        }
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
        if gameLocks[gameID] != nil { return true }
        return externalLocks.values.contains { $0.gameID == gameID }
    }

    private func isGamePendingRecovery(_ gameID: String) -> Bool {
        externalLocks.values.contains { $0.isPendingRecovery && $0.gameID == gameID }
    }

    public func isSaveContainerPendingRecovery(_ path: String) -> Bool {
        let candidate = Self.canonicalLockPath(path)
        for ext in externalLocks.values where ext.isPendingRecovery {
            for lockedRoot in ext.canonicalRoots where Self.pathsOverlap(candidate, lockedRoot) {
                return true
            }
        }
        return false
    }

    /// Symlink-resolved, ancestor/descendant-aware save container lock check covering both active sessions
    /// and Save Vault / crash-recovery external locks.
    public func isSaveContainerLocked(_ path: String) -> Bool {
        let candidate = Self.canonicalLockPath(path)
        for (lockedRoot, owners) in saveContainerLocks where !owners.isEmpty {
            if Self.pathsOverlap(candidate, lockedRoot) {
                return true
            }
        }
        for ext in externalLocks.values {
            for lockedRoot in ext.canonicalRoots where Self.pathsOverlap(candidate, lockedRoot) {
                return true
            }
        }
        return false
    }

    /// Acquires an exclusive Save Vault or deferred crash-recovery lock on `gameID` and every canonical
    /// save root path, guaranteeing mutual exclusion with active game launches and sibling shared containers.
    public func acquireExternalLock(
        ownerID: String,
        gameID: String,
        protectedSaveRoots: [String],
        isPendingRecovery: Bool = false
    ) async throws {
        if startupReconcileState != .completed {
            await startupReconcile()
        }
        if externalLocks[ownerID] != nil {
            return
        }
        if !isPendingRecovery, let barrier = globalVaultRecoveryBarrierReason {
            throw RunnerError.saveRecoveryPaused(barrier)
        }
        if isGamePendingRecovery(gameID) {
            throw RunnerError.saveRecoveryPaused("Save recovery is still pending for this game. Open Save Vault to finish recovery first.")
        }
        if isGameLocked(gameID) {
            throw RunnerError.gameAlreadyRunning(gameID: gameID)
        }
        let canonical = protectedSaveRoots.map(Self.canonicalLockPath)
        for root in canonical {
            if isSaveContainerPendingRecovery(root) {
                throw RunnerError.saveRecoveryPaused("Save recovery is still pending for another game sharing this save folder. Open Save Vault to finish recovery first.")
            }
            if isSaveContainerLocked(root) {
                throw RunnerError.saveContainerLocked(path: root)
            }
        }
        externalLocks[ownerID] = ExternalLockRecord(
            ownerID: ownerID,
            gameID: gameID,
            canonicalRoots: canonical,
            isPendingRecovery: isPendingRecovery
        )
        onSessionChange?()
    }

    public func setPreLaunchRecoveryHook(_ hook: (@Sendable () async -> Void)?) {
        self.preLaunchRecoveryHook = hook
    }

    public func releaseExternalLock(ownerID: String) {
        if externalLocks.removeValue(forKey: ownerID) != nil {
            onSessionChange?()
        }
    }

    /// Atomically upgrades an existing external lock reservation into a persistent pending-recovery lock
    /// in a single actor turn (ZERO unlocked gap where a competing launch or vault op could slip in!).
    public func upgradeExternalLockToPendingRecovery(
        fromOwnerID: String,
        toOwnerID: String,
        gameID: String,
        protectedSaveRoots: [String]
    ) {
        externalLocks.removeValue(forKey: fromOwnerID)
        externalLocks[toOwnerID] = ExternalLockRecord(
            ownerID: toOwnerID,
            gameID: gameID,
            canonicalRoots: protectedSaveRoots.map(Self.canonicalLockPath),
            isPendingRecovery: true
        )
        onSessionChange?()
    }

    public func pendingRecoveryLockedGameIDs() -> Set<String> {
        Set(externalLocks.values.filter(\.isPendingRecovery).map(\.gameID))
    }

    public func pendingRecoveryLockOwners() -> Set<String> {
        Set(externalLocks.values.filter(\.isPendingRecovery).map(\.ownerID))
    }

    /// Sets or clears a global vault-recovery barrier (e.g. when a corrupted `.applying` journal
    /// cannot even identify its target `gameID`, pausing all launches and vault mutations safely).
    public func setGlobalVaultRecoveryBarrier(_ reason: String?) {
        if globalVaultRecoveryBarrierReason != reason {
            globalVaultRecoveryBarrierReason = reason
            onSessionChange?()
        }
    }

    public func globalVaultRecoveryBarrier() -> String? {
        globalVaultRecoveryBarrierReason
    }

    /// Executes a `LaunchPlan` with startup-reconcile gating, synchronous lock reservation before any `await`,
    /// pre-dispatch SQLite persistence, reference-counted runtime pinning, and zero-polling exit monitoring.
    @discardableResult
    public func launch(plan: LaunchPlan) async throws -> ActiveSessionState {
        // Gate all launches on startup reconciliation AND Save Vault crash recovery!
        if startupReconcileState != .completed {
            await startupReconcile()
        }
        if let preLaunchRecoveryHook {
            await preLaunchRecoveryHook()
        }

        // Check locks synchronously BEFORE the first `await` (prevents actor reentrancy race!).
        if let barrier = globalVaultRecoveryBarrierReason {
            cleanupEphemeralDir(plan.ephemeralSessionDirectory)
            throw RunnerError.saveRecoveryPaused(barrier)
        }
        if isGamePendingRecovery(plan.gameID) {
            cleanupEphemeralDir(plan.ephemeralSessionDirectory)
            throw RunnerError.saveRecoveryPaused("Save recovery is still pending for this game. Open Save Vault to finish recovery before playing.")
        }
        if isGameLocked(plan.gameID) {
            cleanupEphemeralDir(plan.ephemeralSessionDirectory)
            throw RunnerError.gameAlreadyRunning(gameID: plan.gameID)
        }
        for root in plan.protectedSaveRoots {
            let norm = Self.canonicalLockPath(root)
            if isSaveContainerPendingRecovery(norm) {
                cleanupEphemeralDir(plan.ephemeralSessionDirectory)
                throw RunnerError.saveRecoveryPaused("Save recovery is still pending for another game sharing this save folder. Open Save Vault to finish recovery before playing.")
            }
            if isSaveContainerLocked(norm) {
                cleanupEphemeralDir(plan.ephemeralSessionDirectory)
                throw RunnerError.saveContainerLocked(path: norm)
            }
        }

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

        let wineserverPath: String?
        if case let .winePrefix(wsPath, _) = plan.completionStrategy {
            wineserverPath = wsPath
        } else {
            wineserverPath = nil
        }

        // Reserve locks & activeSessions SYNCHRONOUSLY before the first `await`!
        let lockedRoots = acquireLocks(for: record)
        activeSessions[plan.sessionID] = TrackedSession(
            record: record,
            ephemeralDir: plan.ephemeralSessionDirectory,
            wineserverPath: wineserverPath,
            lockedCanonicalRoots: lockedRoots
        )

        // 1. Persist pre-dispatch intent (`status = launching`) BEFORE spawning any process or URL!
        do {
            try await repository.insertPlaySession(record)
        } catch {
            activeSessions.removeValue(forKey: plan.sessionID)
            releaseLocks(for: record, lockedCanonicalRoots: lockedRoots)
            cleanupEphemeralDir(plan.ephemeralSessionDirectory)
            throw error
        }

        if let pinned = plan.pinnedRuntimePath {
            await runtimeManager.pinRuntimePath(pinned, sessionID: plan.sessionID)
        }
        onSessionChange?()

        do {
            switch plan.action {
            case let .spawnProcess(executableURL, arguments, workingDirectory, environment):
                if arguments.contains(where: { $0.utf8.contains(0) }) {
                    throw RunnerError.configPreparationFailed("Launch arguments contain an invalid NUL byte.")
                }
                let proc = Process()
                proc.executableURL = executableURL
                proc.arguments = arguments
                proc.currentDirectoryURL = workingDirectory
                proc.environment = environment
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try proc.run()

                let pid = proc.processIdentifier
                let startTime = DarwinProcessInspector.processStartTime(pid: pid)
                activeSessions[plan.sessionID]?.process = proc
                activeSessions[plan.sessionID]?.record.status = .running
                activeSessions[plan.sessionID]?.record.trackedPID = pid
                activeSessions[plan.sessionID]?.record.trackedPIDStartTime = startTime
                activeSessions[plan.sessionID]?.record.updatedAt = nowProvider()

                try? await repository.updatePlaySessionProcess(
                    sessionID: plan.sessionID,
                    status: .running,
                    pid: pid,
                    pidStartTime: startTime,
                    now: nowProvider()
                )

                if case let .winePrefix(wsPath, prefixPath) = plan.completionStrategy {
                    attachWinePrefixCompletion(
                        sessionID: plan.sessionID,
                        wineProcess: proc,
                        wineserverPath: wsPath,
                        prefixPath: prefixPath
                    )
                } else {
                    attachProcessCompletion(sessionID: plan.sessionID, process: proc)
                }

            case let .openURL(url):
                let opened = await workspace.openURL(url)
                guard opened else {
                    if url.scheme?.lowercased() == "steam" {
                        throw RunnerError.launchFailed("Couldn't open Steam. Make sure Steam is installed and try again.")
                    }
                    throw RunnerError.launchFailed("Couldn't open the application.")
                }
                // If the target app bundle was already running, attach immediately so we don't stall in `.launching`.
                if let bundleID = plan.trackedBundleID,
                   let runningPID = await workspace.runningApplicationPID(bundleIdentifier: bundleID) {
                    await handleWorkspaceAppLaunched(bundleID: bundleID, pid: runningPID)
                }

            case let .openApplication(bundleURL, arguments, environment):
                let pid = try await workspace.openApplication(bundleURL: bundleURL, arguments: arguments, environment: environment)
                if let pid {
                    let startTime = DarwinProcessInspector.processStartTime(pid: pid)
                    activeSessions[plan.sessionID]?.record.status = .running
                    activeSessions[plan.sessionID]?.record.trackedPID = pid
                    activeSessions[plan.sessionID]?.record.trackedPIDStartTime = startTime
                    activeSessions[plan.sessionID]?.record.updatedAt = nowProvider()
                    try? await repository.updatePlaySessionProcess(
                        sessionID: plan.sessionID,
                        status: .running,
                        pid: pid,
                        pidStartTime: startTime,
                        now: nowProvider()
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
            let wineServerWasLive = DarwinProcessInspector.findLiveWineServerPID(forPrefix: prefixPath, notBefore: nil) != nil
            let killProc = Process()
            killProc.executableURL = URL(fileURLWithPath: wsPath)
            killProc.arguments = ["-k"]
            var env = EnvironmentAllowlist.sanitizedHostEnvironment()
            env["WINEPREFIX"] = prefixPath
            killProc.environment = env
            killProc.standardOutput = FileHandle.nullDevice
            killProc.standardError = FileHandle.nullDevice
            let killStarted = (try? killProc.run()) != nil
            if let proc = tracked.process, proc.isRunning {
                proc.terminate()
                return
            }
            // If `wineserver` was alive (e.g. launcher already exited while Game.exe runs) and `wineserver -k`
            // successfully started, DO NOT call `finishSession` early — let the active `wineserver -w` watcher
            // release locks only once `wineserver -k` has actually shut down every process in the prefix!
            if wineServerWasLive && killStarted {
                return
            }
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
        let lock = NSLock()
        final class OnceBox: @unchecked Sendable { var fired = false }
        let box = OnceBox()
        let onExit: @Sendable (Int) -> Void = { [weak self] code in
            let shouldRun = lock.withLock {
                let first = !box.fired
                box.fired = true
                return first
            }
            guard shouldRun else { return }
            Task { await self?.finishSession(sessionID: sessionID, exitCode: code, status: .completed) }
        }
        process.terminationHandler = { finished in
            onExit(Int(finished.terminationStatus))
        }
        if !process.isRunning {
            onExit(Int(process.terminationStatus))
        }
    }

    /// Monitors the spawned `wine` process AND waits (event-driven, zero polling) on `wineserver -w`
    /// once the initial `wine` process exits, with a strict once-guard preventing duplicate `wineserver -w` spawns.
    private func attachWinePrefixCompletion(
        sessionID: String,
        wineProcess: Process,
        wineserverPath: String,
        prefixPath: String
    ) {
        let lock = NSLock()
        final class OnceBox: @unchecked Sendable { var started = false }
        let box = OnceBox()

        let waitOnWineServer: @Sendable (Int) -> Void = { [weak self] initialExitCode in
            let shouldStart = lock.withLock {
                let first = !box.started
                box.started = true
                return first
            }
            guard shouldStart else { return }
            Task.detached(priority: .utility) { [weak self] in
                Self.runWineServerWait(wineserverPath: wineserverPath, prefixPath: prefixPath)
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

    /// For reattached `.winePrefix` sessions after restart: waits for `pid` to exit via `DispatchSource`,
    /// then awaits `wineserver -w` before finalizing so launcher exits never end the session prematurely.
    private func attachReattachedWinePrefixCompletion(
        sessionID: String,
        pid: Int32,
        wineserverPath: String,
        prefixPath: String
    ) {
        let lock = NSLock()
        final class OnceBox: @unchecked Sendable { var started = false }
        let box = OnceBox()
        let onPIDExit: @Sendable () -> Void = { [weak self] in
            let shouldStart = lock.withLock {
                let first = !box.started
                box.started = true
                return first
            }
            guard shouldStart else { return }
            Task.detached(priority: .utility) { [weak self] in
                Self.runWineServerWait(wineserverPath: wineserverPath, prefixPath: prefixPath)
                await self?.finishSession(sessionID: sessionID, exitCode: nil, status: .completed)
            }
        }

        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler {
            source.cancel()
            onPIDExit()
        }
        activeSessions[sessionID]?.exitSource = source
        source.resume()

        if DarwinProcessInspector.processStartTime(pid: pid) == nil {
            source.cancel()
            onPIDExit()
        }
    }

    private static func runWineServerWait(wineserverPath: String, prefixPath: String) {
        guard FileManager.default.isExecutableFile(atPath: wineserverPath) else { return }
        let waitProc = Process()
        waitProc.executableURL = URL(fileURLWithPath: wineserverPath)
        waitProc.arguments = ["-w"]
        var env = EnvironmentAllowlist.sanitizedHostEnvironment()
        env["WINEPREFIX"] = prefixPath
        waitProc.environment = env
        waitProc.standardOutput = FileHandle.nullDevice
        waitProc.standardError = FileHandle.nullDevice
        if (try? waitProc.run()) != nil {
            waitProc.waitUntilExit()
        }
    }

    private func resolveWineserverPath(for session: PlaySessionRecord) async -> String? {
        if let pinned = session.pinnedRuntimePath {
            let candidate = URL(fileURLWithPath: pinned).appendingPathComponent("bin/wineserver").path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        if case let .ready(_, runtimePath, _, _) = await runtimeManager.resolveWindowsProtonRuntime() {
            let candidate = URL(fileURLWithPath: runtimePath).appendingPathComponent("bin/wineserver").path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func attachExitDispatchSource(sessionID: String, pid: Int32) {
        activeSessions[sessionID]?.exitSource?.cancel()
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            source.cancel()
            Task {
                await self?.handleTrackedProcessExited(sessionID: sessionID, exitedPID: pid, exitCode: nil)
            }
        }
        activeSessions[sessionID]?.exitSource = source
        source.resume()

        // Guard race where PID exited just before `resume()`.
        if DarwinProcessInspector.processStartTime(pid: pid) == nil {
            source.cancel()
            Task { await handleTrackedProcessExited(sessionID: sessionID, exitedPID: pid, exitCode: nil) }
        }
    }

    private func handleTrackedProcessExited(sessionID: String, exitedPID: Int32, exitCode: Int?) async {
        guard let tracked = activeSessions[sessionID] else { return }
        // Ignore stale exit callbacks if we already re-attached to a newer game PID.
        if let currentPID = tracked.record.trackedPID, currentPID != exitedPID {
            return
        }

        // For Steam handoff games that use an intermediate launcher/bootstrapper, check if the real
        // game process inside the same Steam install directory is still running (or spawns right as
        // the launcher exits) before finalizing playtime and releasing save locks!
        if tracked.record.launchStrategy == .steamHandoff,
           let trackedPath = tracked.record.trackedExecutablePath,
           !trackedPath.isEmpty {
            var replacementPID = DarwinProcessInspector.findLiveProcess(
                matchingTrackedExecutablePath: trackedPath,
                excludingPID: exitedPID,
                notBefore: tracked.record.startedAt
            )
            if replacementPID == nil {
                try? await Task.sleep(for: .milliseconds(400))
                guard activeSessions[sessionID]?.record.trackedPID == exitedPID else { return }
                replacementPID = DarwinProcessInspector.findLiveProcess(
                    matchingTrackedExecutablePath: trackedPath,
                    excludingPID: exitedPID,
                    notBefore: tracked.record.startedAt
                )
            }
            if let nextPID = replacementPID, var current = activeSessions[sessionID] {
                let now = nowProvider()
                let startTime = DarwinProcessInspector.processStartTime(pid: nextPID)
                current.record.trackedPID = nextPID
                current.record.trackedPIDStartTime = startTime
                current.record.updatedAt = now
                activeSessions[sessionID] = current
                try? await repository.updatePlaySessionProcess(
                    sessionID: sessionID,
                    status: .running,
                    pid: nextPID,
                    pidStartTime: startTime,
                    now: now
                )
                attachExitDispatchSource(sessionID: sessionID, pid: nextPID)
                onSessionChange?()
                return
            }
        }

        await finishSession(sessionID: sessionID, exitCode: exitCode, status: .completed)
    }

    private func handleWorkspaceAppLaunched(bundleID: String?, pid: Int32) async {
        let launchedPath = DarwinProcessInspector.processExecutablePath(pid: pid)
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }

        for (sessionID, var tracked) in activeSessions {
            guard (tracked.record.launchStrategy == .steamHandoff || tracked.record.launchStrategy == .appBundle),
                  tracked.record.status == .launching
            else { continue }

            let bundleMatches = bundleID.flatMap { bid -> Bool? in
                guard !bid.isEmpty, let expected = tracked.record.trackedBundleID, !expected.isEmpty else { return nil }
                return bid == expected
            } ?? false

            let pathMatches: Bool = {
                guard let launchedPath, let trackedPath = tracked.record.trackedExecutablePath, !trackedPath.isEmpty else {
                    return false
                }
                return DarwinProcessInspector.matchesTrackedExecutablePath(
                    launchedPath: launchedPath,
                    trackedPath: trackedPath
                )
            }()

            guard bundleMatches || pathMatches else { continue }

            let now = nowProvider()
            let startTime = DarwinProcessInspector.processStartTime(pid: pid)
            tracked.record.status = .running
            tracked.record.trackedPID = pid
            tracked.record.trackedPIDStartTime = startTime
            tracked.record.updatedAt = now
            tracked.uiDismissedLaunchBanner = false
            activeSessions[sessionID] = tracked

            try? await repository.updatePlaySessionProcess(
                sessionID: sessionID,
                status: .running,
                pid: pid,
                pidStartTime: startTime,
                now: now
            )
            // Attach kernel exit watcher in addition to NSWorkspace termination so non-bundle binaries
            // or apps that crash/exit abruptly ALWAYS finalize playtime cleanly!
            attachExitDispatchSource(sessionID: sessionID, pid: pid)
            onSessionChange?()
        }
    }

    private func handleWorkspaceAppTerminated(bundleID: String?, pid: Int32) async {
        for (sessionID, tracked) in activeSessions {
            if let trackedPID = tracked.record.trackedPID, trackedPID > 0 {
                // When we know the exact tracked PID, require an exact PID match so another instance
                // with the same bundle ID cannot prematurely terminate this session.
                if pid == trackedPID {
                    await handleTrackedProcessExited(sessionID: sessionID, exitedPID: pid, exitCode: 0)
                }
            } else if let bundleID,
                      tracked.record.trackedBundleID == bundleID,
                      (tracked.record.launchStrategy == .appBundle || tracked.record.launchStrategy == .steamHandoff) {
                await finishSession(sessionID: sessionID, exitCode: 0, status: .completed)
            }
        }
    }

    private func handleSystemWillSleep(at timestamp: Date) {
        // Ignore stale out-of-order `willSleep` notifications arriving after a newer `didWake`.
        if let lastWake = lastWakeTimestamp, timestamp <= lastWake {
            return
        }
        for id in activeSessions.keys {
            if activeSessions[id]?.sleepStartedAt == nil {
                activeSessions[id]?.sleepStartedAt = timestamp
            }
        }
    }

    private func handleSystemDidWake(at timestamp: Date) async {
        lastWakeTimestamp = max(lastWakeTimestamp ?? .distantPast, timestamp)
        for id in activeSessions.keys {
            if let sleepStart = activeSessions[id]?.sleepStartedAt {
                let delta = max(0, Int(timestamp.timeIntervalSince(sleepStart)))
                activeSessions[id]?.record.sleepExcludedSeconds += delta
                activeSessions[id]?.record.updatedAt = timestamp
                activeSessions[id]?.sleepStartedAt = nil
                if let totalExcluded = activeSessions[id]?.record.sleepExcludedSeconds {
                    // Persist excluded sleep seconds immediately so restarts never lose sleep exclusion!
                    try? await repository.updatePlaySessionSleep(
                        sessionID: id,
                        sleepExcludedSeconds: totalExcluded,
                        now: timestamp
                    )
                }
            }
        }
    }

    private func finishSession(sessionID: String, exitCode: Int?, status: PlaySessionStatus) async {
        guard let tracked = activeSessions.removeValue(forKey: sessionID) else { return }
        tracked.exitSource?.cancel()
        releaseLocks(for: tracked.record, lockedCanonicalRoots: tracked.lockedCanonicalRoots)

        if let pinned = tracked.record.pinnedRuntimePath {
            await runtimeManager.unpinRuntimePath(pinned, sessionID: sessionID)
        }

        cleanupEphemeralDir(tracked.ephemeralDir ?? ephemeralDirIfExists(sessionID: sessionID))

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
        var finalizedRecord = tracked.record
        finalizedRecord.status = status
        finalizedRecord.endedAt = endedAt
        finalizedRecord.sleepExcludedSeconds = sleepExcluded
        finalizedRecord.durationSeconds = duration
        finalizedRecord.exitCode = exitCode
        finalizedRecord.updatedAt = endedAt
        onSessionChange?()
        if status == .completed {
            onSessionFinished?(finalizedRecord)
        }
    }

    /// Finalizes a session that exited while Lar Games was closed without inflating playtime
    /// across the offline gap: `.launching` records 0s, `.running` bounds `endedAt` to `session.updatedAt`.
    private func finalizeDeadSessionOnStartup(_ session: PlaySessionRecord) async {
        cleanupEphemeralDir(ephemeralDirIfExists(sessionID: session.id))
        let endedAt: Date
        let duration: Int
        if session.status == .launching {
            endedAt = session.startedAt
            duration = 0
        } else {
            endedAt = max(session.startedAt, session.updatedAt)
            duration = max(0, Int(endedAt.timeIntervalSince(session.startedAt)) - session.sleepExcludedSeconds)
        }
        try? await repository.finalizePlaySession(
            sessionID: session.id,
            status: .interrupted,
            endedAt: endedAt,
            sleepExcludedSeconds: session.sleepExcludedSeconds,
            durationSeconds: duration,
            exitCode: nil,
            now: nowProvider()
        )
    }

    @discardableResult
    private func acquireLocks(for record: PlaySessionRecord) -> [String] {
        gameLocks[record.gameID] = record.id
        var acquired: [String] = []
        for root in record.protectedSaveRoots {
            let norm = Self.canonicalLockPath(root)
            saveContainerLocks[norm, default: []].insert(record.id)
            acquired.append(norm)
        }
        return acquired
    }

    private func releaseLocks(for record: PlaySessionRecord, lockedCanonicalRoots: [String]) {
        if gameLocks[record.gameID] == record.id {
            gameLocks.removeValue(forKey: record.gameID)
        }
        for norm in lockedCanonicalRoots {
            saveContainerLocks[norm]?.remove(record.id)
            if saveContainerLocks[norm]?.isEmpty == true {
                saveContainerLocks.removeValue(forKey: norm)
            }
        }
    }

    private static func canonicalLockPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func pathsOverlap(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let aPrefix = a.hasSuffix("/") ? a : a + "/"
        let bPrefix = b.hasSuffix("/") ? b : b + "/"
        return a.hasPrefix(bPrefix) || b.hasPrefix(aPrefix)
    }

    private func cleanupEphemeralDir(_ dir: URL?) {
        guard let dir else { return }
        try? FileManager.default.removeItem(at: dir)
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

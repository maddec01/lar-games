import Darwin
import Foundation

/// Recognises every process belonging to one play session, including the ones a launcher or Wine starts.
public struct GameProcessIdentity: Sendable, Equatable {
    public static let sessionEnvironmentKey = "LAR_SESSION_ID"

    public let sessionID: String
    public var trackedPID: Int32?
    public let trackedBundleID: String?
    /// The game's own executable. `nil` for emulators, whose tracked path is the ROM.
    public let executablePath: String?

    public init(sessionID: String, trackedPID: Int32? = nil, trackedBundleID: String?, executablePath: String?) {
        self.sessionID = sessionID
        self.trackedPID = trackedPID
        self.trackedBundleID = trackedBundleID
        self.executablePath = executablePath
    }

    public init(plan: LaunchPlan) {
        self.init(
            sessionID: plan.sessionID,
            trackedBundleID: plan.trackedBundleID,
            executablePath: plan.runnerID == .nativeMacOS ? plan.trackedExecutablePath : nil
        )
    }

    public func matches(pid: Int32, bundleID: String?) -> Bool {
        guard pid > 1 else { return false }
        if pid == trackedPID { return true }
        if let bundleID, let trackedBundleID, !bundleID.isEmpty, bundleID == trackedBundleID { return true }
        if DarwinProcessInspector.environmentValue(Self.sessionEnvironmentKey, pid: pid) == sessionID { return true }
        // Steam starts games itself, so they carry no session tag and are recognised by install folder.
        if let executablePath, !executablePath.isEmpty,
           let launchedPath = DarwinProcessInspector.processExecutablePath(pid: pid) {
            return DarwinProcessInspector.matchesTrackedExecutablePath(
                launchedPath: launchedPath,
                trackedPath: executablePath
            )
        }
        return false
    }
}

extension DarwinProcessInspector {
    /// Reads one environment variable of a same-user process through `KERN_PROCARGS2`.
    public static func environmentValue(_ key: String, pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        return parseEnvironmentValue(key, procArgs: buffer.prefix(size))
    }

    /// Layout: `argc`, executable path, padding, arguments, then the environment, all NUL-terminated.
    ///
    /// `argc` cannot be used to find the environment: Wine rewrites its arguments in place and leaves a run
    /// of empty strings behind. The environment comes last, so the last match wins over any argument.
    static func parseEnvironmentValue(_ key: String, procArgs: some Collection<UInt8>) -> String? {
        let prefix = Array("\(key)=".utf8)
        return procArgs
            .dropFirst(MemoryLayout<Int32>.size)
            .split(separator: 0)
            .last { $0.starts(with: prefix) }
            .map { String(decoding: $0.dropFirst(prefix.count), as: UTF8.self) }
    }
}

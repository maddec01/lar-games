import Foundation

// MARK: - Wine Prefix Symlink Isolation (`docs/ARCHITECTURE.md` §2)

public enum WinePrefixIsolator: Sendable {
    /// Ensures `prefixURL` exists with `0700` permissions and scans ALL entries under
    /// `drive_c/users/<user>/` (recursively up to depth 3), replacing any symlink whose resolved target
    /// escapes `prefixURL` with a real isolated directory inside the prefix so Windows games can NEVER
    /// write into `~/Documents`, `~/Desktop`, or cross-contaminate saves across games.
    @discardableResult
    public static func isolatePrefix(at prefixURL: URL) throws -> Int {
        let fm = FileManager.default
        let canonicalPrefix = prefixURL.standardizedFileURL
        try fm.createDirectory(at: canonicalPrefix, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: canonicalPrefix.path)

        let resolvedPrefix = canonicalPrefix.resolvingSymlinksInPath().standardizedFileURL

        let driveC = resolvedPrefix.appendingPathComponent("drive_c", isDirectory: true)
        if let attrs = try? fm.attributesOfItem(atPath: driveC.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            let rawDest = try fm.destinationOfSymbolicLink(atPath: driveC.path)
            if !PathConfinement.isSymlinkContained(linkURL: driveC, rawTarget: rawDest, inside: resolvedPrefix) {
                throw RunnerError.prefixIsolationFailed("Wine prefix drive_c is an escaping symlink.")
            }
        }

        let usersDir = driveC.appendingPathComponent("users", isDirectory: true)
        if let attrs = try? fm.attributesOfItem(atPath: usersDir.path),
           (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            let rawDest = try fm.destinationOfSymbolicLink(atPath: usersDir.path)
            if !PathConfinement.isSymlinkContained(linkURL: usersDir, rawTarget: rawDest, inside: resolvedPrefix) {
                throw RunnerError.prefixIsolationFailed("Wine prefix drive_c/users is an escaping symlink.")
            }
        }

        guard fm.fileExists(atPath: usersDir.path) else {
            let userNames = Array(Set(["steamuser", NSUserName()].filter { !$0.isEmpty }))
            for userName in userNames {
                let userRoot = usersDir.appendingPathComponent(userName, isDirectory: true)
                for folder in ["Documents", "Desktop", "Downloads", "Saved Games", "AppData/Local", "AppData/Roaming"] {
                    try fm.createDirectory(at: userRoot.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
                }
            }
            return 0
        }

        var replacedCount = 0
        func sanitizeDirectory(_ dir: URL, depth: Int) throws {
            guard depth <= 3 else { return }
            let entries = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            for entry in entries {
                let attrs = try fm.attributesOfItem(atPath: entry.path)
                if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                    let rawDest = try fm.destinationOfSymbolicLink(atPath: entry.path)
                    let staysInside = PathConfinement.isSymlinkContained(
                        linkURL: entry,
                        rawTarget: rawDest,
                        inside: resolvedPrefix
                    )
                    if !staysInside {
                        try fm.removeItem(at: entry)
                        try fm.createDirectory(at: entry, withIntermediateDirectories: true)
                        replacedCount += 1
                    }
                } else if (attrs[.type] as? FileAttributeType) == .typeDirectory {
                    try sanitizeDirectory(entry, depth: depth + 1)
                }
            }
        }

        try sanitizeDirectory(usersDir, depth: 0)
        return replacedCount
    }
}

/// Finishes setting up a game's Windows environment before the game starts.
///
/// Wine sets up a new prefix on first launch and marks it done *before* copying the 32-bit system files. If the
/// game is closed in those first seconds, Wine never finishes the job and 32-bit games can't start again.
public enum WinePrefixPreparer: Sendable {
    static let pendingMarker = ".lar-setup-pending"
    private static let wineMarker = ".update-timestamp"
    private static let timeLimit = Duration.seconds(180)

    public static func needsSetup(prefixURL: URL, runtimeURL: URL) -> Bool {
        let fm = FileManager.default
        func exists(_ url: URL, _ path: String) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(path).path) }
        if exists(prefixURL, pendingMarker) || !exists(prefixURL, "system.reg") { return true }
        if !exists(prefixURL, "drive_c/windows/system32/kernel32.dll") { return true }
        return exists(runtimeURL, "lib/wine/i386-windows/kernel32.dll")
            && !exists(prefixURL, "drive_c/windows/syswow64/kernel32.dll")
    }

    /// Runs Wine's own setup if needed. Saves and settings already in the prefix are kept.
    public static func prepare(
        prefixURL: URL,
        runtimeURL: URL,
        environment: [String: String]
    ) async throws {
        guard needsSetup(prefixURL: prefixURL, runtimeURL: runtimeURL) else { return }
        let fm = FileManager.default
        let pending = prefixURL.appendingPathComponent(pendingMarker)
        try Data().write(to: pending)
        let marker = prefixURL.appendingPathComponent(wineMarker)
        if fm.fileExists(atPath: marker.path) { try fm.removeItem(at: marker) }

        let process = Process()
        process.executableURL = runtimeURL.appendingPathComponent("bin/wine")
        process.arguments = ["wineboot", "-u"]
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let (exits, continuation) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = {
            continuation.yield($0.terminationStatus)
            continuation.finish()
        }
        try process.run()
        let timeout = Task {
            try await Task.sleep(for: timeLimit)
            process.terminate()
        }
        let status = await Task.detached { await exits.first { _ in true } }.value
        timeout.cancel()

        try? fm.removeItem(at: pending)
        guard status == 0, !needsSetup(prefixURL: prefixURL, runtimeURL: runtimeURL) else {
            try? Data().write(to: pending)
            throw RunnerError.runtimeUnavailable("Windows setup for this game didn't finish. Try again, or reinstall the Windows runtime in Runtimes & Updates.")
        }
    }
}

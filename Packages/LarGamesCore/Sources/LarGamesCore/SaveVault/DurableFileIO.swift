import CryptoKit
import Darwin
import Foundation

public enum DurableIOError: Error, LocalizedError, Sendable {
    case openFailed(path: String, errno: Int32)
    case syncFailed(path: String, errno: Int32)
    case writeFailed(path: String, errno: Int32)
    case renameFailed(from: String, to: String, errno: Int32)
    case missingVolumeUUID(path: String)
    case volumeUnmounted(path: String)
    case pathEscape(path: String)
    case symlinkRejected(path: String)
    case iCloudNotDownloaded(path: String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, code): return "Could not open \(path): \(String(cString: strerror(code)))."
        case let .syncFailed(path, code): return "Could not flush \(path) to disk: \(String(cString: strerror(code)))."
        case let .writeFailed(path, code): return "Could not write \(path): \(String(cString: strerror(code)))."
        case let .renameFailed(_, to, code): return "Could not atomically replace \(to): \(String(cString: strerror(code)))."
        case let .missingVolumeUUID(path): return "Refusing to modify saves on \(path): volume UUID could not be verified."
        case let .volumeUnmounted(path): return "Volume is not mounted for \(path)."
        case let .pathEscape(path): return "Blocked unsafe save path outside declared save root: \(path)."
        case let .symlinkRejected(path): return "Blocked symbolic link inside save root: \(path)."
        case let .iCloudNotDownloaded(path): return "Save file is not downloaded locally from iCloud: \(path)."
        }
    }
}

/// Low-level POSIX durability, volume-identity binding, iCloud completeness, and path confinement helpers
/// implementing the durability contract in `docs/ARCHITECTURE.md` §7.
public enum DurableFileIO: Sendable {
    /// Flushes `fd` via `fcntl(fd, F_FULLFSYNC)` on APFS/HFS+, falling back to `fsync(fd)` when a
    /// filesystem (e.g. exFAT/SMB/FUSE) returns `ENOTSUP` or `EINVAL`.
    public static func fullFsync(fd: Int32, pathForError: String) throws {
        if Darwin.fcntl(fd, F_FULLFSYNC) == 0 {
            return
        }
        let fcntlErrno = errno
        if fcntlErrno == ENOTSUP || fcntlErrno == EINVAL {
            if Darwin.fsync(fd) == 0 {
                return
            }
            throw DurableIOError.syncFailed(path: pathForError, errno: errno)
        }
        throw DurableIOError.syncFailed(path: pathForError, errno: fcntlErrno)
    }

    public static func syncFile(atPath path: String) throws {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw DurableIOError.openFailed(path: path, errno: errno)
        }
        defer { Darwin.close(fd) }
        try fullFsync(fd: fd, pathForError: path)
    }

    public static func syncDirectory(atPath path: String) throws {
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else {
            throw DurableIOError.openFailed(path: path, errno: errno)
        }
        defer { Darwin.close(fd) }
        try fullFsync(fd: fd, pathForError: path)
    }

    /// Atomically writes `data` to a sibling temp file, `F_FULLFSYNC`s the file, atomically renames
    /// it over `destinationURL`, and `F_FULLFSYNC`s the parent directory.
    public static func atomicWriteDurable(_ data: Data, to destinationURL: URL, mode: mode_t = 0o644) throws {
        let parentURL = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

        let tmpURL = parentURL.appendingPathComponent(".lar-tmp-\(UUID().uuidString.lowercased())")
        let fd = Darwin.open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw DurableIOError.openFailed(path: tmpURL.path, errno: errno)
        }

        var closed = false
        defer {
            if !closed { Darwin.close(fd) }
        }

        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                while written < rawBuf.count {
                    let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw DurableIOError.writeFailed(path: tmpURL.path, errno: errno)
                    }
                    written += n
                }
            }
            _ = Darwin.fchmod(fd, mode)
            try fullFsync(fd: fd, pathForError: tmpURL.path)
            Darwin.close(fd)
            closed = true

            if Darwin.rename(tmpURL.path, destinationURL.path) != 0 {
                let code = errno
                _ = Darwin.unlink(tmpURL.path)
                throw DurableIOError.renameFailed(from: tmpURL.path, to: destinationURL.path, errno: code)
            }
            try syncDirectory(atPath: parentURL.path)
        } catch {
            _ = Darwin.unlink(tmpURL.path)
            throw error
        }
    }

    /// Streams SHA-256 of a file in 64 KiB chunks.
    public static func sha256File(at url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while let chunk = try fh.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Data(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Detects unmounted external `/Volumes/<Name>` paths so an unmounted drive is NEVER mistaken
    /// for an empty directory on the boot volume.
    public static func isTargetVolumeMounted(forPath rawPath: String) -> Bool {
        let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let comps = standardized.split(separator: "/").map(String.init)
        if comps.count >= 2 && comps[0] == "Volumes" {
            let mountPoint = "/Volumes/\(comps[1])"
            var mountStat = stat()
            guard Darwin.lstat(mountPoint, &mountStat) == 0 else {
                return false
            }
            // Symlink (e.g. `/Volumes/Macintosh HD` -> `/`) is valid if its target exists.
            if (mountStat.st_mode & S_IFMT) == S_IFLNK {
                let resolvedTarget = URL(fileURLWithPath: mountPoint).resolvingSymlinksInPath().path
                var targetStat = stat()
                return Darwin.lstat(resolvedTarget, &targetStat) == 0
            }
            // Real external mount must live on a different device (`st_dev`) than `/Volumes`.
            var volumesStat = stat()
            guard Darwin.lstat("/Volumes", &volumesStat) == 0 else { return false }
            return mountStat.st_dev != volumesStat.st_dev
        }
        return true
    }

    /// Queries the non-nil `volumeUUIDString` for an existing path. Refuses `nil` / empty UUIDs.
    public static func nonNilVolumeUUID(forExistingPath path: String) throws -> String {
        guard isTargetVolumeMounted(forPath: path) else {
            throw DurableIOError.volumeUnmounted(path: path)
        }
        let url = URL(fileURLWithPath: path)
        let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let uuid = values.volumeUUIDString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !uuid.isEmpty else {
            throw DurableIOError.missingVolumeUUID(path: path)
        }
        return uuid
    }

    /// Checks whether a file is an unmaterialized iCloud placeholder (`.<name>.icloud` or evicted ubiquitous item).
    public static func assertLocalAndMaterialized(at url: URL) throws {
        let name = url.lastPathComponent
        if name.hasPrefix(".") && name.hasSuffix(".icloud") {
            throw DurableIOError.iCloudNotDownloaded(path: url.path)
        }
        // Also check sibling placeholder `<parent>/.<name>.icloud` when target doesn't exist yet.
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            let stub = url.deletingLastPathComponent().appendingPathComponent(".\(name).icloud")
            if fm.fileExists(atPath: stub.path) {
                throw DurableIOError.iCloudNotDownloaded(path: url.path)
            }
        }
        if let vals = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           vals.isUbiquitousItem == true,
           vals.ubiquitousItemDownloadingStatus != .current {
            throw DurableIOError.iCloudNotDownloaded(path: url.path)
        }
    }

    /// Validates that `relativePath` is strictly relative, contains no `..`/`.`/NUL/leading-slash,
    /// stays inside `canonicalRoot`, and traverses ZERO symlinks inside `canonicalRoot`.
    public static func validatedFileURL(relativePath: String, insideCanonicalRoot canonicalRoot: String) throws -> URL {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\0") else {
            throw DurableIOError.pathEscape(path: relativePath)
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty else {
            throw DurableIOError.pathEscape(path: relativePath)
        }
        for comp in components {
            if comp.isEmpty || comp == "." || comp == ".." {
                throw DurableIOError.pathEscape(path: relativePath)
            }
        }

        var cursor = URL(fileURLWithPath: canonicalRoot, isDirectory: true)
        for comp in components {
            cursor.appendPathComponent(comp, isDirectory: false)
            var st = stat()
            if Darwin.lstat(cursor.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw DurableIOError.symlinkRejected(path: cursor.path)
                }
            }
        }
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard cursor.path.hasPrefix(rootPrefix) else {
            throw DurableIOError.pathEscape(path: cursor.path)
        }
        return cursor
    }
}

/// Holds an open `O_RDONLY | O_DIRECTORY` file descriptor pinned to a verified save root directory
/// so live writes and volume-UUID re-checks stay bound to the mounted filesystem (`docs/ARCHITECTURE.md` §7).
public final class HeldDirectoryDescriptor: @unchecked Sendable {
    public let fd: Int32
    public let expectedVolumeUUID: String
    public let canonicalPath: String
    private var isClosed = false
    private let lock = NSLock()

    public init(directoryPath: String) throws {
        guard DurableFileIO.isTargetVolumeMounted(forPath: directoryPath) else {
            throw DurableIOError.volumeUnmounted(path: directoryPath)
        }
        let resolved = URL(fileURLWithPath: directoryPath).resolvingSymlinksInPath().standardizedFileURL.path
        let openedFD = Darwin.open(resolved, O_RDONLY | O_DIRECTORY)
        guard openedFD >= 0 else {
            throw DurableIOError.openFailed(path: resolved, errno: errno)
        }

        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard Darwin.fcntl(openedFD, F_GETPATH, &pathBuf) == 0 else {
            let code = errno
            Darwin.close(openedFD)
            throw DurableIOError.openFailed(path: resolved, errno: code)
        }
        let actualPath = Self.decodePathBuffer(pathBuf)

        do {
            let uuid = try DurableFileIO.nonNilVolumeUUID(forExistingPath: actualPath)
            self.fd = openedFD
            self.canonicalPath = actualPath
            self.expectedVolumeUUID = uuid
        } catch {
            Darwin.close(openedFD)
            throw error
        }
    }

    public func verifyVolumeUnchanged() throws {
        lock.lock()
        let closed = isClosed
        lock.unlock()
        guard !closed else {
            throw DurableIOError.volumeUnmounted(path: canonicalPath)
        }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard Darwin.fcntl(fd, F_GETPATH, &pathBuf) == 0 else {
            throw DurableIOError.volumeUnmounted(path: canonicalPath)
        }
        let currentPath = Self.decodePathBuffer(pathBuf)
        let currentUUID = try DurableFileIO.nonNilVolumeUUID(forExistingPath: currentPath)
        guard currentUUID == expectedVolumeUUID else {
            throw DurableIOError.missingVolumeUUID(path: currentPath)
        }
    }

    public func fullFsync() throws {
        try DurableFileIO.fullFsync(fd: fd, pathForError: canonicalPath)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if !isClosed {
            Darwin.close(fd)
            isClosed = true
        }
    }

    deinit {
        close()
    }

    private static func decodePathBuffer(_ buf: [CChar]) -> String {
        let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

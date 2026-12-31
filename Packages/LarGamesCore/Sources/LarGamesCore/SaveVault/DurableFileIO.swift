import CryptoKit
import Darwin
import Foundation

public enum DurableIOError: Error, LocalizedError, Sendable {
    case openFailed(path: String, errno: Int32)
    case syncFailed(path: String, errno: Int32)
    case writeFailed(path: String, errno: Int32)
    case renameFailed(from: String, to: String, errno: Int32)
    case unlinkFailed(path: String, errno: Int32)
    case mkdirFailed(path: String, errno: Int32)
    case missingVolumeUUID(path: String)
    case volumeUnmounted(path: String)
    case directoryIdentityChanged(path: String)
    case pathEscape(path: String)
    case symlinkRejected(path: String)
    case iCloudNotDownloaded(path: String)

    public var errorDescription: String? {
        switch self {
        case let .openFailed(path, code): return "Could not open \(path): \(String(cString: strerror(code)))."
        case let .syncFailed(path, code): return "Could not flush \(path) to disk: \(String(cString: strerror(code)))."
        case let .writeFailed(path, code): return "Could not write \(path): \(String(cString: strerror(code)))."
        case let .renameFailed(_, to, code): return "Could not atomically replace \(to): \(String(cString: strerror(code)))."
        case let .unlinkFailed(path, code): return "Could not remove \(path): \(String(cString: strerror(code)))."
        case let .mkdirFailed(path, code): return "Could not create directory \(path): \(String(cString: strerror(code)))."
        case let .missingVolumeUUID(path): return "Refusing to modify saves on \(path): volume UUID could not be verified."
        case let .volumeUnmounted(path): return "Volume is not mounted for \(path)."
        case let .directoryIdentityChanged(path): return "Save directory moved or was replaced during operation: \(path)."
        case let .pathEscape(path): return "Blocked unsafe save path outside declared save root: \(path)."
        case let .symlinkRejected(path): return "Blocked symbolic link inside save root: \(path)."
        case let .iCloudNotDownloaded(path): return "Save file is not downloaded locally from iCloud: \(path)."
        }
    }
}

/// Escapes `fnmatch(3)` metacharacters (`\`, `[`, `]`, `*`, `?`) in literal ROM stems
/// (e.g. GoodTools names like `Zelda (U) [!]` or `Chrono Trigger (U) [T+Fre]`).
public enum SaveGlobEscaper: Sendable {
    public static func escapeLiteral(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count + 8)
        for ch in text {
            switch ch {
            case "\\", "[", "]", "*", "?":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }
}

/// Generates stable, order-independent, build-variant-scoped logical `rootID`s (`docs/ARCHITECTURE.md` §7)
/// so reordering custom paths or switching Windows ↔ macOS builds can NEVER cross-bind save directories.
public enum SaveRootIDGenerator: Sendable {
    public static func ludusaviRootID(variant: BuildVariant, template: String) -> String {
        let normalized = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let hash = DurableFileIO.sha256Data(Data("\(variant.rawValue)|\(normalized)".utf8)).prefix(12)
        return "ludusavi-\(variant.rawValue)-\(hash)"
    }

    public static func customRootID(
        expandedPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        // Resolve ONLY actual symlink (`S_IFLNK`) path components without rewriting non-symlink
        // directory names through APFS `realpath`, so:
        // 1. Deleting a leaf save folder (`Link/saveleaf`, `Link/ς`, `Link/U+03AA U+0301`) or unplugging
        //    a drive ALWAYS yields the exact same `rootID` before and after deletion (zero APFS drift!).
        // 2. Two distinct directories (e.g. `U+1FB3 U+0323` vs `U+03B1 U+03B9 U+0323`) NEVER collide.
        // 3. Retargeting a custom symlink (`Link -> B`) resolves the symlink to `B` and yields a NEW `rootID`.
        // 4. Normalizing the user's home prefix to `~` keeps `~/...` custom paths portable across Macs.
        let resolved = DurableFileIO.resolveSymlinkComponentsOnly(expandedPath)
        let resolvedHome = DurableFileIO.resolveSymlinkComponentsOnly(homeDirectory.path)
        let portableKey: String
        if resolved == resolvedHome {
            portableKey = "~"
        } else if resolved.hasPrefix(resolvedHome + "/") {
            portableKey = "~" + String(resolved.dropFirst(resolvedHome.count))
        } else {
            portableKey = resolved
        }
        let hash = DurableFileIO.sha256Data(Data(portableKey.utf8)).prefix(12)
        return "custom-\(hash)"
    }
}

/// Low-level POSIX durability, descriptor-bound mutation (`openat`/`mkdirat`/`renameat`/`unlinkat`),
/// volume-identity binding, symlink-resolved mount checks, iCloud completeness, and path confinement helpers
/// implementing `docs/ARCHITECTURE.md` §7.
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

    /// Creates `directoryURL` and any missing parent components, calling `F_FULLFSYNC` on EVERY parent
    /// directory whose entries changed so newly created directories are durable before any journal advances.
    public static func createDirectoryDurably(at directoryURL: URL, mode: mode_t = 0o755) throws {
        let standardized = directoryURL.standardizedFileURL
        let fm = FileManager.default
        if fm.fileExists(atPath: standardized.path) {
            return
        }

        // Walk upward to locate the deepest existing ancestor
        var missingStack: [URL] = []
        var cursor = standardized
        while !fm.fileExists(atPath: cursor.path) && cursor.path != "/" {
            missingStack.append(cursor)
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }

        var parentsToSync: [String] = []
        for dir in missingStack.reversed() {
            let parentPath = dir.deletingLastPathComponent().path
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: Int(mode)])
            parentsToSync.append(parentPath)
            parentsToSync.append(dir.path)
        }

        var seen: Set<String> = []
        for dirPath in parentsToSync where seen.insert(dirPath).inserted {
            try syncDirectory(atPath: dirPath)
        }
    }

    /// Atomically writes `data` to a sibling temp file, durably creates any missing parent directories,
    /// `F_FULLFSYNC`s the file, atomically renames over `destinationURL`, and `F_FULLFSYNC`s the parent directory.
    public static func atomicWriteDurable(_ data: Data, to destinationURL: URL, mode: mode_t = 0o644) throws {
        let parentURL = destinationURL.deletingLastPathComponent()
        try createDirectoryDurably(at: parentURL, mode: 0o755)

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
            try writeAllBytes(data, toFD: fd, pathForError: tmpURL.path)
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

    public static func writeAllBytes(_ data: Data, toFD fd: Int32, pathForError: String) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var written = 0
            while written < rawBuf.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuf.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw DurableIOError.writeFailed(path: pathForError, errno: errno)
                }
                written += n
            }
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

    /// Resolves ONLY symbolic-link (`S_IFLNK`) path components left-to-right via `lstat` + `readlink`,
    /// preserving the exact configured spelling of every non-symlink component (whether existing or deleted!).
    /// Keeps `customRootID` invariant across leaf deletion and Unicode/APFS edge cases while reflecting
    /// symlink retargets on mounted paths.
    public static func resolveSymlinkComponentsOnly(_ rawPath: String) -> String {
        var remaining = lexicallyNormalizePath(rawPath).split(separator: "/").map(String.init)
        var resolvedComps: [String] = []
        var hops = 0
        let maxHops = 32

        while !remaining.isEmpty {
            let comp = remaining.removeFirst()
            if comp.isEmpty || comp == "." { continue }
            if comp == ".." {
                if !resolvedComps.isEmpty { resolvedComps.removeLast() }
                continue
            }

            let candidate = "/" + (resolvedComps + [comp]).joined(separator: "/")
            var st = stat()
            if Darwin.lstat(candidate, &st) == 0,
               (st.st_mode & S_IFMT) == S_IFLNK,
               hops < maxHops,
               let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate) {
                hops += 1
                let targetComps = target.split(separator: "/").map(String.init)
                if target.hasPrefix("/") {
                    resolvedComps.removeAll()
                }
                remaining.insert(contentsOf: targetComps, at: 0)
            } else {
                resolvedComps.append(comp)
            }
        }
        return "/" + resolvedComps.joined(separator: "/")
    }

    /// Resolves symlinks on the deepest existing ancestor of `rawPath` via POSIX `realpath`,
    /// then appends any non-existent trailing path components.
    public static func resolveDeepestExistingPath(_ rawPath: String) -> String {
        let normalized = lexicallyNormalizePath(rawPath)
        let comps = normalized.split(separator: "/").map(String.init)
        var tail: [String] = []
        var prefixCount = comps.count
        while prefixCount > 0 {
            let candidate = "/" + comps.prefix(prefixCount).joined(separator: "/")
            if let realPtr = Darwin.realpath(candidate, nil) {
                let realBase = String(cString: realPtr)
                Darwin.free(realPtr)
                if tail.isEmpty {
                    return realBase
                }
                let suffix = tail.reversed().joined(separator: "/")
                return realBase == "/" ? "/\(suffix)" : "\(realBase)/\(suffix)"
            }
            tail.append(comps[prefixCount - 1])
            prefixCount -= 1
        }
        return normalized
    }

    /// Resolves symlinks (including intermediate symlinks) and detects BOTH unmounted `/Volumes/<Name>`
    /// drives AND dangling symlinks (e.g. `~/Saves -> /Volumes/OfflineDrive/Saves`) so an unmounted or
    /// dangling symlink save root is ALWAYS reported as unavailable (NEVER empty!).
    public static func isTargetVolumeMounted(forPath rawPath: String) -> Bool {
        isTargetVolumeMountedImpl(forPath: rawPath, depth: 0)
    }

    internal static func lexicallyNormalizePath(_ rawPath: String) -> String {
        var stack: [Substring] = []
        for comp in rawPath.split(separator: "/") {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(comp)
            }
        }
        return "/" + stack.joined(separator: "/")
    }

    private static func isTargetVolumeMountedImpl(forPath rawPath: String, depth: Int) -> Bool {
        guard depth < 16 else { return false }
        let standardized = lexicallyNormalizePath(rawPath)
        if !checkRawPathMountPoint(standardized) {
            return false
        }

        // Walk existing components to catch any symlink pointing to an unmounted volume OR a dangling symlink.
        // Uses POSIX `realpath` + pure lexical normalization (never `URL(fileURLWithPath:)`, which rewrites `/private/var` back to `/var`).
        let comps = standardized.split(separator: "/").map(String.init)
        var cursor = ""
        for (index, comp) in comps.enumerated() {
            cursor += "/\(comp)"
            var st = stat()
            if Darwin.lstat(cursor, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    guard let linkDest = try? FileManager.default.destinationOfSymbolicLink(atPath: cursor) else {
                        return false
                    }
                    let expandedDest: String
                    if linkDest.hasPrefix("/") {
                        expandedDest = lexicallyNormalizePath(linkDest)
                    } else {
                        let parentComps = comps.prefix(index)
                        let parentStr = "/" + parentComps.joined(separator: "/")
                        expandedDest = lexicallyNormalizePath("\(parentStr)/\(linkDest)")
                    }
                    if !checkRawPathMountPoint(expandedDest) {
                        return false
                    }
                    guard let realPtr = Darwin.realpath(cursor, nil) else {
                        return false
                    }
                    let realResolved = String(cString: realPtr)
                    Darwin.free(realPtr)
                    if !checkRawPathMountPoint(realResolved) {
                        return false
                    }
                    let remaining = comps.dropFirst(index + 1).joined(separator: "/")
                    if !remaining.isEmpty {
                        let combined = realResolved.hasSuffix("/") ? "\(realResolved)\(remaining)" : "\(realResolved)/\(remaining)"
                        guard combined != standardized else { return true }
                        return isTargetVolumeMountedImpl(forPath: combined, depth: depth + 1)
                    }
                    return true
                }
            } else {
                break
            }
        }

        return true
    }

    private static func checkRawPathMountPoint(_ standardized: String) -> Bool {
        let comps = standardized.split(separator: "/").map(String.init)
        if comps.count >= 2 && comps[0] == "Volumes" {
            let mountPoint = "/Volumes/\(comps[1])"
            var mountStat = stat()
            guard Darwin.lstat(mountPoint, &mountStat) == 0 else {
                return false
            }
            if (mountStat.st_mode & S_IFMT) == S_IFLNK {
                let resolvedTarget = URL(fileURLWithPath: mountPoint).resolvingSymlinksInPath().path
                var targetStat = stat()
                return Darwin.lstat(resolvedTarget, &targetStat) == 0
            }
            var volumesStat = stat()
            guard Darwin.lstat("/Volumes", &volumesStat) == 0 else { return false }
            return mountStat.st_dev != volumesStat.st_dev
        }
        return true
    }

    /// Queries whether the volume backing `path` uses case-sensitive filenames (defaults to `false` on macOS APFS).
    public static func isVolumeCaseSensitive(forPath path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return (try? url.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames) ?? false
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
    /// and returns validated path components.
    public static func validatedRelativeComponents(_ relativePath: String) throws -> [String] {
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
        return components
    }

    /// Validates that `relativePath` is strictly relative, stays inside `canonicalRoot`,
    /// and traverses ZERO symlinks inside `canonicalRoot`.
    public static func validatedFileURL(relativePath: String, insideCanonicalRoot canonicalRoot: String) throws -> URL {
        let components = try validatedRelativeComponents(relativePath)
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

public struct FileSystemIdentity: Hashable, Sendable {
    public let dev: dev_t
    public let ino: ino_t

    public init(dev: dev_t, ino: ino_t) {
        self.dev = dev
        self.ino = ino
    }
}

/// Holds an open `O_RDONLY | O_DIRECTORY` file descriptor pinned to a verified save root directory
/// and performs ALL mutations (`openat`, `mkdirat`, `renameat`, `unlinkat`, `fstatat`) strictly relative
/// to that held descriptor so mount swaps, directory renames, or symlink swaps can NEVER redirect writes!
public final class HeldDirectoryDescriptor: @unchecked Sendable {
    public let fd: Int32
    public let expectedVolumeUUID: String
    public let canonicalPath: String
    public let rootIdentity: FileSystemIdentity
    private var isClosed = false
    private let lock = NSLock()

    /// Opens (and optionally creates) `path` walking EVERY component strictly from `/`
    /// via `openat(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW)` + `mkdirat` + `F_FULLFSYNC`.
    /// Kernel-enforces zero symlink traversal on EVERY parent AND leaf component, eliminating both
    /// parent-symlink swap races and any gap between missing-directory creation and descriptor opening.
    private static func openDirectoryNoFollow(
        path: String,
        createIfMissing: Bool,
        mode: mode_t
    ) throws -> (fd: Int32, didCreateLeafDirectory: Bool) {
        let normalized = DurableFileIO.lexicallyNormalizePath(path)
        let components = normalized.split(separator: "/").map(String.init)
        var curFD = Darwin.open("/", O_RDONLY | O_DIRECTORY)
        guard curFD >= 0 else {
            throw DurableIOError.openFailed(path: "/", errno: errno)
        }
        var didCreateAny = false
        var didCreateLeaf = false
        var createdParentsToSync: [(fd: Int32, path: String)] = []
        var prefix = ""

        do {
            for (idx, comp) in components.enumerated() {
                let isFinalComponent = (idx == components.count - 1)
                let parentPath = prefix.isEmpty ? "/" : prefix
                prefix += "/\(comp)"
                var nextFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if nextFD < 0 && errno == EACCES && !isFinalComponent {
                    // Allow traversing execute-only (`0111`) intermediate parent directories!
                    nextFD = Darwin.openat(curFD, comp, O_SEARCH | O_DIRECTORY | O_NOFOLLOW)
                }
                if nextFD >= 0 {
                    Darwin.close(curFD)
                    curFD = nextFD
                    continue
                }
                let openErr = errno
                if openErr == ELOOP {
                    throw DurableIOError.symlinkRejected(path: prefix)
                }
                if openErr == ENOTDIR {
                    var st = stat()
                    if Darwin.fstatat(curFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0,
                       (st.st_mode & S_IFMT) == S_IFLNK {
                        throw DurableIOError.symlinkRejected(path: prefix)
                    }
                    throw DurableIOError.openFailed(path: prefix, errno: ENOTDIR)
                }
                if openErr == ENOENT && createIfMissing {
                    let mkdirRes = Darwin.mkdirat(curFD, comp, mode)
                    if mkdirRes == 0 {
                        // Track `didCreateLeaf` separately from `didCreateAny`: creating a missing
                        // ancestor must NEVER skip `expectedInode` if another process created the
                        // final save root concurrently (`EEXIST` on the final component)!
                        didCreateAny = true
                        if isFinalComponent {
                            didCreateLeaf = true
                        }
                        let parentDup = Darwin.dup(curFD)
                        if parentDup >= 0 {
                            createdParentsToSync.append((parentDup, parentPath))
                        }
                    } else if errno != EEXIST {
                        throw DurableIOError.mkdirFailed(path: prefix, errno: errno)
                    }
                    var createdFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    if createdFD < 0 && errno == EACCES && !isFinalComponent {
                        createdFD = Darwin.openat(curFD, comp, O_SEARCH | O_DIRECTORY | O_NOFOLLOW)
                    }
                    guard createdFD >= 0 else {
                        let code = errno
                        if code == ELOOP {
                            throw DurableIOError.symlinkRejected(path: prefix)
                        }
                        if code == ENOTDIR {
                            var st = stat()
                            if Darwin.fstatat(curFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0,
                               (st.st_mode & S_IFMT) == S_IFLNK {
                                throw DurableIOError.symlinkRejected(path: prefix)
                            }
                        }
                        throw DurableIOError.openFailed(path: prefix, errno: code)
                    }
                    Darwin.close(curFD)
                    curFD = createdFD
                    continue
                }
                throw DurableIOError.openFailed(path: prefix, errno: openErr)
            }

            if didCreateAny {
                try DurableFileIO.fullFsync(fd: curFD, pathForError: normalized)
                for item in createdParentsToSync.reversed() {
                    try DurableFileIO.fullFsync(fd: item.fd, pathForError: item.path)
                }
            }
            for item in createdParentsToSync { Darwin.close(item.fd) }
            return (curFD, didCreateLeaf)
        } catch {
            for item in createdParentsToSync { Darwin.close(item.fd) }
            Darwin.close(curFD)
            throw error
        }
    }

    public init(
        directoryPath: String,
        expectedVolumeUUID requiredUUID: String? = nil,
        expectedInode requiredInode: ino_t? = nil,
        rejectSymlinks: Bool = false,
        createIfMissing: Bool = false,
        mode: mode_t = 0o755
    ) throws {
        guard DurableFileIO.isTargetVolumeMounted(forPath: directoryPath) else {
            throw DurableIOError.volumeUnmounted(path: directoryPath)
        }
        let openedFD: Int32
        let didCreateLeafDirectory: Bool
        if rejectSymlinks {
            let result = try Self.openDirectoryNoFollow(
                path: directoryPath,
                createIfMissing: createIfMissing,
                mode: mode
            )
            openedFD = result.fd
            didCreateLeafDirectory = result.didCreateLeafDirectory
        } else {
            let resolved = URL(fileURLWithPath: directoryPath).resolvingSymlinksInPath().standardizedFileURL.path
            if createIfMissing && !FileManager.default.fileExists(atPath: resolved) {
                try DurableFileIO.createDirectoryDurably(at: URL(fileURLWithPath: resolved, isDirectory: true), mode: mode)
                didCreateLeafDirectory = true
            } else {
                didCreateLeafDirectory = false
            }
            let fd = Darwin.open(resolved, O_RDONLY | O_DIRECTORY)
            guard fd >= 0 else {
                throw DurableIOError.openFailed(path: resolved, errno: errno)
            }
            openedFD = fd
        }

        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard Darwin.fcntl(openedFD, F_GETPATH, &pathBuf) == 0 else {
            let code = errno
            Darwin.close(openedFD)
            throw DurableIOError.openFailed(path: directoryPath, errno: code)
        }
        let actualPath = Self.decodePathBuffer(pathBuf)

        var st = stat()
        guard Darwin.fstat(openedFD, &st) == 0 else {
            let code = errno
            Darwin.close(openedFD)
            throw DurableIOError.openFailed(path: actualPath, errno: code)
        }

        // Cross-remount verification compares `volumeUUID` + `st_ino` (never `st_dev`, which macOS
        // reassigns dynamically whenever an external APFS/ExFAT volume remounts!).
        // Skip the old-inode check ONLY when OUR `mkdirat` freshly created the final save root.
        if let requiredInode, !didCreateLeafDirectory, st.st_ino != requiredInode {
            Darwin.close(openedFD)
            throw DurableIOError.directoryIdentityChanged(path: actualPath)
        }

        do {
            let uuid = try DurableFileIO.nonNilVolumeUUID(forExistingPath: actualPath)
            if let requiredUUID, uuid != requiredUUID {
                throw DurableIOError.missingVolumeUUID(path: actualPath)
            }
            self.fd = openedFD
            self.canonicalPath = actualPath
            self.expectedVolumeUUID = uuid
            self.rootIdentity = FileSystemIdentity(dev: st.st_dev, ino: st.st_ino)
        } catch {
            Darwin.close(openedFD)
            throw error
        }
    }

    /// Re-verifies that the held FD still resolves to the exact same canonical path, `(st_dev, st_ino)`,
    /// and non-nil `volumeUUID` (detecting volume swaps AND directory renames/replacements on the same volume!).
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
        guard currentPath == canonicalPath else {
            throw DurableIOError.directoryIdentityChanged(path: currentPath)
        }
        var pathStat = stat()
        guard Darwin.lstat(canonicalPath, &pathStat) == 0,
              pathStat.st_dev == rootIdentity.dev,
              pathStat.st_ino == rootIdentity.ino else {
            throw DurableIOError.directoryIdentityChanged(path: canonicalPath)
        }
        let currentUUID = try DurableFileIO.nonNilVolumeUUID(forExistingPath: currentPath)
        guard currentUUID == expectedVolumeUUID else {
            throw DurableIOError.missingVolumeUUID(path: currentPath)
        }
    }

    /// Resolves the `(st_dev, st_ino)` identity of an existing file strictly relative to `self.fd`
    /// via `openat(..., O_NOFOLLOW)` + `fstatat(..., AT_SYMLINK_NOFOLLOW)`. Handles case-insensitive APFS accurately!
    public func fileIdentity(forRelativePath relativePath: String) throws -> FileSystemIdentity? {
        let components = try DurableFileIO.validatedRelativeComponents(relativePath)
        let dirComponents = Array(components.dropLast())
        let fileName = components.last!
        guard let parentFD = try openParentDirectory(dirComponents, createIfMissing: false) else {
            return nil
        }
        defer { if parentFD != fd { Darwin.close(parentFD) } }
        var st = stat()
        guard Darwin.fstatat(parentFD, fileName, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)")
        }
        return FileSystemIdentity(dev: st.st_dev, ino: st.st_ino)
    }

    /// Enumerates regular files strictly relative to `self.fd` using `fdopendir` + `fstatat(..., AT_SYMLINK_NOFOLLOW)`
    /// + `openat(..., O_RDONLY | O_DIRECTORY | O_NOFOLLOW)` (never re-resolving paths or following symlinks),
    /// rejecting evicted `.icloud` placeholders matching `globPatterns` before returning sorted relative paths.
    public func enumerateSafeFiles(
        globPatterns: [String],
        globMatcher: (_ relativePath: String, _ pattern: String, _ caseInsensitive: Bool) -> Bool
    ) throws -> [String] {
        try verifyVolumeUnchanged()
        let caseInsensitive = !DurableFileIO.isVolumeCaseSensitive(forPath: canonicalPath)
        var out: [String] = []

        func walk(dirFD: Int32, relPrefix: String) throws {
            let dirPath = relPrefix.isEmpty ? canonicalPath : "\(canonicalPath)/\(relPrefix)"
            // Open an independent directory FD (`openat(dirFD, ".", ...)`) so repeated calls never
            // share `self.fd`'s seek offset, and rewind explicitly before reading.
            let streamFD = Darwin.openat(dirFD, ".", O_RDONLY | O_DIRECTORY)
            guard streamFD >= 0 else {
                throw DurableIOError.openFailed(path: dirPath, errno: errno)
            }
            guard let dir = Darwin.fdopendir(streamFD) else {
                let code = errno
                Darwin.close(streamFD)
                throw DurableIOError.openFailed(path: dirPath, errno: code)
            }
            defer { Darwin.closedir(dir) }
            Darwin.rewinddir(dir)

            while true {
                errno = 0
                guard let entryPtr = Darwin.readdir(dir) else {
                    let readErr = errno
                    if readErr != 0 {
                        throw DurableIOError.openFailed(path: dirPath, errno: readErr)
                    }
                    break
                }
                let nameLen = Int(entryPtr.pointee.d_namlen)
                let name = withUnsafeBytes(of: &entryPtr.pointee.d_name) { raw in
                    String(decoding: raw.prefix(nameLen), as: UTF8.self)
                }
                if name == "." || name == ".." || name == ".DS_Store"
                    || name.hasPrefix(".lar-restore-tmp-") || name.hasPrefix(".lar-tmp-") {
                    continue
                }
                let relPath = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"

                // Detect evicted iCloud placeholder `.<logicalName>.icloud` BEFORE glob filtering!
                if name.hasPrefix(".") && name.hasSuffix(".icloud") && name.count > 8 {
                    let logicalName = String(name.dropFirst(1).dropLast(7))
                    let logicalRel = relPrefix.isEmpty ? logicalName : "\(relPrefix)/\(logicalName)"
                    if globPatterns.isEmpty || globPatterns.contains(where: { globMatcher(logicalRel, $0, caseInsensitive) }) {
                        throw DurableIOError.iCloudNotDownloaded(path: "\(canonicalPath)/\(relPath)")
                    }
                    continue
                }

                var st = stat()
                if Darwin.fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
                    let statErr = errno
                    if statErr == ENOENT { continue }
                    throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relPath)", errno: statErr)
                }
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    continue
                }
                if fileType == S_IFDIR {
                    let subFD = Darwin.openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard subFD >= 0 else {
                        if errno == ELOOP { continue }
                        throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relPath)", errno: errno)
                    }
                    defer { Darwin.close(subFD) }
                    try walk(dirFD: subFD, relPrefix: relPath)
                } else if fileType == S_IFREG {
                    if !globPatterns.isEmpty,
                       !globPatterns.contains(where: { globMatcher(relPath, $0, caseInsensitive) }) {
                        continue
                    }
                    out.append(relPath)
                }
            }
        }

        try walk(dirFD: fd, relPrefix: "")
        return out.sorted()
    }

    /// Returns `(size, modifiedAt)` for a regular file strictly relative to `self.fd` via `fstatat(..., AT_SYMLINK_NOFOLLOW)`.
    public func regularFileSizeAndMtime(relativePath: String) throws -> (size: Int64, modifiedAt: Double)? {
        let components = try DurableFileIO.validatedRelativeComponents(relativePath)
        let dirComponents = Array(components.dropLast())
        let fileName = components.last!
        guard let parentFD = try openParentDirectory(dirComponents, createIfMissing: false) else {
            return nil
        }
        defer { if parentFD != fd { Darwin.close(parentFD) } }
        var st = stat()
        guard Darwin.fstatat(parentFD, fileName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        return (Int64(st.st_size), mtime)
    }

    /// Reads a regular file strictly relative to `self.fd` via `openat(..., O_RDONLY | O_NOFOLLOW | O_NONBLOCK)`
    /// (preventing FIFO open hangs before `fstat` verifies `S_IFREG`, verifying volume identity, and checking
    /// sibling `.icloud` + materialized local status).
    public func readRegularFileData(relativePath: String) throws -> (data: Data, modifiedAt: Double, posixPermissions: UInt16) {
        try verifyVolumeUnchanged()
        let components = try DurableFileIO.validatedRelativeComponents(relativePath)
        let dirComponents = Array(components.dropLast())
        let fileName = components.last!
        guard let parentFD = try openParentDirectory(dirComponents, createIfMissing: false) else {
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: ENOENT)
        }
        defer { if parentFD != fd { Darwin.close(parentFD) } }

        var stubStat = stat()
        if Darwin.fstatat(parentFD, ".\(fileName).icloud", &stubStat, AT_SYMLINK_NOFOLLOW) == 0 {
            throw DurableIOError.iCloudNotDownloaded(path: "\(canonicalPath)/\(relativePath)")
        }

        let fileFD = Darwin.openat(parentFD, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fileFD >= 0 else {
            if errno == ELOOP { throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)") }
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        defer { Darwin.close(fileFD) }

        var st = stat()
        guard Darwin.fstat(fileFD, &st) == 0 else {
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: EINVAL)
        }
        _ = Darwin.fcntl(fileFD, F_SETFL, 0)

        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if Darwin.fcntl(fileFD, F_GETPATH, &pathBuf) == 0 {
            let actualFilePath = Self.decodePathBuffer(pathBuf)
            try DurableFileIO.assertLocalAndMaterialized(at: URL(fileURLWithPath: actualFilePath))
        }

        var data = Data()
        if st.st_size > 0 && st.st_size < Int64(Int.max) {
            data.reserveCapacity(Int(st.st_size))
        }
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.read(fileFD, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
            }
            if n == 0 { break }
            data.append(contentsOf: buf[0..<n])
        }
        let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let perms = UInt16(st.st_mode & 0o777)
        return (data, mtime, perms)
    }

    /// Reads SHA-256 of an existing regular file strictly relative to `self.fd` via `openat(..., O_NOFOLLOW | O_NONBLOCK)`.
    public func sha256OfFile(relativePath: String) throws -> String? {
        let components = try DurableFileIO.validatedRelativeComponents(relativePath)
        let dirComponents = Array(components.dropLast())
        let fileName = components.last!
        guard let parentFD = try openParentDirectory(dirComponents, createIfMissing: false) else {
            return nil
        }
        defer { if parentFD != fd { Darwin.close(parentFD) } }
        let fileFD = Darwin.openat(parentFD, fileName, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fileFD >= 0 else {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)") }
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        defer { Darwin.close(fileFD) }
        var st = stat()
        guard Darwin.fstat(fileFD, &st) == 0 else {
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: EINVAL)
        }
        _ = Darwin.fcntl(fileFD, F_SETFL, 0)
        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.read(fileFD, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
            }
            if n == 0 { break }
            hasher.update(data: buf[0..<n])
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Writes `data` strictly relative to `self.fd` using `openat`/`mkdirat`/`renameat`,
    /// calling `F_FULLFSYNC` on the written file AND every modified/created parent directory!
    public func writeFileAtomicallyDurable(relativePath: String, data: Data, mode: mode_t) throws {
        try verifyVolumeUnchanged()
        let components = try DurableFileIO.validatedRelativeComponents(relativePath)
        let dirComponents = Array(components.dropLast())
        let fileName = components.last!

        let (parentFD, createdFDs) = try openParentDirectoryCollectingCreated(dirComponents)
        defer {
            for cfd in createdFDs { Darwin.close(cfd) }
            if parentFD != fd { Darwin.close(parentFD) }
        }

        // Reject if destination itself is an existing symlink
        var existingSt = stat()
        if Darwin.fstatat(parentFD, fileName, &existingSt, AT_SYMLINK_NOFOLLOW) == 0,
           (existingSt.st_mode & S_IFMT) == S_IFLNK {
            throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)")
        }

        let tmpName = ".lar-restore-tmp-\(UUID().uuidString.lowercased())"
        let tmpFD = Darwin.openat(parentFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard tmpFD >= 0 else {
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        var tmpClosed = false
        defer { if !tmpClosed { Darwin.close(tmpFD) } }

        do {
            try DurableFileIO.writeAllBytes(data, toFD: tmpFD, pathForError: "\(canonicalPath)/\(relativePath)")
            _ = Darwin.fchmod(tmpFD, mode)
            try DurableFileIO.fullFsync(fd: tmpFD, pathForError: "\(canonicalPath)/\(relativePath)")
            Darwin.close(tmpFD)
            tmpClosed = true

            if Darwin.renameat(parentFD, tmpName, parentFD, fileName) != 0 {
                let code = errno
                _ = Darwin.unlinkat(parentFD, tmpName, 0)
                throw DurableIOError.renameFailed(from: tmpName, to: "\(canonicalPath)/\(relativePath)", errno: code)
            }
            // Flush parent directory AND every newly created ancestor directory!
            try DurableFileIO.fullFsync(fd: parentFD, pathForError: "\(canonicalPath)/\(dirComponents.joined(separator: "/"))")
            for cfd in createdFDs.reversed() {
                try DurableFileIO.fullFsync(fd: cfd, pathForError: canonicalPath)
            }
        } catch {
            _ = Darwin.unlinkat(parentFD, tmpName, 0)
            throw error
        }
    }

    /// Unlinks an existing file strictly relative to `self.fd` via `unlinkat` and `F_FULLFSYNC`s its parent directory!
    @discardableResult
    public func unlinkFileDurable(relativePath: String) throws -> Bool {
        try verifyVolumeUnchanged()
        let components = try DurableFileIO.validatedRelativeComponents(relativePath)
        let dirComponents = Array(components.dropLast())
        let fileName = components.last!

        guard let parentFD = try openParentDirectory(dirComponents, createIfMissing: false) else {
            return false
        }
        defer { if parentFD != fd { Darwin.close(parentFD) } }

        var st = stat()
        if Darwin.fstatat(parentFD, fileName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw DurableIOError.unlinkFailed(path: "\(canonicalPath)/\(relativePath)", errno: errno)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(relativePath)")
        }

        if Darwin.unlinkat(parentFD, fileName, 0) != 0 {
            let code = errno
            if code == ENOENT { return false }
            throw DurableIOError.unlinkFailed(path: "\(canonicalPath)/\(relativePath)", errno: code)
        }
        try DurableFileIO.fullFsync(fd: parentFD, pathForError: "\(canonicalPath)/\(dirComponents.joined(separator: "/"))")
        return true
    }

    /// Recursively sweeps any leftover `.lar-restore-tmp-*` files strictly inside `self.fd` using `openat`/`unlinkat`.
    public func sweepTempFilesRecursively() {
        func sweep(dirFD: Int32) {
            let streamFD = Darwin.openat(dirFD, ".", O_RDONLY | O_DIRECTORY)
            guard streamFD >= 0, let dir = Darwin.fdopendir(streamFD) else {
                if streamFD >= 0 { Darwin.close(streamFD) }
                return
            }
            defer { Darwin.closedir(dir) }
            Darwin.rewinddir(dir)
            var modified = false
            while let entryPtr = Darwin.readdir(dir) {
                let nameLen = Int(entryPtr.pointee.d_namlen)
                let name = withUnsafeBytes(of: &entryPtr.pointee.d_name) { raw in
                    String(decoding: raw.prefix(nameLen), as: UTF8.self)
                }
                if name == "." || name == ".." { continue }
                var st = stat()
                guard Darwin.fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFREG && name.hasPrefix(".lar-restore-tmp-") {
                    if Darwin.unlinkat(dirFD, name, 0) == 0 { modified = true }
                } else if mode == S_IFDIR {
                    let subFD = Darwin.openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    if subFD >= 0 {
                        sweep(dirFD: subFD)
                        Darwin.close(subFD)
                    }
                }
            }
            if modified {
                try? DurableFileIO.fullFsync(fd: dirFD, pathForError: canonicalPath)
            }
        }
        sweep(dirFD: fd)
    }

    private func openParentDirectory(_ dirComponents: [String], createIfMissing: Bool) throws -> Int32? {
        var curFD = fd
        for comp in dirComponents {
            let nextFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if nextFD >= 0 {
                if curFD != fd { Darwin.close(curFD) }
                curFD = nextFD
                continue
            }
            let code = errno
            if code == ELOOP {
                if curFD != fd { Darwin.close(curFD) }
                throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(comp)")
            }
            if code == ENOTDIR {
                var st = stat()
                let isLink = Darwin.fstatat(curFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0
                    && (st.st_mode & S_IFMT) == S_IFLNK
                if curFD != fd { Darwin.close(curFD) }
                if isLink {
                    throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(comp)")
                }
                throw DurableIOError.openFailed(path: "\(canonicalPath)/\(comp)", errno: ENOTDIR)
            }
            if code == ENOENT && !createIfMissing {
                if curFD != fd { Darwin.close(curFD) }
                return nil
            }
            if curFD != fd { Darwin.close(curFD) }
            throw DurableIOError.openFailed(path: "\(canonicalPath)/\(comp)", errno: code)
        }
        return curFD
    }

    private func openParentDirectoryCollectingCreated(_ dirComponents: [String]) throws -> (parentFD: Int32, parentFDsToSync: [Int32]) {
        var curFD = fd
        var toSync: [Int32] = []
        do {
            for comp in dirComponents {
                let existingFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                if existingFD >= 0 {
                    if curFD != fd { Darwin.close(curFD) }
                    curFD = existingFD
                    continue
                }
                let openErr = errno
                if openErr == ELOOP {
                    throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(comp)")
                }
                if openErr == ENOTDIR {
                    var st = stat()
                    if Darwin.fstatat(curFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0,
                       (st.st_mode & S_IFMT) == S_IFLNK {
                        throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(comp)")
                    }
                    throw DurableIOError.openFailed(path: "\(canonicalPath)/\(comp)", errno: ENOTDIR)
                }
                if openErr == ENOENT {
                    if Darwin.mkdirat(curFD, comp, 0o755) != 0 && errno != EEXIST {
                        throw DurableIOError.mkdirFailed(path: "\(canonicalPath)/\(comp)", errno: errno)
                    }
                    // Keep a dup of curFD so its newly added dir entry gets F_FULLFSYNC'd!
                    let parentDup = Darwin.dup(curFD)
                    if parentDup >= 0 { toSync.append(parentDup) }
                    let createdFD = Darwin.openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    guard createdFD >= 0 else {
                        let code = errno
                        if code == ELOOP { throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(comp)") }
                        if code == ENOTDIR {
                            var st = stat()
                            if Darwin.fstatat(curFD, comp, &st, AT_SYMLINK_NOFOLLOW) == 0,
                               (st.st_mode & S_IFMT) == S_IFLNK {
                                throw DurableIOError.symlinkRejected(path: "\(canonicalPath)/\(comp)")
                            }
                        }
                        throw DurableIOError.openFailed(path: "\(canonicalPath)/\(comp)", errno: code)
                    }
                    if curFD != fd { Darwin.close(curFD) }
                    curFD = createdFD
                    continue
                }
                throw DurableIOError.openFailed(path: "\(canonicalPath)/\(comp)", errno: openErr)
            }
            return (curFD, toSync)
        } catch {
            for f in toSync { Darwin.close(f) }
            if curFD != fd { Darwin.close(curFD) }
            throw error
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

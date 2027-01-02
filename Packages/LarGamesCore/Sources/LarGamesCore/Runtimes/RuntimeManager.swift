import CryptoKit
import Darwin
import Foundation

/// Per-binary signature & entitlement requirement for signed runtime bundles (e.g. `bin/wine` carries
/// Apple restricted FEX entitlements while `bin/wineserver` and `lsteamclient.so` carry Team ID signatures only).
public struct RequiredCodeSignBinary: Codable, Sendable, Equatable {
    public let path: String
    public let requiredEntitlements: [String]

    public init(path: String, requiredEntitlements: [String] = []) {
        self.path = path
        self.requiredEntitlements = requiredEntitlements
    }
}

public struct RuntimeCatalogEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let version: String
    public let displayName: String
    public let downloadURL: String?
    public let sha256: String?
    public let requiredCodeSignBinaries: [RequiredCodeSignBinary]
    public let expectedTeamID: String?
    public let notes: String

    public init(
        id: String,
        version: String,
        displayName: String,
        downloadURL: String? = nil,
        sha256: String? = nil,
        requiredCodeSignBinaries: [RequiredCodeSignBinary] = [],
        expectedTeamID: String? = nil,
        notes: String
    ) {
        self.id = id
        self.version = version
        self.displayName = displayName
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.requiredCodeSignBinaries = requiredCodeSignBinaries
        self.expectedTeamID = expectedTeamID
        self.notes = notes
    }
}

public struct DetectedRuntimeSummary: Sendable, Equatable, Identifiable {
    public var id: String { runnerID.rawValue }
    public let runnerID: RunnerID
    public let displayName: String
    public let status: RuntimeStatus
    public let detail: String
    public let canRollback: Bool

    public init(
        runnerID: RunnerID,
        displayName: String,
        status: RuntimeStatus,
        detail: String,
        canRollback: Bool = false
    ) {
        self.runnerID = runnerID
        self.displayName = displayName
        self.status = status
        self.detail = detail
        self.canRollback = canRollback
    }
}

public enum RuntimeManagerError: Error, LocalizedError, Sendable, Equatable {
    case hashMismatch(expected: String, actual: String)
    case unsafeArchiveEntry(String)
    case extractionFailed(String)
    case downloadFailed(String)
    case codeSignatureInvalid(String)
    case runtimeInUse(String)
    case noPreviousVersion(String)
    case invalidDownloadURL(String)
    case invalidIdentifier(String)

    public var errorDescription: String? {
        switch self {
        case .hashMismatch, .codeSignatureInvalid, .invalidDownloadURL:
            return "The download couldn't be verified, so it wasn't installed."
        case .unsafeArchiveEntry:
            return "This file path isn't safe, so the action was cancelled."
        case .extractionFailed:
            return "Couldn't unpack the downloaded runtime. Try again."
        case let .downloadFailed(msg):
            return msg
        case .runtimeInUse:
            return "Close any running game using this runtime before making changes."
        case .noPreviousVersion:
            return "No previous version is available to roll back to."
        case .invalidIdentifier:
            return "That runtime version isn't valid."
        }
    }
}

/// Shared component-walking symlink confinement verifier defeating multi-hop and dangling symlink escapes.
public enum PathConfinement: Sendable {
    private static let maxSymlinkHops = 32

    /// Returns `true` ONLY if following `rawTarget` starting from `linkURL`'s parent directory
    /// (recursively expanding every intermediate symlink up to `maxSymlinkHops` even when trailing
    /// path components do not exist on disk) stays strictly within `canonicalRoot` at every step.
    public static func isSymlinkContained(
        linkURL: URL,
        rawTarget: String,
        inside canonicalRoot: URL
    ) -> Bool {
        let fm = FileManager.default
        let rootPath = canonicalRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        guard !rawTarget.isEmpty, !rawTarget.hasPrefix("/") else {
            return false
        }

        let parentPath = linkURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        guard parentPath == rootPath || parentPath.hasPrefix(rootPrefix) else {
            return false
        }

        var currentPath = parentPath
        var pendingComponents = rawTarget.split(separator: "/").map(String.init)
        var hops = 0

        while !pendingComponents.isEmpty {
            let comp = pendingComponents.removeFirst()
            if comp.isEmpty || comp == "." {
                continue
            }
            if comp == ".." {
                if currentPath == rootPath {
                    return false
                }
                let nextPath = URL(fileURLWithPath: currentPath).deletingLastPathComponent().standardizedFileURL.path
                guard nextPath == rootPath || nextPath.hasPrefix(rootPrefix) else {
                    return false
                }
                currentPath = nextPath
                continue
            }

            let candidatePath = URL(fileURLWithPath: currentPath).appendingPathComponent(comp).standardizedFileURL.path
            guard candidatePath == rootPath || candidatePath.hasPrefix(rootPrefix) else {
                return false
            }

            // Check with `lstat` (via `attributesOfItem`) whether `candidatePath` is an existing symlink.
            if let attrs = try? fm.attributesOfItem(atPath: candidatePath),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                hops += 1
                guard hops <= maxSymlinkHops else {
                    return false
                }
                guard let nestedDest = try? fm.destinationOfSymbolicLink(atPath: candidatePath),
                      !nestedDest.isEmpty,
                      !nestedDest.hasPrefix("/")
                else {
                    return false
                }
                let nestedComps = nestedDest.split(separator: "/").map(String.init)
                pendingComponents.insert(contentsOf: nestedComps, at: 0)
                // Stay in `currentPath` because relative symlink targets resolve from the symlink's parent!
            } else {
                currentPath = candidatePath
            }
        }

        return currentPath == rootPath || currentPath.hasPrefix(rootPrefix)
    }

    /// Returns `true` ONLY when `url` (after resolving all symlinks and standardizing) is equal to
    /// or strictly inside `canonicalRoot`.
    public static func isContained(_ url: URL, inside canonicalRoot: URL) -> Bool {
        let rootPath = canonicalRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        let targetPath = url.resolvingSymlinksInPath().standardizedFileURL.path
        return targetPath == rootPath || targetPath.hasPrefix(rootPrefix)
    }
}

public struct CodeSignCheckResult: Sendable, Equatable {
    public let isValid: Bool
    public let teamID: String?
    public let entitlements: Set<String>
    public let detail: String

    public init(isValid: Bool, teamID: String?, entitlements: Set<String>, detail: String) {
        self.isValid = isValid
        self.teamID = teamID
        self.entitlements = entitlements
        self.detail = detail
    }
}

public protocol CodeSignVerifying: Sendable {
    func verifyBinary(
        atPath path: String,
        expectedTeamID: String?,
        requiredEntitlements: [String]
    ) async -> CodeSignCheckResult
}

/// Verifies macOS code signatures, Developer ID certificate chain / Team ID (`-R`), and XML plist
/// entitlements directly via `/usr/bin/codesign` without ever modifying or re-signing binaries.
public struct SystemCodeSignVerifier: CodeSignVerifying, Sendable {
    public init() {}

    public func verifyBinary(
        atPath path: String,
        expectedTeamID: String?,
        requiredEntitlements: [String]
    ) async -> CodeSignCheckResult {
        await Task.detached(priority: .utility) {
            let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            guard FileManager.default.fileExists(atPath: resolvedPath) else {
                return CodeSignCheckResult(
                    isValid: false,
                    teamID: nil,
                    entitlements: [],
                    detail: "Binary not found at \(resolvedPath)"
                )
            }

            // Defeat ad-hoc `--team-identifier` spoofing by enforcing an Apple-anchored certificate requirement!
            var verifyArgs = ["--verify", "--strict"]
            if let expectedTeamID {
                let sanitized = expectedTeamID.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                guard !sanitized.isEmpty, sanitized == expectedTeamID else {
                    return CodeSignCheckResult(
                        isValid: false,
                        teamID: nil,
                        entitlements: [],
                        detail: "Invalid expected Team ID format."
                    )
                }
                verifyArgs.append(contentsOf: [
                    "-R=anchor apple generic and certificate leaf[subject.OU] = \"\(sanitized)\"",
                ])
            }
            verifyArgs.append(resolvedPath)

            let verifyOut = Self.runCodesign(verifyArgs)
            guard verifyOut.exitCode == 0 else {
                let detail = verifyOut.stderr.isEmpty
                    ? "codesign --verify failed (\(verifyOut.exitCode))"
                    : verifyOut.stderr
                return CodeSignCheckResult(
                    isValid: false,
                    teamID: nil,
                    entitlements: [],
                    detail: detail
                )
            }

            let infoOut = Self.runCodesign(["-dvv", resolvedPath])
            let combinedInfo = infoOut.stdout + "\n" + infoOut.stderr
            let teamID = Self.parseTeamID(from: combinedInfo)

            if let expectedTeamID, teamID != expectedTeamID {
                return CodeSignCheckResult(
                    isValid: false,
                    teamID: teamID,
                    entitlements: [],
                    detail: "Team ID mismatch: expected \(expectedTeamID), got \(teamID ?? "none")."
                )
            }

            var foundEntitlements: Set<String> = []
            if !requiredEntitlements.isEmpty {
                let entOut = Self.runCodesign(["-d", "--entitlements", "-", "--xml", resolvedPath])
                guard entOut.exitCode == 0 else {
                    return CodeSignCheckResult(
                        isValid: false,
                        teamID: teamID,
                        entitlements: [],
                        detail: "Could not read entitlements (\(entOut.exitCode)): \(entOut.stderr)"
                    )
                }
                guard let plistData = entOut.stdout.data(using: .utf8),
                      !plistData.isEmpty,
                      let plistObj = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
                      let dict = plistObj as? [String: Any]
                else {
                    return CodeSignCheckResult(
                        isValid: false,
                        teamID: teamID,
                        entitlements: [],
                        detail: "Binary does not carry a valid XML entitlements plist."
                    )
                }

                for key in requiredEntitlements {
                    if let flag = dict[key] as? Bool, flag == true {
                        foundEntitlements.insert(key)
                    }
                }
                let missing = requiredEntitlements.filter { !foundEntitlements.contains($0) }
                if !missing.isEmpty {
                    return CodeSignCheckResult(
                        isValid: false,
                        teamID: teamID,
                        entitlements: foundEntitlements,
                        detail: "Missing required Apple entitlements: \(missing.joined(separator: ", "))."
                    )
                }
            }

            return CodeSignCheckResult(
                isValid: true,
                teamID: teamID,
                entitlements: foundEntitlements,
                detail: "Verified signed binary\(teamID.map { " (Team \($0))" } ?? "")."
            )
        }.value
    }

    private static func runCodesign(_ args: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = args
        return ProcessPipeReader.runAndDrain(proc)
    }

    private static func parseTeamID(from text: String) -> String? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("TeamIdentifier=") {
                let value = String(trimmed.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                return value == "not set" ? nil : value
            }
        }
        return nil
    }
}

/// Drains `stdout` and `stderr` pipes concurrently before `waitUntilExit()` to eliminate 64 KB pipe deadlocks.
enum ProcessPipeReader: Sendable {
    static func runAndDrain(_ proc: Process) -> (exitCode: Int32, stdout: String, stderr: String) {
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        final class Box: @unchecked Sendable {
            var outData = Data()
            var errData = Data()
        }
        let box = Box()

        do {
            try proc.run()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                box.outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                box.errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.wait()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(data: box.outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                String(data: box.errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}

/// Manages runtime discovery, binary signature verification, SHA-256 verified staging, zip-slip–safe extraction,
/// reference-counted active-session pinning, and atomic `current` / `previous` rollback (`docs/ARCHITECTURE.md` §3).
public actor RuntimeManager {
    public static let protiumRuntimeDefaultPath = "/Applications/Protium.app/Contents/SharedSupport/runtime"
    public static let protiumExpectedTeamID = "922Z3D8FB9"
    public static let protiumRequiredEntitlements = [
        "com.apple.developer.cross-architecture-support",
        "com.apple.security.custom-x18-abi-toggle",
    ]

    public private(set) var paths: LarGamesPaths
    public let hostCapabilities: HostCapabilities
    private let codeSignVerifier: any CodeSignVerifying
    private let protiumRuntimeOverridePath: String?
    private let applicationsDirectory: URL
    private let explicitRetroArchCoresDirectory: URL?
    /// Reference-counted active-session pins: canonical runtime path -> set of owning sessionIDs.
    private var pinnedSessionsByPath: [String: Set<String>] = [:]

    /// Trusted bundled catalog shipped inside the Developer ID–signed app bundle (never unsigned remote JSON).
    public static let bundledCatalog: [RuntimeCatalogEntry] = [
        RuntimeCatalogEntry(
            id: "proton-arm64",
            version: "protium-signed",
            displayName: "Windows Runtime",
            requiredCodeSignBinaries: [
                RequiredCodeSignBinary(path: "Protium.app/Contents/SharedSupport/runtime/bin/wine", requiredEntitlements: protiumRequiredEntitlements),
                RequiredCodeSignBinary(path: "Protium.app/Contents/SharedSupport/runtime/bin/wineserver", requiredEntitlements: []),
                RequiredCodeSignBinary(path: "Protium.app/Contents/SharedSupport/runtime/lib/wine/aarch64-unix/lsteamclient.so", requiredEntitlements: []),
            ],
            expectedTeamID: protiumExpectedTeamID,
            notes: "Signed Windows compatibility runtime (Protium) for Apple silicon (requires macOS 27+)."
        ),
        RuntimeCatalogEntry(
            id: "depotdownloader-arm64",
            version: "3.4.0",
            displayName: "Windows Steam Downloader",
            notes: "Downloads Windows Steam games directly inside Lar Games."
        ),
        RuntimeCatalogEntry(
            id: "retroarch",
            version: "local",
            displayName: "RetroArch",
            notes: "Multi-console emulator for classic systems."
        ),
        RuntimeCatalogEntry(
            id: "ppsspp",
            version: "local",
            displayName: "PPSSPP",
            notes: "PlayStation Portable emulator."
        ),
        RuntimeCatalogEntry(
            id: "dolphin",
            version: "local",
            displayName: "Dolphin",
            notes: "GameCube and Wii emulator."
        ),
        RuntimeCatalogEntry(
            id: "switch-metal",
            version: "local",
            displayName: "Switch Emulator",
            notes: "Nintendo Switch 1 & 2 emulator (MacGlantine) for Apple silicon."
        ),
    ]

    public init(
        paths: LarGamesPaths = .defaultLocal(),
        hostCapabilities: HostCapabilities = .current,
        codeSignVerifier: any CodeSignVerifying = SystemCodeSignVerifier(),
        protiumRuntimeOverridePath: String? = nil,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        retroArchCoresDirectory: URL? = nil
    ) {
        self.paths = paths
        self.hostCapabilities = hostCapabilities
        self.codeSignVerifier = codeSignVerifier
        self.protiumRuntimeOverridePath = protiumRuntimeOverridePath
        self.applicationsDirectory = applicationsDirectory
        self.explicitRetroArchCoresDirectory = retroArchCoresDirectory
    }

    public func updatePaths(_ newPaths: LarGamesPaths) {
        self.paths = newPaths
    }

    /// Returns the anchored RetroArch cores directory, rejecting symlinked `Cores/` parent directories
    /// or roots escaping `storageAnchorRoot`.
    public func anchoredRetroArchCoresDirectory() throws -> URL {
        let fm = FileManager.default
        let dir = effectiveRetroArchCoresDirectory()
        if explicitRetroArchCoresDirectory == nil {
            guard paths.isStorageRootAvailable else {
                throw RuntimeManagerError.downloadFailed("Your storage location isn't available. Reconnect the drive or choose another location before installing emulator cores.")
            }
            if fm.fileExists(atPath: dir.path) || !Self.isRealNonSymlinkEntry(at: dir, fileManager: fm) {
                guard isDirectoryAnchored(dir, fileManager: fm) else {
                    throw RuntimeManagerError.unsafeArchiveEntry("Emulator cores directory escapes the configured storage root.")
                }
            } else {
                let parent = dir.deletingLastPathComponent()
                guard isDirectoryAnchored(parent, fileManager: fm) else {
                    throw RuntimeManagerError.unsafeArchiveEntry("Emulator cores parent directory escapes the configured storage root.")
                }
            }
        }
        return dir
    }

    /// Removes orphaned `.staging/<uuid>` directories left behind if the app quit mid-install.
    public func sweepStaleStagingDirectories() {
        let fm = FileManager.default
        guard paths.isCustomRuntimesRootAvailable,
              isDirectoryAnchored(paths.runtimesDirectory, fileManager: fm) else { return }
        let stagingParent = paths.runtimesDirectory.appendingPathComponent(".staging", isDirectory: true)
        guard isDirectoryAnchored(stagingParent, fileManager: fm),
              let entries = try? fm.contentsOfDirectory(at: stagingParent, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            if !isRuntimePathPinned(entry.path) {
                try? fm.removeItem(at: entry)
            }
        }
    }

    /// Prunes old managed runtime versions for `runtimeID` while keeping both `current` and `previous`
    /// (plus any version pinned by an active game session) so rollback stays available without stranding disk space.
    public func pruneVersionsOlderThanPrevious(runtimeID: String) throws {
        try Self.validateSafePathSegment(runtimeID)
        let fm = FileManager.default
        guard isDirectoryAnchored(paths.runtimesDirectory, fileManager: fm) else { return }
        let runtimeRoot = paths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        guard isDirectoryAnchored(runtimeRoot, fileManager: fm) else { return }
        let currentTarget = try? fm.destinationOfSymbolicLink(atPath: runtimeRoot.appendingPathComponent("current").path)
        let previousTarget = try? fm.destinationOfSymbolicLink(atPath: runtimeRoot.appendingPathComponent("previous").path)
        let keepNames: Set<String> = Set(["current", "previous", currentTarget, previousTarget].compactMap { $0 })
        guard let entries = try? fm.contentsOfDirectory(at: runtimeRoot, includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            if keepNames.contains(name) || name.hasPrefix(".") { continue }
            if !isRuntimePathPinned(entry.path) {
                try? fm.removeItem(at: entry)
            }
        }
    }

    /// Primary destination directory where Lar Games installs RetroArch cores (`<portableRoot>/Cores`
    /// when a portable drive is configured, or standard `~/Library/Application Support/RetroArch/cores`).
    public func effectiveRetroArchCoresDirectory() -> URL {
        explicitRetroArchCoresDirectory ?? paths.retroArchCoresDirectory
    }

    /// Anchor root for all Lar-managed runtimes & portable cores: the selected portable folder when
    /// configured, otherwise Lar Games' Application Support root. Every discovery, installation,
    /// rollback, and uninstall check is anchored here so a symlinked `Runtimes/` or `Cores/` parent
    /// directory on a portable drive can never escape outside the user's chosen root.
    private var storageAnchorRoot: URL {
        paths.customRuntimesRoot ?? paths.applicationSupportRoot
    }

    private nonisolated static func isRealNonSymlinkEntry(at url: URL, fileManager fm: FileManager = .default) -> Bool {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return true }
        return (attrs[.type] as? FileAttributeType) != .typeSymbolicLink
    }

    private nonisolated static func isDirectoryAnchored(
        _ dir: URL,
        inside anchorRoot: URL,
        fileManager fm: FileManager = .default
    ) -> Bool {
        guard isRealNonSymlinkEntry(at: dir, fileManager: fm) else { return false }
        return PathConfinement.isContained(dir, inside: anchorRoot)
    }

    private func isDirectoryAnchored(_ dir: URL, fileManager fm: FileManager = .default) -> Bool {
        Self.isDirectoryAnchored(dir, inside: storageAnchorRoot, fileManager: fm)
    }

    /// Resolves a libretro core by checking the active portable/configured cores folder first,
    /// then falling back to standard `~/Library/Application Support/RetroArch/cores`.
    /// Enforces canonical containment inside both the cores directory AND the selected portable root
    /// (rejecting symlinked `Cores/` parent directories or escaping core symlinks without falling back).
    public func resolveRetroArchCorePath(coreName: String) -> URL? {
        guard (try? Self.validateSafePathSegment(coreName)) != nil else { return nil }
        let fm = FileManager.default
        let primaryDir = effectiveRetroArchCoresDirectory()
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            return nil
        }
        if explicitRetroArchCoresDirectory == nil {
            if fm.fileExists(atPath: primaryDir.path) || !Self.isRealNonSymlinkEntry(at: primaryDir, fileManager: fm) {
                guard isDirectoryAnchored(primaryDir, fileManager: fm) else { return nil }
            }
        }
        let primaryCandidate = primaryDir.appendingPathComponent(coreName)
        if (try? fm.attributesOfItem(atPath: primaryCandidate.path)) != nil {
            // An entry exists in the configured cores folder: either it is safely contained and regular,
            // or it is a tampered/escaping symlink (in which case refuse to fall back!).
            guard let safe = Self.containedRegularFile(named: coreName, inside: primaryDir, fileManager: fm) else {
                return nil
            }
            if explicitRetroArchCoresDirectory == nil && !PathConfinement.isContained(safe, inside: storageAnchorRoot) {
                return nil
            }
            return safe
        }
        let standardDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch/cores", isDirectory: true)
        if standardDir.path != primaryDir.path,
           let safe = Self.containedRegularFile(named: coreName, inside: standardDir, fileManager: fm) {
            return safe
        }
        return nil
    }

    private nonisolated static func containedRegularFile(named fileName: String, inside directory: URL, fileManager fm: FileManager) -> URL? {
        let candidate = directory.appendingPathComponent(fileName)
        guard fm.fileExists(atPath: candidate.path) else { return nil }
        let canonicalDir = directory.resolvingSymlinksInPath().standardizedFileURL
        let canonicalFile = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard PathConfinement.isContained(canonicalFile, inside: canonicalDir) else { return nil }
        guard let attrs = try? fm.attributesOfItem(atPath: canonicalFile.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular
        else { return nil }
        return canonicalFile
    }

    private nonisolated static func isManagedPathContained(_ resolvedPath: URL, inside managedRoot: URL) -> Bool {
        let canonicalRoot = managedRoot.resolvingSymlinksInPath().standardizedFileURL
        let canonicalTarget = resolvedPath.resolvingSymlinksInPath().standardizedFileURL
        return PathConfinement.isContained(canonicalTarget, inside: canonicalRoot)
    }

    /// Expected Developer ID Team IDs for signed managed/portable emulators (prevents tampered portable drives
    /// from supplying forged RetroArch/Dolphin bundles that receive session tokens or execute code).
    private nonisolated static func expectedTeamID(forManagedID managedID: String) -> String? {
        switch managedID {
        case "retroarch": return RuntimeUpdateService.retroArchExpectedTeamID
        case "dolphin": return RuntimeUpdateService.dolphinExpectedTeamID
        default: return nil
        }
    }

    /// Verifies canonical containment AND Developer ID Team signature (for RetroArch & Dolphin) on a
    /// managed/portable runtime before activation or credential handoff.
    public func verifyManagedEmulatorIntegrity(appPath: String, managedID: String) async -> CodeSignCheckResult? {
        guard let expectedTeam = Self.expectedTeamID(forManagedID: managedID) else { return nil }
        return await codeSignVerifier.verifyBinary(
            atPath: appPath,
            expectedTeamID: expectedTeam,
            requiredEntitlements: []
        )
    }

    /// Scans a candidate portable folder (e.g. `/Volumes/PORTABLE/LarGames`) to summarize already-installed
    /// emulators and RetroArch cores for plug-and-play setup on another Mac.
    public nonisolated static func inspectPortableFolder(at root: URL) -> PortableDriveInspection {
        let fm = FileManager.default
        let runtimesDir = root.appendingPathComponent("Runtimes", isDirectory: true)
        let coresDir = root.appendingPathComponent("Cores", isDirectory: true)
        let saveVaultDir = root.appendingPathComponent("SaveVault", isDirectory: true)
        let emuDataDir = root.appendingPathComponent("EmulatorData", isDirectory: true)
        let prefixesDir = root.appendingPathComponent("Prefixes", isDirectory: true)

        var foundRuntimes: [String] = []
        var catalogEntries: [(String, String)] = [
            ("proton-arm64", "Windows Runtime (Protium)"),
            ("depotdownloader-arm64", "Windows Steam Downloader"),
        ]
        for suggestion in EmulatorSuggestionCatalog.allSuggestions {
            catalogEntries.append((suggestion.managedRuntimeID, suggestion.displayName))
        }
        for (id, label) in catalogEntries {
            let current = runtimesDir.appendingPathComponent("\(id)/current", isDirectory: true)
            if fm.fileExists(atPath: current.path) {
                let resolved = current.resolvingSymlinksInPath()
                let ver = resolved.lastPathComponent
                foundRuntimes.append(ver.isEmpty ? label : "\(label) \(ver)")
            }
        }
        let coreCount = ((try? fm.contentsOfDirectory(atPath: coresDir.path)) ?? [])
            .filter { $0.hasSuffix("_libretro.dylib") }.count
        let emuDataCount = ((try? fm.contentsOfDirectory(atPath: emuDataDir.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.count
        let prefixCount = ((try? fm.contentsOfDirectory(atPath: prefixesDir.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.count
        let hasSaveVault = fm.fileExists(atPath: saveVaultDir.path)
        return PortableDriveInspection(
            rootPath: root.path,
            foundRuntimes: foundRuntimes,
            coreCount: coreCount,
            hasSaveVault: hasSaveVault,
            emulatorDataCount: emuDataCount,
            prefixCount: prefixCount
        )
    }

    /// Reference-counted pin tied to a specific `sessionID` so two concurrent sessions sharing a runtime
    /// never prematurely unpin each other.
    public func pinRuntimePath(_ path: String, sessionID: String = "__manual__") {
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        pinnedSessionsByPath[canonical, default: []].insert(sessionID)
    }

    public func unpinRuntimePath(_ path: String, sessionID: String = "__manual__") {
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        pinnedSessionsByPath[canonical]?.remove(sessionID)
        if pinnedSessionsByPath[canonical]?.isEmpty == true {
            pinnedSessionsByPath.removeValue(forKey: canonical)
        }
    }

    /// Returns `true` if `path` matches, contains, or is contained inside ANY actively pinned runtime path
    /// (so pinning `<version>/RetroArch.app` protects `<version>` from overwrite/deletion).
    public func isRuntimePathPinned(_ path: String) -> Bool {
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = canonical.hasSuffix("/") ? canonical : canonical + "/"
        for (pinned, owners) in pinnedSessionsByPath where !owners.isEmpty {
            let pinnedPrefix = pinned.hasSuffix("/") ? pinned : pinned + "/"
            if pinned == canonical || pinned.hasPrefix(prefix) || canonical.hasPrefix(pinnedPrefix) {
                return true
            }
        }
        return false
    }

    /// Resolves and verifies the intact signed ARM64 Proton/FEX + Metal runtime.
    /// Order: (1) managed `Runtimes/proton-arm64/current` (either intact `Protium.app/Contents/SharedSupport/runtime`
    /// or direct runtime root), (2) auto-detected signed Protium runtime in `/Applications`.
    /// Requires and individually verifies `bin/wine` (Developer ID Team + Apple FEX entitlements),
    /// `bin/wineserver` (Developer ID Team), AND `lib/wine/aarch64-unix/lsteamclient.so` (Developer ID Team).
    public func resolveWindowsProtonRuntime() async -> RuntimeStatus {
        guard hostCapabilities.supportsWindowsARM64Runtime else {
            return .unsupportedHost(
                reason: "Windows runtime requires Apple silicon and macOS 27 or later (current: macOS \(hostCapabilities.macOSMajorVersion).\(hostCapabilities.macOSMinorVersion))."
            )
        }

        let fm = FileManager.default
        let protiumPath = protiumRuntimeOverridePath ?? Self.protiumRuntimeDefaultPath

        let protiumVersion: String = {
            let appURL = URL(fileURLWithPath: protiumPath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            return Self.bundleVersionString(at: appURL) ?? ""
        }()

        var candidates: [(path: String, source: RuntimeSource, version: String)] = []
        if paths.isCustomRuntimesRootAvailable {
            let runtimesDir = paths.runtimesDirectory
            let managedRuntimeRoot = runtimesDir.appendingPathComponent("proton-arm64", isDirectory: true)
            let managedCurrent = managedRuntimeRoot.appendingPathComponent("current", isDirectory: true)
            if isDirectoryAnchored(runtimesDir, fileManager: fm),
               isDirectoryAnchored(managedRuntimeRoot, fileManager: fm),
               fm.fileExists(atPath: managedCurrent.path) {
                let resolvedCurrent = managedCurrent.resolvingSymlinksInPath()
                if Self.isManagedPathContained(resolvedCurrent, inside: managedRuntimeRoot),
                   PathConfinement.isContained(resolvedCurrent, inside: storageAnchorRoot) {
                    let managedApp = resolvedCurrent.appendingPathComponent("Protium.app", isDirectory: true)
                    let managedAppRuntime = managedApp.appendingPathComponent("Contents/SharedSupport/runtime", isDirectory: true)
                    if fm.fileExists(atPath: managedAppRuntime.path),
                       Self.isManagedPathContained(managedAppRuntime, inside: resolvedCurrent),
                       PathConfinement.isContained(managedAppRuntime, inside: storageAnchorRoot) {
                        let ver = resolvedCurrent.lastPathComponent.isEmpty
                            ? (Self.bundleVersionString(at: managedApp) ?? "")
                            : resolvedCurrent.lastPathComponent
                        candidates.append((managedAppRuntime.path, .managed, ver))
                    } else {
                        let ver = resolvedCurrent.lastPathComponent
                        candidates.append((resolvedCurrent.path, .managed, ver))
                    }
                }
            }
        }
        candidates.append((protiumPath, .externalProtium, protiumVersion))

        var lastSignatureFailure: String?
        for cand in candidates {
            let rootURL = URL(fileURLWithPath: cand.path, isDirectory: true).resolvingSymlinksInPath()
            let winePath = rootURL.appendingPathComponent("bin/wine").path
            let wineserverPath = rootURL.appendingPathComponent("bin/wineserver").path
            let lsteamclientPath = rootURL.appendingPathComponent("lib/wine/aarch64-unix/lsteamclient.so").path
            guard fm.fileExists(atPath: winePath), fm.fileExists(atPath: wineserverPath) else {
                continue
            }
            guard fm.fileExists(atPath: lsteamclientPath) else {
                lastSignatureFailure = "Missing required signed Steam bridge: lib/wine/aarch64-unix/lsteamclient.so."
                continue
            }

            let wineCheck = await codeSignVerifier.verifyBinary(
                atPath: winePath,
                expectedTeamID: Self.protiumExpectedTeamID,
                requiredEntitlements: Self.protiumRequiredEntitlements
            )
            guard wineCheck.isValid else {
                lastSignatureFailure = "wine: \(wineCheck.detail)"
                continue
            }

            let serverCheck = await codeSignVerifier.verifyBinary(
                atPath: wineserverPath,
                expectedTeamID: Self.protiumExpectedTeamID,
                requiredEntitlements: []
            )
            guard serverCheck.isValid else {
                lastSignatureFailure = "wineserver: \(serverCheck.detail)"
                continue
            }

            let steamBridgeCheck = await codeSignVerifier.verifyBinary(
                atPath: lsteamclientPath,
                expectedTeamID: Self.protiumExpectedTeamID,
                requiredEntitlements: []
            )
            guard steamBridgeCheck.isValid else {
                lastSignatureFailure = "lsteamclient.so: \(steamBridgeCheck.detail)"
                continue
            }

            return .ready(version: cand.version, path: rootURL.path, source: cand.source, isCodeSignVerified: true)
        }

        if let failure = lastSignatureFailure {
            return .invalidSignature(detail: failure)
        }
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            return .missing(guidance: "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage.")
        }
        return .missing(
            guidance: "Install Protium from Runtimes & Updates, or let Lar Games install it when you launch a Windows game."
        )
    }

    public func resolveEmulatorApp(names: [String], managedID: String) -> RuntimeStatus {
        let fm = FileManager.default
        if paths.isCustomRuntimesRootAvailable {
            let runtimesDir = paths.runtimesDirectory
            let managedRuntimeRoot = runtimesDir.appendingPathComponent(managedID, isDirectory: true)
            let managedCurrent = managedRuntimeRoot.appendingPathComponent("current", isDirectory: true)
            if isDirectoryAnchored(runtimesDir, fileManager: fm),
               isDirectoryAnchored(managedRuntimeRoot, fileManager: fm),
               fm.fileExists(atPath: managedCurrent.path) {
                // Enforce strict canonical containment inside BOTH `Runtimes/<managedID>/` AND the selected
                // storage anchor root so a tampered portable drive cannot redirect parent or `.app` symlinks.
                let resolvedCurrent = managedCurrent.resolvingSymlinksInPath()
                if Self.isManagedPathContained(resolvedCurrent, inside: managedRuntimeRoot),
                   PathConfinement.isContained(resolvedCurrent, inside: storageAnchorRoot),
                   let app = findContainedAppBundle(inside: resolvedCurrent, fileManager: fm) {
                    let ver = Self.bundleVersionString(at: app) ?? resolvedCurrent.lastPathComponent
                    return .ready(version: ver, path: app.path, source: .managed, isCodeSignVerified: false)
                }
            }
        }

        var searchDirectories: [URL] = [applicationsDirectory]
        if applicationsDirectory.standardizedFileURL.path == "/Applications" {
            let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
            searchDirectories.append(userApps)
        }

        for dir in searchDirectories {
            for name in names {
                let appURL = dir.appendingPathComponent("\(name).app", isDirectory: true)
                if fm.fileExists(atPath: appURL.path), Self.hasBundleExecutable(at: appURL) {
                    let ver = Self.bundleVersionString(at: appURL) ?? "Installed"
                    return .ready(version: ver, path: appURL.path, source: .systemApplication, isCodeSignVerified: false)
                }
            }
        }

        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            return .missing(guidance: "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage.")
        }
        return .missing(guidance: "Choose and install \(names.first ?? managedID) in Lar Games or place it in /Applications.")
    }

    /// Locates a contained `.app` bundle either directly inside `root` or one level down
    /// (for archives that extract into a versioned top-level folder), rejecting any symlink escape.
    private func findContainedAppBundle(inside root: URL, fileManager fm: FileManager) -> URL? {
        guard let entries = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let sorted = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let direct = sorted.first(where: {
            $0.pathExtension.lowercased() == "app"
                && Self.isManagedPathContained($0, inside: root)
                && PathConfinement.isContained($0, inside: storageAnchorRoot)
                && Self.hasBundleExecutable(at: $0)
        }) {
            return direct
        }

        for dir in sorted {
            guard dir.pathExtension.lowercased() != "app",
                  Self.isRealNonSymlinkEntry(at: dir, fileManager: fm),
                  Self.isManagedPathContained(dir, inside: root),
                  PathConfinement.isContained(dir, inside: storageAnchorRoot),
                  (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let nested = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            else { continue }

            if let match = nested.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).first(where: {
                $0.pathExtension.lowercased() == "app"
                    && Self.isManagedPathContained($0, inside: root)
                    && PathConfinement.isContained($0, inside: storageAnchorRoot)
                    && Self.hasBundleExecutable(at: $0)
            }) {
                return match
            }
        }
        return nil
    }

    public func resolveDepotDownloaderBinary() -> RuntimeStatus {
        let fm = FileManager.default
        if paths.isCustomRuntimesRootAvailable {
            let runtimesDir = paths.runtimesDirectory
            let managedRuntimeRoot = runtimesDir.appendingPathComponent("depotdownloader-arm64", isDirectory: true)
            let managedLink = managedRuntimeRoot.appendingPathComponent("current", isDirectory: true)
            if isDirectoryAnchored(runtimesDir, fileManager: fm),
               isDirectoryAnchored(managedRuntimeRoot, fileManager: fm),
               fm.fileExists(atPath: managedLink.path) {
                let resolvedDir = managedLink.resolvingSymlinksInPath()
                let resolved = resolvedDir.appendingPathComponent("DepotDownloader")
                if Self.isManagedPathContained(resolvedDir, inside: managedRuntimeRoot),
                   PathConfinement.isContained(resolvedDir, inside: storageAnchorRoot),
                   Self.isManagedPathContained(resolved, inside: resolvedDir),
                   PathConfinement.isContained(resolved, inside: storageAnchorRoot),
                   fm.isExecutableFile(atPath: resolved.path) {
                    let ver = resolvedDir.lastPathComponent.isEmpty ? "managed" : resolvedDir.lastPathComponent
                    return .ready(version: ver, path: resolved.path, source: .managed, isCodeSignVerified: false)
                }
            }
        }
        for systemCandidate in ["/opt/homebrew/bin/DepotDownloader", "/usr/local/bin/DepotDownloader"] {
            if fm.isExecutableFile(atPath: systemCandidate) {
                return .ready(version: "Homebrew", path: systemCandidate, source: .systemApplication, isCodeSignVerified: false)
            }
        }
        if paths.isUsingCustomRuntimesRoot && !paths.isCustomRuntimesRootAvailable {
            return .missing(guidance: "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage.")
        }
        return .missing(guidance: "Installs automatically when you download a Windows Steam game.")
    }

    public func installedRetroArchCoreNames() -> [String] {
        let fm = FileManager.default
        var names: Set<String> = []
        let primary = effectiveRetroArchCoresDirectory()
        if let entries = try? fm.contentsOfDirectory(atPath: primary.path) {
            for e in entries where e.hasSuffix("_libretro.dylib") { names.insert(e) }
        }
        let standard = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch/cores", isDirectory: true)
        if standard.path != primary.path, let entries = try? fm.contentsOfDirectory(atPath: standard.path) {
            for e in entries where e.hasSuffix("_libretro.dylib") { names.insert(e) }
        }
        return names.sorted()
    }

    /// Detects every runner's live runtime readiness for the Runtimes & Updates view.
    public func inspectAllRuntimes() async -> [DetectedRuntimeSummary] {
        let nativeStatus: RuntimeStatus = hostCapabilities.supportsNativeAndEmulators
            ? .ready(
                version: "macOS \(hostCapabilities.macOSMajorVersion).\(hostCapabilities.macOSMinorVersion)",
                path: "/System/Library/CoreServices",
                source: .builtin,
                isCodeSignVerified: false
            )
            : .unsupportedHost(reason: "Requires Apple silicon and macOS 26+.")

        let protonStatus = await resolveWindowsProtonRuntime()
        let coreCount = installedRetroArchCoreNames().count

        func canRollbackManaged(_ status: RuntimeStatus, runtimeID: String) -> Bool {
            if case let .ready(_, _, source, _) = status, source == .managed {
                return hasPreviousVersion(runtimeID: runtimeID)
            }
            return false
        }

        var summaries: [DetectedRuntimeSummary] = [
            DetectedRuntimeSummary(
                runnerID: .nativeMacOS,
                displayName: "Native macOS",
                status: nativeStatus,
                detail: "Runs native macOS apps and Steam Mac builds directly."
            ),
            DetectedRuntimeSummary(
                runnerID: .windowsProton,
                displayName: "Windows Runtime",
                status: protonStatus,
                detail: protonDetail(for: protonStatus),
                canRollback: canRollbackManaged(protonStatus, runtimeID: "proton-arm64")
            ),
        ]

        for suggestion in EmulatorSuggestionCatalog.allSuggestions {
            let status = resolveEmulatorApp(names: suggestion.appBundleNames, managedID: suggestion.managedRuntimeID)
            let detail: String
            if suggestion.runnerID == .retroArch && status.isReady {
                detail = "\(coreCount) emulator \(coreCount == 1 ? "core" : "cores") installed · \(suggestion.tagline)"
            } else {
                detail = suggestion.tagline
            }
            summaries.append(DetectedRuntimeSummary(
                runnerID: suggestion.runnerID,
                displayName: suggestion.displayName,
                status: status,
                detail: detail,
                canRollback: canRollbackManaged(status, runtimeID: suggestion.managedRuntimeID)
            ))
        }

        return summaries
    }

    private func protonDetail(for status: RuntimeStatus) -> String {
        switch status {
        case let .ready(_, _, source, _):
            if source == .externalProtium {
                return "Verified Windows compatibility runtime (Protium in /Applications)."
            }
            return "Verified Windows compatibility runtime (Protium managed by Lar Games)."
        case .invalidSignature:
            return "This copy couldn't be verified. Reinstall Protium."
        case let .unsupportedHost(reason):
            return reason
        case let .missing(guidance):
            return guidance
        }
    }

    public func hasPreviousVersion(runtimeID: String) -> Bool {
        let prev = paths.runtimesDirectory
            .appendingPathComponent("\(runtimeID)/previous", isDirectory: true)
        return FileManager.default.fileExists(atPath: prev.path)
    }

    // MARK: - Safe SHA-256 Verified Staging, Zip-Slip Protection & Atomic Swap / Rollback

    /// Validates an archive's SHA-256 digest (when supplied) and/or per-binary Developer ID code signatures,
    /// inspects all entries for zip-slip / multi-hop symlink escapes, extracts into `Runtimes/.staging/<uuid>`,
    /// verifies signatures & entitlements, and atomically promotes to `Runtimes/<runtimeID>/current` while
    /// preserving `previous` for one-click rollback.
    /// Requires at least one independent authenticity anchor (`expectedSHA256` OR `requiredCodeSignBinaries` + `expectedTeamID`).
    public func installVerifiedArchive(
        archiveURL: URL,
        expectedSHA256: String?,
        runtimeID: String,
        version: String,
        requiredCodeSignBinaries: [RequiredCodeSignBinary] = [],
        expectedTeamID: String? = nil
    ) async throws -> URL {
        try Self.validateSafePathSegment(runtimeID)
        try Self.validateSafePathSegment(version)
        guard version != "current" && version != "previous" else {
            throw RuntimeManagerError.invalidIdentifier(version)
        }

        let trimmedSHA = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTrustedHash = (trimmedSHA?.isEmpty == false)
        let hasTrustedSignature = !requiredCodeSignBinaries.isEmpty && (expectedTeamID?.isEmpty == false)
        guard hasTrustedHash || hasTrustedSignature else {
            throw RuntimeManagerError.codeSignatureInvalid(
                "Managed runtime installation requires either an independently trusted SHA-256 digest or a verified Developer ID Team signature."
            )
        }

        let snapshotPaths = paths
        let snapshotAnchor = storageAnchorRoot

        try Task.checkCancellation()
        if let expectedHash = trimmedSHA, !expectedHash.isEmpty {
            let actualHash = try await Self.runCancellableDetached {
                try Self.sha256Hex(ofFileAt: archiveURL)
            }
            guard actualHash.lowercased() == expectedHash.lowercased() else {
                throw RuntimeManagerError.hashMismatch(expected: expectedHash, actual: actualHash)
            }
        }

        try Task.checkCancellation()
        let fm = FileManager.default
        guard Self.isDirectoryAnchored(snapshotPaths.runtimesDirectory, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Runtimes directory escapes the configured storage root.")
        }
        let stagingParent = snapshotPaths.runtimesDirectory.appendingPathComponent(".staging", isDirectory: true)
        guard Self.isDirectoryAnchored(stagingParent, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Staging directory escapes the configured storage root.")
        }
        let runtimeRootCheck = snapshotPaths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        guard Self.isDirectoryAnchored(runtimeRootCheck, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Managed runtime directory '\(runtimeID)' escapes the configured storage root.")
        }
        let stagingDir = stagingParent
            .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        guard Self.isDirectoryAnchored(stagingDir, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Created staging directory escapes the configured storage root.")
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let activeProcess = ActiveSubprocessBox()
        let extractTask = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try Self.extractArchiveSafely(archiveURL: archiveURL, into: stagingDir, activeProcess: activeProcess)
            try Task.checkCancellation()
        }
        try await withTaskCancellationHandler {
            try await extractTask.value
        } onCancel: {
            extractTask.cancel()
            activeProcess.terminate()
        }

        return try await verifyAndPromoteStagedDirectory(
            stagingDir: stagingDir,
            runtimeID: runtimeID,
            version: version,
            requiredCodeSignBinaries: requiredCodeSignBinaries,
            expectedTeamID: expectedTeamID,
            snapshotPaths: snapshotPaths,
            snapshotAnchor: snapshotAnchor
        )
    }

    /// Mounts a downloaded `.dmg` silently, copies its `.app` bundle directly into `Runtimes/.staging/<uuid>`
    /// (avoiding double zip/unzip of large bundles such as Protium), verifies SHA-256 BEFORE mounting (when
    /// supplied), runs full post-copy component-walking symlink confinement audit + Developer ID signature &
    /// entitlement verification, and atomically promotes to `Runtimes/<runtimeID>/current`.
    /// Propagates Swift Task cancellation directly into active `hdiutil`/`ditto` subprocesses.
    public func installVerifiedDMG(
        dmgURL: URL,
        expectedSHA256: String?,
        runtimeID: String,
        version: String,
        requiredCodeSignBinaries: [RequiredCodeSignBinary] = [],
        expectedTeamID: String? = nil,
        onStage: (@Sendable (_ stage: String, _ message: String, _ fraction: Double?) -> Void)? = nil
    ) async throws -> URL {
        try Self.validateSafePathSegment(runtimeID)
        try Self.validateSafePathSegment(version)
        guard version != "current" && version != "previous" else {
            throw RuntimeManagerError.invalidIdentifier(version)
        }

        let trimmedSHA = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTrustedHash = (trimmedSHA?.isEmpty == false)
        let hasTrustedSignature = !requiredCodeSignBinaries.isEmpty && (expectedTeamID?.isEmpty == false)
        guard hasTrustedHash || hasTrustedSignature else {
            throw RuntimeManagerError.codeSignatureInvalid(
                "Managed DMG installation requires either an independently trusted SHA-256 digest or a verified Developer ID Team signature."
            )
        }

        let snapshotPaths = paths
        let snapshotAnchor = storageAnchorRoot

        try Task.checkCancellation()
        if let expectedHash = trimmedSHA, !expectedHash.isEmpty {
            onStage?("Verifying", "Verifying download integrity…", nil)
            let actualHash = try await Self.runCancellableDetached {
                try Self.sha256Hex(ofFileAt: dmgURL)
            }
            guard actualHash.lowercased() == expectedHash.lowercased() else {
                throw RuntimeManagerError.hashMismatch(expected: expectedHash, actual: actualHash)
            }
        }

        try Task.checkCancellation()
        let fm = FileManager.default
        guard Self.isDirectoryAnchored(snapshotPaths.runtimesDirectory, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Runtimes directory escapes the configured storage root.")
        }
        let stagingParent = snapshotPaths.runtimesDirectory.appendingPathComponent(".staging", isDirectory: true)
        guard Self.isDirectoryAnchored(stagingParent, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Staging directory escapes the configured storage root.")
        }
        let runtimeRootCheck = snapshotPaths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        guard Self.isDirectoryAnchored(runtimeRootCheck, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Managed runtime directory '\(runtimeID)' escapes the configured storage root.")
        }
        let stagingDir = stagingParent
            .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        guard Self.isDirectoryAnchored(stagingDir, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Created staging directory escapes the configured storage root.")
        }
        defer { try? fm.removeItem(at: stagingDir) }

        let activeProcess = ActiveSubprocessBox()
        let stageTask = Task.detached(priority: .utility) {
            let localFM = FileManager.default
            let mountDir = localFM.temporaryDirectory
                .appendingPathComponent("lar-dmg-\(UUID().uuidString.lowercased())", isDirectory: true)
            try localFM.createDirectory(at: mountDir, withIntermediateDirectories: true)
            defer {
                let detach = Process()
                detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detach.arguments = ["detach", "-quiet", "-force", mountDir.path]
                _ = ProcessPipeReader.runAndDrain(detach)
                try? localFM.removeItem(at: mountDir)
            }

            onStage?("Installing", "Mounting disk image…", 0.82)
            try Task.checkCancellation()
            let attach = Process()
            attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            attach.arguments = ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-mountpoint", mountDir.path, dmgURL.path]
            activeProcess.set(attach)
            let attachRes = ProcessPipeReader.runAndDrain(attach)
            activeProcess.clear()
            try Task.checkCancellation()
            guard attachRes.exitCode == 0 else {
                throw RuntimeManagerError.extractionFailed("Could not mount DMG: \(attachRes.stderr)")
            }

            guard let entries = try? localFM.contentsOfDirectory(at: mountDir, includingPropertiesForKeys: nil),
                  let appBundle = entries.first(where: { $0.pathExtension.lowercased() == "app" })
            else {
                throw RuntimeManagerError.extractionFailed("No .app bundle found inside downloaded DMG.")
            }

            let bundleAttrs = try localFM.attributesOfItem(atPath: appBundle.path)
            guard (bundleAttrs[.type] as? FileAttributeType) == .typeDirectory else {
                throw RuntimeManagerError.unsafeArchiveEntry(appBundle.lastPathComponent)
            }

            onStage?("Installing", "Copying \(appBundle.lastPathComponent)…", nil)
            try Task.checkCancellation()
            let stagedAppURL = stagingDir.appendingPathComponent(appBundle.lastPathComponent, isDirectory: true)
            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = [appBundle.path, stagedAppURL.path]
            activeProcess.set(ditto)
            let dittoRes = ProcessPipeReader.runAndDrain(ditto)
            activeProcess.clear()
            try Task.checkCancellation()
            guard dittoRes.exitCode == 0 else {
                throw RuntimeManagerError.extractionFailed("Could not copy app from DMG: \(dittoRes.stderr)")
            }

            try Self.auditSymlinksContained(inside: stagingDir)
        }

        try await withTaskCancellationHandler {
            try await stageTask.value
        } onCancel: {
            stageTask.cancel()
            activeProcess.terminate()
        }

        onStage?("Verifying", "Verifying code signature…", nil)
        try Task.checkCancellation()
        return try await verifyAndPromoteStagedDirectory(
            stagingDir: stagingDir,
            runtimeID: runtimeID,
            version: version,
            requiredCodeSignBinaries: requiredCodeSignBinaries,
            expectedTeamID: expectedTeamID,
            snapshotPaths: snapshotPaths,
            snapshotAnchor: snapshotAnchor
        )
    }

    private nonisolated static func runCancellableDetached<T: Sendable>(
        _ body: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let res = try body()
            try Task.checkCancellation()
            return res
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private final class ActiveSubprocessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Process?
        private var cancelled = false

        func set(_ proc: Process) {
            let shouldTerminate: Bool = lock.withLock {
                current = proc
                return cancelled
            }
            if shouldTerminate && proc.isRunning {
                proc.terminate()
            }
        }

        func clear() {
            lock.withLock { current = nil }
        }

        func terminate() {
            let proc: Process? = lock.withLock {
                cancelled = true
                return current
            }
            if let proc, proc.isRunning {
                proc.terminate()
            }
        }
    }

    private func verifyAndPromoteStagedDirectory(
        stagingDir: URL,
        runtimeID: String,
        version: String,
        requiredCodeSignBinaries: [RequiredCodeSignBinary],
        expectedTeamID: String?,
        snapshotPaths: LarGamesPaths,
        snapshotAnchor: URL
    ) async throws -> URL {
        let fm = FileManager.default
        for spec in requiredCodeSignBinaries {
            try Task.checkCancellation()
            let binURL = stagingDir.appendingPathComponent(spec.path)
            let check = await codeSignVerifier.verifyBinary(
                atPath: binURL.path,
                expectedTeamID: expectedTeamID,
                requiredEntitlements: spec.requiredEntitlements
            )
            guard check.isValid else {
                throw RuntimeManagerError.codeSignatureInvalid("\(spec.path): \(check.detail)")
            }
        }

        // Re-check cancellation and immutable storage configuration immediately before atomic promotion!
        try Task.checkCancellation()
        guard paths == snapshotPaths else {
            throw RuntimeManagerError.downloadFailed("Runtime location changed while installing. Try again.")
        }
        guard Self.isDirectoryAnchored(snapshotPaths.runtimesDirectory, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Runtimes directory escapes the configured storage root.")
        }

        let runtimeRoot = snapshotPaths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        guard Self.isDirectoryAnchored(runtimeRoot, inside: snapshotAnchor, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Managed runtime directory '\(runtimeID)' escapes the configured storage root.")
        }
        try fm.createDirectory(at: runtimeRoot, withIntermediateDirectories: true)

        let versionedDest = runtimeRoot.appendingPathComponent(version, isDirectory: true)
        let currentLink = runtimeRoot.appendingPathComponent("current")
        let previousLink = runtimeRoot.appendingPathComponent("previous")
        let priorCurrentTarget = try? fm.destinationOfSymbolicLink(atPath: currentLink.path)
        let priorPreviousTarget = try? fm.destinationOfSymbolicLink(atPath: previousLink.path)

        let hadExistingVersion = fm.fileExists(atPath: versionedDest.path)
        if hadExistingVersion && isRuntimePathPinned(versionedDest.path) {
            throw RuntimeManagerError.runtimeInUse(runtimeID)
        }

        // Track promotion & symlink rollback state so ANY failure (directory swap OR symlink update)
        // restores the pre-install directory and symlink state cleanly before throwing.
        var backupAtIncoming: URL?
        var promotedFreshVersion = false
        var previousLinkUpdated = false

        do {
            if hadExistingVersion {
                // Move verified staging onto the same directory (`runtimeRoot`), then atomically swap
                // with `renamex_np(..., RENAME_SWAP)` so there is zero missing-directory window.
                let incoming = runtimeRoot.appendingPathComponent(".\(version).incoming-\(UUID().uuidString.lowercased())", isDirectory: true)
                try fm.moveItem(at: stagingDir, to: incoming)
                do {
                    try Self.atomicSwapDirectories(incoming: incoming, existing: versionedDest)
                    // After swap, `versionedDest` holds the new runtime and `incoming` holds the prior backup.
                    backupAtIncoming = incoming
                } catch {
                    try? fm.removeItem(at: incoming)
                    throw error
                }
            } else {
                try fm.moveItem(at: stagingDir, to: versionedDest)
                promotedFreshVersion = true
            }

            if let existingTarget = priorCurrentTarget, existingTarget != version {
                try Self.atomicReplaceSymlink(at: previousLink, destination: existingTarget)
                previousLinkUpdated = true
            }
            try Self.atomicReplaceSymlink(at: currentLink, destination: version)
        } catch {
            // Roll back `previous` symlink and restore the original version directory cleanly.
            if previousLinkUpdated {
                if let priorPreviousTarget {
                    try? Self.atomicReplaceSymlink(at: previousLink, destination: priorPreviousTarget)
                } else {
                    try? fm.removeItem(at: previousLink)
                }
            }
            if let backup = backupAtIncoming {
                if (try? Self.atomicSwapDirectories(incoming: backup, existing: versionedDest)) != nil {
                    try? fm.removeItem(at: backup)
                } else {
                    try? fm.removeItem(at: versionedDest)
                    try? fm.moveItem(at: backup, to: versionedDest)
                }
            } else if promotedFreshVersion {
                try? fm.removeItem(at: versionedDest)
            }
            throw error
        }

        if let backup = backupAtIncoming {
            try? fm.removeItem(at: backup)
        }
        return versionedDest
    }

    /// Atomically swaps `incoming` and `existing` directories on macOS APFS/HFS+ via `renamex_np(..., RENAME_SWAP)`
    /// (zero window where `existing` is absent). Falls back to a fully recoverable 3-step swap ONLY if the
    /// filesystem returns `ENOTSUP`/`EINVAL`.
    private static func atomicSwapDirectories(incoming: URL, existing: URL) throws {
        let rc = incoming.path.withCString { src in
            existing.path.withCString { dst in
                Darwin.renamex_np(src, dst, UInt32(RENAME_SWAP))
            }
        }
        if rc == 0 {
            return
        }
        let swapErr = errno
        if swapErr == ENOTSUP || swapErr == EINVAL {
            let fm = FileManager.default
            try fallbackSwapDirectories(incoming: incoming, existing: existing) { src, dst in
                try fm.moveItem(at: src, to: dst)
            }
            return
        }
        let err = String(cString: strerror(swapErr))
        throw RuntimeManagerError.extractionFailed("Atomic directory swap failed: \(err)")
    }

    /// Recoverable 3-step directory swap for filesystems that lack `RENAME_SWAP`, rolling back cleanly
    /// across EVERY step (including step 3 so a failed reinstall is NEVER left promoted or stranded).
    internal static func fallbackSwapDirectories(
        incoming: URL,
        existing: URL,
        move: (URL, URL) throws -> Void
    ) throws {
        let fm = FileManager.default
        let tempAside = existing.deletingLastPathComponent()
            .appendingPathComponent(".swap-aside-\(UUID().uuidString.lowercased())", isDirectory: true)
        var movedExistingToAside = false
        var movedIncomingToExisting = false

        do {
            try move(existing, tempAside)
            movedExistingToAside = true
            try move(incoming, existing)
            movedIncomingToExisting = true
            try move(tempAside, incoming)
        } catch {
            if movedIncomingToExisting {
                // Step 3 failed after `incoming` was promoted to `existing`: move the newly promoted
                // copy back to `incoming` (or remove it if restoring fails) BEFORE restoring `tempAside -> existing`.
                if (try? fm.moveItem(at: existing, to: incoming)) == nil {
                    try? fm.removeItem(at: existing)
                }
                try? fm.moveItem(at: tempAside, to: existing)
            } else if movedExistingToAside {
                try? fm.moveItem(at: tempAside, to: existing)
            }
            throw error
        }
    }

    /// Removes stale managed runtime version folders (and `previous` link) for `runtimeID` while keeping
    /// the active `current` version intact — called only AFTER a fresh verified reinstall has succeeded.
    public func pruneStaleManagedVersions(runtimeID: String, keeping activeVersion: String) throws {
        try Self.validateSafePathSegment(runtimeID)
        try Self.validateSafePathSegment(activeVersion)
        let fm = FileManager.default
        guard isDirectoryAnchored(paths.runtimesDirectory, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Runtimes directory escapes the configured storage root.")
        }
        let runtimeRoot = paths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        guard isDirectoryAnchored(runtimeRoot, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Managed runtime directory '\(runtimeID)' escapes the configured storage root.")
        }
        guard let entries = try? fm.contentsOfDirectory(at: runtimeRoot, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries {
            let name = entry.lastPathComponent
            if name == "current" || name == activeVersion { continue }
            if !isRuntimePathPinned(entry.path) {
                try? fm.removeItem(at: entry)
            }
        }
    }

    /// Atomically rolls back `Runtimes/<runtimeID>/current` to `previous`.
    public func rollback(runtimeID: String) throws -> String {
        try Self.validateSafePathSegment(runtimeID)
        let fm = FileManager.default
        guard isDirectoryAnchored(paths.runtimesDirectory, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Runtimes directory escapes the configured storage root.")
        }
        let runtimeRoot = paths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        guard isDirectoryAnchored(runtimeRoot, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Managed runtime directory '\(runtimeID)' escapes the configured storage root.")
        }
        let currentLink = runtimeRoot.appendingPathComponent("current")
        let previousLink = runtimeRoot.appendingPathComponent("previous")

        guard let prevTarget = try? fm.destinationOfSymbolicLink(atPath: previousLink.path) else {
            throw RuntimeManagerError.noPreviousVersion(runtimeID)
        }
        try Self.validateSafePathSegment(prevTarget)
        let prevAbs = runtimeRoot.appendingPathComponent(prevTarget).standardizedFileURL
        guard fm.fileExists(atPath: prevAbs.path),
              Self.isManagedPathContained(prevAbs, inside: runtimeRoot),
              PathConfinement.isContained(prevAbs, inside: storageAnchorRoot)
        else {
            throw RuntimeManagerError.noPreviousVersion(runtimeID)
        }

        let oldCurrent = try? fm.destinationOfSymbolicLink(atPath: currentLink.path)
        try Self.atomicReplaceSymlink(at: currentLink, destination: prevTarget)
        if let oldCurrent, oldCurrent != prevTarget {
            try? Self.atomicReplaceSymlink(at: previousLink, destination: oldCurrent)
        }
        return prevTarget
    }

    /// Resolves the `.app` bundle path inside a newly promoted version directory when present.
    public func resolvedAppBundlePath(inside versionDirectory: URL) -> String? {
        findContainedAppBundle(inside: versionDirectory, fileManager: .default)?.path
    }

    /// Uninstalls a Lar-managed runtime under `Runtimes/<runtimeID>/` (NEVER touches `/Applications` or system tools).
    /// Anchors containment to `storageAnchorRoot` (rejecting symlinked `Runtimes/` or `Runtimes/<runtimeID>` parents
    /// so external files can never be deleted), and refuses with `.runtimeInUse` while pinned by an active session.
    /// When `removeManagedData` is `true`, also removes `<StorageRoot>/EmulatorData/<runtimeID>/` after verifying
    /// no protected path (such as a custom Save Vault) overlaps it.
    public func uninstallManagedRuntime(
        runtimeID: String,
        removeManagedData: Bool = false,
        protectedPaths: [URL] = []
    ) throws {
        try Self.validateSafePathSegment(runtimeID)
        guard paths.isStorageRootAvailable else {
            throw RuntimeManagerError.downloadFailed("Your storage location isn't available. Reconnect the drive before uninstalling.")
        }
        let fm = FileManager.default
        guard isDirectoryAnchored(paths.runtimesDirectory, fileManager: fm) else {
            throw RuntimeManagerError.unsafeArchiveEntry("Refused to uninstall: Runtimes directory escapes the configured storage root.")
        }
        let runtimeRoot = paths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        let runtimeExists = (try? fm.attributesOfItem(atPath: runtimeRoot.path)) != nil
        if runtimeExists {
            guard isDirectoryAnchored(runtimeRoot, fileManager: fm) else {
                throw RuntimeManagerError.unsafeArchiveEntry("Refused to uninstall: managed runtime path '\(runtimeID)' escapes the configured storage root.")
            }

            let canonicalRoot = runtimeRoot.resolvingSymlinksInPath().standardizedFileURL.path
            let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
            for (pinned, sessions) in pinnedSessionsByPath where !sessions.isEmpty {
                let canonicalPinned = URL(fileURLWithPath: pinned).resolvingSymlinksInPath().standardizedFileURL.path
                if canonicalPinned == canonicalRoot || canonicalPinned.hasPrefix(prefix) {
                    throw RuntimeManagerError.runtimeInUse(runtimeID)
                }
            }
            if isRuntimePathPinned(runtimeRoot.path) {
                throw RuntimeManagerError.runtimeInUse(runtimeID)
            }

            // Preflight protected-path overlap on `Runtimes/<runtimeID>` BEFORE deleting anything!
            try ConfigFileWriter.validateNoProtectedPathOverlap(for: runtimeRoot, protectedPaths: protectedPaths)
        }

        // For non-emulator PC tools (`proton-arm64`, `depotdownloader-arm64`), `EmulatorData/<id>`
        // only holds `.lar-configured.json` (prefixes and libraries stay safe under `Prefixes/` and `Library/`).
        let shouldCleanMarkerOnly = (runtimeID == "proton-arm64" || runtimeID == "depotdownloader-arm64")
        let willRemoveManagedData = removeManagedData || shouldCleanMarkerOnly

        // Preflight `EmulatorData/<runtimeID>` confinement and protected-path overlap BEFORE deleting the runtime!
        if willRemoveManagedData {
            try ConfigFileWriter.preflightRemoveManagedDataDirectory(
                runtimeID: runtimeID,
                paths: paths,
                protectedPaths: protectedPaths
            )
        }

        if runtimeExists {
            try fm.removeItem(at: runtimeRoot)
        }

        if willRemoveManagedData {
            try RuntimeConfigurationService().removeManagedData(
                runtimeID: runtimeID,
                paths: paths,
                protectedPaths: protectedPaths
            )
        }
    }

    private static func validateSafePathSegment(_ segment: String) throws {
        guard !segment.isEmpty,
              segment != ".",
              segment != "..",
              !segment.contains("/"),
              !segment.contains("\\"),
              !segment.contains("\0")
        else {
            throw RuntimeManagerError.invalidIdentifier(segment)
        }
    }

    private static func atomicReplaceSymlink(at linkURL: URL, destination: String) throws {
        let fm = FileManager.default
        let tempLink = linkURL.deletingLastPathComponent()
            .appendingPathComponent(".\(linkURL.lastPathComponent).tmp-\(UUID().uuidString.lowercased())")
        try? fm.removeItem(at: tempLink)
        try fm.createSymbolicLink(atPath: tempLink.path, withDestinationPath: destination)
        let rc = tempLink.path.withCString { src in
            linkURL.path.withCString { dst in
                Darwin.rename(src, dst)
            }
        }
        if rc != 0 {
            let err = String(cString: strerror(errno))
            try? fm.removeItem(at: tempLink)
            throw RuntimeManagerError.extractionFailed("Atomic symlink swap failed: \(err)")
        }
    }

    /// Inspects every entry in a `.zip` or `.tar*` archive BEFORE extraction to block absolute paths,
    /// `..` traversal, non-allowlisted entry types (hardlinks/devices/FIFOs), and multi-hop/dangling symlinks
    /// escaping `stagingDir` (zip-slip protection).
    public static func extractArchiveSafely(archiveURL: URL, into stagingDir: URL) throws {
        try extractArchiveSafely(archiveURL: archiveURL, into: stagingDir, activeProcess: nil)
    }

    private static func extractArchiveSafely(
        archiveURL: URL,
        into stagingDir: URL,
        activeProcess: ActiveSubprocessBox?
    ) throws {
        // 1. Inspect exact entry paths via `tar -tf` (handles spaces in filenames cleanly).
        let nameOut = try runTar(["-tf", archiveURL.path], activeProcess: activeProcess)
        let exactNames = nameOut.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        for entryPath in exactNames {
            try validateRelativeArchiveEntry(entryPath)
        }

        // 2. Inspect entry types via `tar -tvf` with an explicit allowlist: ONLY regular files (-),
        //    directories (d), and relative symlinks (l). Rejects hardlinks (h), devices (b/c), FIFOs (p), etc.
        let verboseOut = try runTar(["-tvf", archiveURL.path], activeProcess: activeProcess)
        let verboseLines = verboseOut.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        for line in verboseLines {
            guard let firstChar = line.first else { continue }
            guard firstChar == "-" || firstChar == "d" || firstChar == "l" else {
                throw RuntimeManagerError.unsafeArchiveEntry(line)
            }
        }

        _ = try runTar(["-xf", archiveURL.path, "-C", stagingDir.path], activeProcess: activeProcess)

        // 3. Post-extraction component-walking confinement audit across EVERY extracted symlink
        //    (defeats 2-hop and dangling symlink chains like `a/hop1 -> ..` + `a/escape -> hop1/../outside`!).
        try auditSymlinksContained(inside: stagingDir)
    }

    public static func auditSymlinksContained(inside stagingDir: URL) throws {
        let fm = FileManager.default
        let canonicalStaging = stagingDir.resolvingSymlinksInPath().standardizedFileURL
        if let enumerator = fm.enumerator(at: canonicalStaging, includingPropertiesForKeys: nil) {
            for case let itemURL as URL in enumerator {
                let attrs = try fm.attributesOfItem(atPath: itemURL.path)
                if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                    let rawTarget = try fm.destinationOfSymbolicLink(atPath: itemURL.path)
                    guard PathConfinement.isSymlinkContained(
                        linkURL: itemURL,
                        rawTarget: rawTarget,
                        inside: canonicalStaging
                    ) else {
                        throw RuntimeManagerError.unsafeArchiveEntry("\(itemURL.lastPathComponent) -> \(rawTarget)")
                    }
                }
            }
        }
    }

    private static func runTar(_ args: [String], activeProcess: ActiveSubprocessBox? = nil) throws -> String {
        try Task.checkCancellation()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = args
        activeProcess?.set(proc)
        let res = ProcessPipeReader.runAndDrain(proc)
        activeProcess?.clear()
        try Task.checkCancellation()
        guard res.exitCode == 0 else {
            let msg = res.stderr.isEmpty ? "tar exited with status \(res.exitCode)" : res.stderr
            throw RuntimeManagerError.extractionFailed(msg)
        }
        return res.stdout
    }

    private static func validateRelativeArchiveEntry(_ entry: String) throws {
        guard !entry.isEmpty, !entry.hasPrefix("/") else {
            throw RuntimeManagerError.unsafeArchiveEntry(entry)
        }
        for comp in entry.split(separator: "/") {
            if comp == ".." {
                throw RuntimeManagerError.unsafeArchiveEntry(entry)
            }
        }
    }

    public static func sha256Hex(ofFileAt url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = SHA256()
        while let chunk = try fh.read(upToCount: 256 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    internal static func bundleVersionString(at appURL: URL) -> String? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let shortVer = (plist["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let buildVer = (plist["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let shortVer, !shortVer.isEmpty, let buildVer, !buildVer.isEmpty,
           buildVer.count > shortVer.count,
           buildVer.lowercased().hasPrefix(shortVer.lowercased()) {
            let remainder = buildVer.dropFirst(shortVer.count)
            if let first = remainder.first, first.isLetter || first == "-" {
                return buildVer
            }
        }
        if let shortVer, !shortVer.isEmpty { return shortVer }
        if let buildVer, !buildVer.isEmpty { return buildVer }
        return nil
    }

    private static func hasBundleExecutable(at appURL: URL) -> Bool {
        let fm = FileManager.default
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let execName = plist["CFBundleExecutable"] as? String,
           !execName.isEmpty {
            return fm.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/MacOS/\(execName)").path)
        }
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(at: macOSDir, includingPropertiesForKeys: nil) else {
            return false
        }
        return entries.contains { fm.isExecutableFile(atPath: $0.path) }
    }
}

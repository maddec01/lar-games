import CryptoKit
import Darwin
import Foundation

public struct RuntimeCatalogEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let version: String
    public let displayName: String
    public let downloadURL: String?
    public let sha256: String?
    public let requiredCodeSignBinaries: [String]
    public let expectedTeamID: String?
    public let requiredEntitlements: [String]
    public let notes: String

    public init(
        id: String,
        version: String,
        displayName: String,
        downloadURL: String? = nil,
        sha256: String? = nil,
        requiredCodeSignBinaries: [String] = [],
        expectedTeamID: String? = nil,
        requiredEntitlements: [String] = [],
        notes: String
    ) {
        self.id = id
        self.version = version
        self.displayName = displayName
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.requiredCodeSignBinaries = requiredCodeSignBinaries
        self.expectedTeamID = expectedTeamID
        self.requiredEntitlements = requiredEntitlements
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
    case codeSignatureInvalid(String)
    case runtimeInUse(String)
    case noPreviousVersion(String)
    case invalidDownloadURL(String)

    public var errorDescription: String? {
        switch self {
        case let .hashMismatch(expected, actual):
            return "SHA-256 verification failed (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case let .unsafeArchiveEntry(entry):
            return "Blocked unsafe archive path '\(entry)' (zip-slip protection)."
        case let .extractionFailed(msg):
            return "Archive extraction failed: \(msg)"
        case let .codeSignatureInvalid(msg):
            return "Code signature verification failed: \(msg)"
        case let .runtimeInUse(id):
            return "Cannot modify runtime '\(id)' while an active game session is using it."
        case let .noPreviousVersion(id):
            return "No previous managed version available to roll back for '\(id)'."
        case let .invalidDownloadURL(url):
            return "Blocked non-HTTPS runtime download URL: \(url)"
        }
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

/// Verifies macOS code signatures, Team IDs, and entitlements directly via `/usr/bin/codesign`
/// without ever modifying or re-signing binaries.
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

            let verifyOut = Self.runCodesign(["--verify", "--strict", resolvedPath])
            guard verifyOut.exitCode == 0 else {
                return CodeSignCheckResult(
                    isValid: false,
                    teamID: nil,
                    entitlements: [],
                    detail: verifyOut.stderr.isEmpty ? "codesign --verify failed (\(verifyOut.exitCode))" : verifyOut.stderr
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
                let entOut = Self.runCodesign(["-d", "--entitlements", "-", resolvedPath])
                let entText = entOut.stdout + "\n" + entOut.stderr
                for key in requiredEntitlements {
                    if entText.contains(key) {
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
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (
                proc.terminationStatus,
                String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            )
        } catch {
            return (-1, "", error.localizedDescription)
        }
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

/// Manages runtime discovery, binary signature verification, SHA-256 verified staging, zip-slip–safe extraction,
/// active-session pinning, and atomic `current` / `previous` rollback (`docs/ARCHITECTURE.md` §3).
public actor RuntimeManager {
    public static let protiumRuntimeDefaultPath = "/Applications/Protium.app/Contents/SharedSupport/runtime"
    public static let protiumExpectedTeamID = "922Z3D8FB9"
    public static let protiumRequiredEntitlements = [
        "com.apple.developer.cross-architecture-support",
        "com.apple.security.custom-x18-abi-toggle",
    ]

    public let paths: LarGamesPaths
    public let hostCapabilities: HostCapabilities
    private let codeSignVerifier: any CodeSignVerifying
    private let protiumRuntimeOverridePath: String?
    private let applicationsDirectory: URL
    private let retroArchCoresDirectory: URL
    private var pinnedRuntimePaths: Set<String> = []

    /// Trusted bundled catalog shipped inside the Developer ID–signed app bundle (never unsigned remote JSON).
    public static let bundledCatalog: [RuntimeCatalogEntry] = [
        RuntimeCatalogEntry(
            id: "proton-arm64",
            version: "protium-signed",
            displayName: "ARM64 Proton / FEX + Metal",
            requiredCodeSignBinaries: [
                "bin/wine",
                "bin/wineserver",
                "lib/wine/aarch64-unix/lsteamclient.so",
            ],
            expectedTeamID: protiumExpectedTeamID,
            requiredEntitlements: protiumRequiredEntitlements,
            notes: "Intact signed ARM64 Wine + FEX + Metal runtime (never re-signed; requires macOS 27+ Apple silicon)."
        ),
        RuntimeCatalogEntry(
            id: "depotdownloader-arm64",
            version: "3.4.0",
            displayName: "DepotDownloader (ARM64)",
            notes: "Managed arm64 DepotDownloader for Windows Steam depot downloads with QR / Steam Guard."
        ),
        RuntimeCatalogEntry(
            id: "retroarch",
            version: "local",
            displayName: "RetroArch + libretro Cores",
            notes: "Multi-console emulator with isolated per-session configs."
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
    ]

    public init(
        paths: LarGamesPaths = .defaultLocal(),
        hostCapabilities: HostCapabilities = .current,
        codeSignVerifier: any CodeSignVerifying = SystemCodeSignVerifier(),
        protiumRuntimeOverridePath: String? = nil,
        applicationsDirectory: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
        retroArchCoresDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch/cores", isDirectory: true)
    ) {
        self.paths = paths
        self.hostCapabilities = hostCapabilities
        self.codeSignVerifier = codeSignVerifier
        self.protiumRuntimeOverridePath = protiumRuntimeOverridePath
        self.applicationsDirectory = applicationsDirectory
        self.retroArchCoresDirectory = retroArchCoresDirectory
    }

    public func pinRuntimePath(_ path: String) {
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        pinnedRuntimePaths.insert(canonical)
    }

    public func unpinRuntimePath(_ path: String) {
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        pinnedRuntimePaths.remove(canonical)
    }

    public func isRuntimePathPinned(_ path: String) -> Bool {
        let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        return pinnedRuntimePaths.contains(canonical)
    }

    /// Resolves and verifies the intact signed ARM64 Proton/FEX + Metal runtime.
    /// Order: (1) managed `Runtimes/proton-arm64/current`, (2) auto-detected signed Protium runtime.
    /// Individually verifies `codesign` on `wine` (Team ID + Apple restricted entitlements), `wineserver`, and `lsteamclient.so`.
    public func resolveWindowsProtonRuntime() async -> RuntimeStatus {
        guard hostCapabilities.supportsWindowsARM64Runtime else {
            return .unsupportedHost(
                reason: "Native ARM64 Windows runtime requires Apple silicon and macOS 27+ (current: macOS \(hostCapabilities.macOSMajorVersion).\(hostCapabilities.macOSMinorVersion))."
            )
        }

        let managedCurrent = paths.runtimesDirectory
            .appendingPathComponent("proton-arm64/current", isDirectory: true)
        let protiumPath = protiumRuntimeOverridePath ?? Self.protiumRuntimeDefaultPath

        let candidates: [(path: String, source: RuntimeSource, version: String)] = [
            (managedCurrent.path, .managed, "managed"),
            (protiumPath, .externalProtium, "Protium Signed"),
        ]

        var lastSignatureFailure: String?
        for cand in candidates {
            let rootURL = URL(fileURLWithPath: cand.path, isDirectory: true).resolvingSymlinksInPath()
            let winePath = rootURL.appendingPathComponent("bin/wine").path
            let wineserverPath = rootURL.appendingPathComponent("bin/wineserver").path
            let lsteamclientPath = rootURL.appendingPathComponent("lib/wine/aarch64-unix/lsteamclient.so").path
            let fm = FileManager.default
            guard fm.fileExists(atPath: winePath), fm.fileExists(atPath: wineserverPath) else {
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

            if fm.fileExists(atPath: lsteamclientPath) {
                let steamBridgeCheck = await codeSignVerifier.verifyBinary(
                    atPath: lsteamclientPath,
                    expectedTeamID: Self.protiumExpectedTeamID,
                    requiredEntitlements: []
                )
                guard steamBridgeCheck.isValid else {
                    lastSignatureFailure = "lsteamclient.so: \(steamBridgeCheck.detail)"
                    continue
                }
            }

            return .ready(version: cand.version, path: rootURL.path, source: cand.source)
        }

        if let failure = lastSignatureFailure {
            return .invalidSignature(detail: failure)
        }
        return .missing(
            guidance: "Install Protium.app or a signed ARM64 Proton/FEX runtime to play Windows Steam games natively on Apple silicon."
        )
    }

    public func resolveEmulatorApp(names: [String], managedID: String) -> RuntimeStatus {
        let fm = FileManager.default
        let managedCurrent = paths.runtimesDirectory
            .appendingPathComponent("\(managedID)/current", isDirectory: true)
        if fm.fileExists(atPath: managedCurrent.path) {
            if let apps = try? fm.contentsOfDirectory(at: managedCurrent, includingPropertiesForKeys: nil),
               let app = apps.first(where: { $0.pathExtension.lowercased() == "app" }) {
                let ver = Self.bundleShortVersion(at: app) ?? "managed"
                return .ready(version: ver, path: app.path, source: .managed)
            }
        }

        for name in names {
            let appURL = applicationsDirectory.appendingPathComponent("\(name).app", isDirectory: true)
            if fm.fileExists(atPath: appURL.path) {
                let ver = Self.bundleShortVersion(at: appURL) ?? "Installed"
                return .ready(version: ver, path: appURL.path, source: .systemApplication)
            }
        }

        return .missing(guidance: "Install \(names.first ?? managedID) in /Applications to launch games for this platform.")
    }

    public func resolveDepotDownloaderBinary() -> RuntimeStatus {
        let fm = FileManager.default
        let managed = paths.runtimesDirectory
            .appendingPathComponent("depotdownloader-arm64/current/DepotDownloader")
        if fm.isExecutableFile(atPath: managed.path) {
            return .ready(version: "managed", path: managed.path, source: .managed)
        }
        for systemCandidate in ["/opt/homebrew/bin/DepotDownloader", "/usr/local/bin/DepotDownloader"] {
            if fm.isExecutableFile(atPath: systemCandidate) {
                return .ready(version: "Homebrew", path: systemCandidate, source: .systemApplication)
            }
        }
        return .missing(guidance: "Install managed arm64 DepotDownloader to download Windows Steam depots directly.")
    }

    public func installedRetroArchCoreNames() -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: retroArchCoresDirectory.path) else {
            return []
        }
        return entries.filter { $0.hasSuffix("_libretro.dylib") }.sorted()
    }

    /// Detects every runner's live runtime readiness for the Runtimes & Updates view.
    public func inspectAllRuntimes() async -> [DetectedRuntimeSummary] {
        let nativeStatus: RuntimeStatus = hostCapabilities.supportsNativeAndEmulators
            ? .ready(
                version: "macOS \(hostCapabilities.macOSMajorVersion).\(hostCapabilities.macOSMinorVersion)",
                path: "/System/Library/CoreServices",
                source: .builtin
            )
            : .unsupportedHost(reason: "Requires Apple silicon and macOS 15+.")

        let protonStatus = await resolveWindowsProtonRuntime()
        let retroArchStatus = resolveEmulatorApp(names: ["RetroArch"], managedID: "retroarch")
        let ppssppStatus = resolveEmulatorApp(names: ["PPSSPPSDL", "PPSSPP"], managedID: "ppsspp")
        let dolphinStatus = resolveEmulatorApp(names: ["Dolphin"], managedID: "dolphin")
        let switchStatus = resolveEmulatorApp(names: ["Ryujinx", "Eden", "Sudachi"], managedID: "switch-metal")
        let coreCount = installedRetroArchCoreNames().count

        return [
            DetectedRuntimeSummary(
                runnerID: .nativeMacOS,
                displayName: "Native macOS",
                status: nativeStatus,
                detail: "Direct macOS .app and Steam macOS build execution (zero Steam hacks)."
            ),
            DetectedRuntimeSummary(
                runnerID: .windowsProton,
                displayName: "ARM64 Windows Proton / FEX + Metal",
                status: protonStatus,
                detail: protonDetail(for: protonStatus),
                canRollback: hasPreviousVersion(runtimeID: "proton-arm64")
            ),
            DetectedRuntimeSummary(
                runnerID: .retroArch,
                displayName: "RetroArch",
                status: retroArchStatus,
                detail: retroArchStatus.isReady
                    ? "\(coreCount) libretro core\(coreCount == 1 ? "" : "s") detected; isolated per-session configs enabled."
                    : "Install RetroArch.app to play Nintendo, Sega, PlayStation, Arcade, and handheld ROMs.",
                canRollback: hasPreviousVersion(runtimeID: "retroarch")
            ),
            DetectedRuntimeSummary(
                runnerID: .ppsspp,
                displayName: "PPSSPP",
                status: ppssppStatus,
                detail: "PlayStation Portable native Apple silicon emulator.",
                canRollback: hasPreviousVersion(runtimeID: "ppsspp")
            ),
            DetectedRuntimeSummary(
                runnerID: .dolphin,
                displayName: "Dolphin",
                status: dolphinStatus,
                detail: "GameCube and Wii native Apple silicon emulator.",
                canRollback: hasPreviousVersion(runtimeID: "dolphin")
            ),
            DetectedRuntimeSummary(
                runnerID: .switchMetal,
                displayName: "Switch Emulator (Detection Only)",
                status: switchStatus,
                detail: "Detects user-installed Ryujinx, Eden, or Sudachi in /Applications. Never downloads emulators, keys, or firmware."
            ),
        ]
    }

    private func protonDetail(for status: RuntimeStatus) -> String {
        switch status {
        case let .ready(_, _, source):
            if source == .externalProtium {
                return "Verified intact Protium runtime (Team \(Self.protiumExpectedTeamID), Apple FEX entitlements confirmed)."
            }
            return "Verified managed ARM64 Proton/FEX + Metal runtime."
        case let .invalidSignature(detail):
            return "Signature verification failed: \(detail)"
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

    /// Validates an archive's SHA-256 digest, inspects all entries for zip-slip / symlink escapes,
    /// extracts into `Runtimes/.staging/<uuid>`, verifies any required binary signatures, and atomically
    /// promotes to `Runtimes/<runtimeID>/current` while preserving `previous` for one-click rollback.
    public func installVerifiedArchive(
        archiveURL: URL,
        expectedSHA256: String,
        runtimeID: String,
        version: String,
        requiredCodeSignBinaries: [String] = [],
        expectedTeamID: String? = nil,
        requiredEntitlements: [String] = []
    ) async throws -> URL {
        let actualHash = try Self.sha256Hex(ofFileAt: archiveURL)
        guard actualHash.lowercased() == expectedSHA256.lowercased() else {
            throw RuntimeManagerError.hashMismatch(expected: expectedSHA256, actual: actualHash)
        }

        let fm = FileManager.default
        let stagingDir = paths.runtimesDirectory
            .appendingPathComponent(".staging/\(UUID().uuidString.lowercased())", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try Self.extractArchiveSafely(archiveURL: archiveURL, into: stagingDir)

        for relBinary in requiredCodeSignBinaries {
            let binURL = stagingDir.appendingPathComponent(relBinary)
            let check = await codeSignVerifier.verifyBinary(
                atPath: binURL.path,
                expectedTeamID: expectedTeamID,
                requiredEntitlements: requiredEntitlements
            )
            guard check.isValid else {
                throw RuntimeManagerError.codeSignatureInvalid("\(relBinary): \(check.detail)")
            }
        }

        let runtimeRoot = paths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        try fm.createDirectory(at: runtimeRoot, withIntermediateDirectories: true)

        let versionedDest = runtimeRoot.appendingPathComponent(version, isDirectory: true)
        if fm.fileExists(atPath: versionedDest.path) {
            if isRuntimePathPinned(versionedDest.path) {
                throw RuntimeManagerError.runtimeInUse(runtimeID)
            }
            try fm.removeItem(at: versionedDest)
        }
        try fm.moveItem(at: stagingDir, to: versionedDest)

        let currentLink = runtimeRoot.appendingPathComponent("current")
        let previousLink = runtimeRoot.appendingPathComponent("previous")

        if let existingTarget = try? fm.destinationOfSymbolicLink(atPath: currentLink.path),
           existingTarget != version {
            // Atomically update `previous` symlink to the old version without deleting pinned in-use versions.
            try Self.atomicReplaceSymlink(at: previousLink, destination: existingTarget)
        }
        try Self.atomicReplaceSymlink(at: currentLink, destination: version)
        return versionedDest
    }

    /// Atomically rolls back `Runtimes/<runtimeID>/current` to `previous`.
    public func rollback(runtimeID: String) throws -> String {
        let fm = FileManager.default
        let runtimeRoot = paths.runtimesDirectory.appendingPathComponent(runtimeID, isDirectory: true)
        let currentLink = runtimeRoot.appendingPathComponent("current")
        let previousLink = runtimeRoot.appendingPathComponent("previous")

        guard let prevTarget = try? fm.destinationOfSymbolicLink(atPath: previousLink.path) else {
            throw RuntimeManagerError.noPreviousVersion(runtimeID)
        }
        let prevAbs = runtimeRoot.appendingPathComponent(prevTarget).standardizedFileURL
        guard fm.fileExists(atPath: prevAbs.path) else {
            throw RuntimeManagerError.noPreviousVersion(runtimeID)
        }

        let oldCurrent = try? fm.destinationOfSymbolicLink(atPath: currentLink.path)
        try Self.atomicReplaceSymlink(at: currentLink, destination: prevTarget)
        if let oldCurrent, oldCurrent != prevTarget {
            try? Self.atomicReplaceSymlink(at: previousLink, destination: oldCurrent)
        }
        return prevTarget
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
    /// `..` traversal, hardlinks/special files, and symlinks escaping `stagingDir` (zip-slip protection).
    public static func extractArchiveSafely(archiveURL: URL, into stagingDir: URL) throws {
        // 1. Inspect exact entry paths via `tar -tf` (handles spaces in filenames cleanly).
        let nameOut = try runTar(["-tf", archiveURL.path])
        for rawLine in nameOut.split(separator: "\n") {
            let entryPath = String(rawLine)
            guard !entryPath.isEmpty else { continue }
            try validateRelativeArchiveEntry(entryPath)
        }

        // 2. Inspect entry types & symlink targets via `tar -tvf` (block hardlinks, device nodes, FIFOs, and escaping symlinks).
        let verboseOut = try runTar(["-tvf", archiveURL.path])
        for rawLine in verboseOut.split(separator: "\n") {
            let line = String(rawLine)
            guard let firstChar = line.first else { continue }
            // Allow only regular files (-), directories (d), and verified relative symlinks (l).
            if firstChar == "h" || firstChar == "b" || firstChar == "c" || firstChar == "p" {
                throw RuntimeManagerError.unsafeArchiveEntry(line)
            }
            if firstChar == "l" {
                // BSD `tar -tvf`: perms links user group size mon day time name -> target
                let fields = line.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
                guard let pathPart = fields.last else {
                    throw RuntimeManagerError.unsafeArchiveEntry(line)
                }
                let pathText = String(pathPart)
                guard let arrowRange = pathText.range(of: " -> ") else {
                    throw RuntimeManagerError.unsafeArchiveEntry(pathText)
                }
                let entryPath = String(pathText[..<arrowRange.lowerBound])
                let linkTarget = String(pathText[arrowRange.upperBound...])
                try validateRelativeArchiveEntry(entryPath)
                try validateLinkTarget(linkTarget, fromEntry: entryPath, stagingDir: stagingDir)
            }
        }

        _ = try runTar(["-xf", archiveURL.path, "-C", stagingDir.path])

        // 3. Post-extraction confinement audit: check EVERY symlink (including dangling ones!) via `destinationOfSymbolicLink`.
        let fm = FileManager.default
        let canonicalStaging = stagingDir.resolvingSymlinksInPath().standardizedFileURL
        let prefix = canonicalStaging.path.hasSuffix("/") ? canonicalStaging.path : canonicalStaging.path + "/"
        if let enumerator = fm.enumerator(at: canonicalStaging, includingPropertiesForKeys: nil) {
            for case let itemURL as URL in enumerator {
                let attrs = try fm.attributesOfItem(atPath: itemURL.path)
                if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                    let rawTarget = try fm.destinationOfSymbolicLink(atPath: itemURL.path)
                    guard !rawTarget.hasPrefix("/") else {
                        throw RuntimeManagerError.unsafeArchiveEntry("\(itemURL.lastPathComponent) -> \(rawTarget)")
                    }
                    let logicalTarget = itemURL.deletingLastPathComponent()
                        .appendingPathComponent(rawTarget)
                        .standardizedFileURL
                    guard logicalTarget.path == canonicalStaging.path || logicalTarget.path.hasPrefix(prefix) else {
                        throw RuntimeManagerError.unsafeArchiveEntry("\(itemURL.lastPathComponent) -> \(rawTarget)")
                    }
                    let resolved = itemURL.resolvingSymlinksInPath().standardizedFileURL
                    guard resolved.path == canonicalStaging.path || resolved.path.hasPrefix(prefix) else {
                        throw RuntimeManagerError.unsafeArchiveEntry(itemURL.lastPathComponent)
                    }
                }
            }
        }
    }

    private static func runTar(_ args: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let msg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "tar failed"
            throw RuntimeManagerError.extractionFailed(msg)
        }
        return String(data: outData, encoding: .utf8) ?? ""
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

    private static func validateLinkTarget(_ target: String, fromEntry entry: String, stagingDir: URL) throws {
        guard !target.hasPrefix("/") else {
            throw RuntimeManagerError.unsafeArchiveEntry("\(entry) -> \(target)")
        }
        let canonicalRoot = stagingDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let entryParent = canonicalRoot.appendingPathComponent(entry).deletingLastPathComponent()
        let resolvedTarget = entryParent.appendingPathComponent(target).standardizedFileURL
        guard resolvedTarget.path == canonicalRoot.path || resolvedTarget.path.hasPrefix(rootPrefix) else {
            throw RuntimeManagerError.unsafeArchiveEntry("\(entry) -> \(target)")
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

    private static func bundleShortVersion(at appURL: URL) -> String? {
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (plist["CFBundleShortVersionString"] as? String) ?? (plist["CFBundleVersion"] as? String)
    }
}

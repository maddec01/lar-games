import Foundation

enum CustomSavePathExpander: Sendable {
    static func expand(_ raw: String, homePath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return homePath
        }
        if trimmed.hasPrefix("~/") {
            return URL(fileURLWithPath: homePath)
                .appendingPathComponent(String(trimmed.dropFirst(2)))
                .standardizedFileURL.path
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }
}

// MARK: - Ranked Executable Resolver (Windows / Lar-Owned Installs)

public enum ExecutableResolver: Sendable {
    private static let excludedTokens: [String] = [
        "vcredist", "dxsetup", "dotnet", "ueprereq", "ue4prereq", "directx",
        "crashhandler", "crashreport", "crashpad", "unins", "uninstall",
        "redist", "setup", "updater", "helper", "vc_redist", "physx",
        "openal", "easyanticheat_setup", "battleye_install", "unitycrashhandler",
    ]

    /// Scans `installPath` (depth <= 4) for candidate `.exe` (Windows) or `.app` (macOS) binaries,
    /// filtering out redistributables, crash handlers, and uninstallers, ranked by title similarity and shallowness.
    public static func rankedCandidates(
        in installPath: String,
        variant: BuildVariant,
        gameTitle: String
    ) -> [String] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: installPath, isDirectory: true).standardizedFileURL
        guard fm.fileExists(atPath: rootURL.path) else { return [] }

        let targetExt = variant == .windows ? "exe" : "app"
        let normalizedTitle = gameTitle.lowercased().filter { $0.isLetter || $0.isNumber }

        var scored: [(path: String, score: Int)] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= 4 else { return }
            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in entries {
                let ext = item.pathExtension.lowercased()
                let stem = item.deletingPathExtension().lastPathComponent
                let stemLower = stem.lowercased()

                if ext == targetExt {
                    if excludedTokens.contains(where: { stemLower.contains($0) }) {
                        continue
                    }
                    let normalizedStem = stemLower.filter { $0.isLetter || $0.isNumber }
                    var score = 100 - depth * 15
                    if !normalizedTitle.isEmpty {
                        if normalizedStem == normalizedTitle {
                            score += 120
                        } else if normalizedStem.contains(normalizedTitle) || normalizedTitle.contains(normalizedStem) {
                            score += 60
                        }
                    }
                    if stemLower.contains("win64-shipping") {
                        score += 50
                    }
                    if stemLower.contains("launcher") {
                        score -= 10
                    }
                    scored.append((item.path, score))
                    // Do not recurse inside `.app` bundles.
                    continue
                }

                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let dirLower = item.lastPathComponent.lowercased()
                    if dirLower == "_commonredist" || dirLower == "redist" || dirLower == "directx" || dirLower == "dotnet" {
                        continue
                    }
                    walk(item, depth: depth + 1)
                }
            }
        }

        walk(rootURL, depth: 0)
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.path < rhs.path
            }
            .map(\.path)
    }

    /// Resolves a relative compatibility-profile `launchTarget` strictly within `installPath`,
    /// rejecting absolute paths and `..` escapes.
    public static func resolveContainedProfileTarget(_ relativeTarget: String, inside installPath: String) throws -> String {
        guard !relativeTarget.hasPrefix("/") else {
            throw RunnerError.missingExecutable("Couldn't locate a valid executable for this game.")
        }
        let canonicalRoot = URL(fileURLWithPath: installPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let candidate = canonicalRoot.appendingPathComponent(relativeTarget).standardizedFileURL
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path.hasPrefix(rootPrefix), resolvedCandidate.path.hasPrefix(rootPrefix) else {
            throw RunnerError.missingExecutable("Couldn't locate a valid executable for this game.")
        }
        return candidate.path
    }
}

// MARK: - Wine Prefix Symlink Isolation (`docs/ARCHITECTURE.md` §2)

public enum WinePrefixIsolator: Sendable {
    /// Ensures `prefixURL` exists with `0700` permissions and scans ALL entries under
    /// `drive_c/users/<user>/` (recursively up to depth 2), replacing any symlink whose resolved target
    /// escapes `prefixURL` with a real isolated directory inside the prefix so Windows games can NEVER
    /// write into `~/Documents`, `~/Desktop`, or cross-contaminate saves across games.
    @discardableResult
    public static func isolatePrefix(at prefixURL: URL) throws -> Int {
        let fm = FileManager.default
        let canonicalPrefix = prefixURL.standardizedFileURL
        try fm.createDirectory(at: canonicalPrefix, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: canonicalPrefix.path)

        let resolvedPrefix = canonicalPrefix.resolvingSymlinksInPath().standardizedFileURL
        let prefixRoot = resolvedPrefix.path.hasSuffix("/") ? resolvedPrefix.path : resolvedPrefix.path + "/"

        // Reject escaping symlinks at `drive_c` or `drive_c/users` themselves before recursing.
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
            // Pre-create isolated skeletons for both `steamuser` and the current macOS username
            // so first-boot `wineboot` never creates symlinks into `~/Documents` or `~/Desktop`.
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

        _ = prefixRoot
        try sanitizeDirectory(usersDir, depth: 0)
        return replacedCount
    }
}

/// Finishes setting up a game's Windows environment before the game starts.
///
/// Wine sets up a new prefix on first launch and marks it done *before* copying the 32-bit system files. If the
/// game is closed in those first seconds, Wine never finishes the job and 32-bit games can't start again.
public enum WinePrefixPreparer: Sendable {
    /// Present while setup runs, so an interrupted one is noticed even if the system files look complete.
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
        // Wine skips setup while its own marker looks current.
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
        // Finish even if the launch is cancelled: stopping halfway is what breaks a prefix.
        let status = await Task.detached { await exits.first { _ in true } }.value
        timeout.cancel()

        try? fm.removeItem(at: pending)
        guard status == 0, !needsSetup(prefixURL: prefixURL, runtimeURL: runtimeURL) else {
            try? Data().write(to: pending)
            throw RunnerError.runtimeUnavailable("Windows setup for this game didn't finish. Try again, or reinstall the Windows runtime in Runtimes & Updates.")
        }
    }
}

// MARK: - RetroArch Isolated Session Config (`docs/ARCHITECTURE.md` §6)

public enum RetroArchConfigIsolator: Sendable {
    /// All keys owned by Lar Games — stripped from any copied base `retroarch.cfg` AND written
    /// at the very top of the isolated session config (because RetroArch's parser keeps the FIRST occurrence!).
    public static let managedKeyPrefixes: [String] = [
        "cheevos_",
    ]

    public static let managedExactKeys: Set<String> = [
        "config_save_on_exit",
        "rgui_config_directory",
        "core_options_path",
        "libretro_directory",
        "menu_show_online_updater",
        "notification_show_autoconfig",
        "check_firmware_before_boot",
        "video_fullscreen",
        "video_windowed_fullscreen",
        "video_window_show_decorations",
        "video_window_auto_width_max",
        "video_window_auto_height_max",
        "video_window_save_positions",
        "video_window_custom_size_enable",
        "video_windowed_position_x",
        "video_windowed_position_y",
        "video_windowed_position_width",
        "video_windowed_position_height",
    ]

    public struct SessionConfigResult: Sendable, Equatable {
        public let sessionDirectory: URL
        public let configURL: URL
        public let savedConfigsDirectory: URL
        public let coreOptionsURL: URL
    }

    private static func seed(_ source: URL, to destination: URL, transform: (String) -> String) {
        guard let text = try? String(contentsOf: source, encoding: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(transform(text).utf8).write(to: destination, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// Drops includes, keys Lar Games manages, and save locations, which Save Vault reads from the main config.
    static func keptOverrideLines(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("#include") { return false }
            guard let equals = trimmed.firstIndex(of: "=") else { return true }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            return !managedExactKeys.contains(key)
                && !(managedKeyPrefixes + ["savefile", "savestate", "sort_save"]).contains { key.hasPrefix($0) }
        }.joined(separator: "\n")
    }

    /// Presets point at shaders relative to their own folder, which changes in the session copy.
    static func absoluteShaderPaths(_ text: String, presetDirectory: URL) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line -> String in
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[1].isEmpty, !parts[1].hasPrefix("/") else { return String(line) }
            let target = presetDirectory.appendingPathComponent(String(parts[1])).standardizedFileURL
            guard parts[1].contains("."), FileManager.default.fileExists(atPath: target.path) else { return String(line) }
            return "\(parts[0])\"\(target.path)\"\(parts[2])"
        }.joined(separator: "\n")
    }

    /// Creates `RunTmp/<sessionId>/` (`0700`), copies & strips the user's base `retroarch.cfg`
    /// (removing all Lar-managed keys AND all `#include` directives), prepends Lar's managed keys
    /// AT THE TOP of `RunTmp/<sessionId>/retroarch.cfg` (`0600`), redirects `rgui_config_directory`
    /// inside the ephemeral session directory, and seeds read-only non-secret core options.
    public static func prepareSessionConfig(
        sessionID: String,
        ephemeralRunRoot: URL,
        userBaseConfigURL: URL,
        userCoreOptionsURL: URL,
        displayPolicy: DisplayPolicy,
        screenMetrics: DisplayScreenMetrics = .defaultMacDisplay,
        libretroDirectory: URL? = nil,
        credentialHandoff: RunnerCredentialHandoff?
    ) throws -> SessionConfigResult {
        let fm = FileManager.default
        let sessionDir = ephemeralRunRoot.appendingPathComponent(sessionID, isDirectory: true)
        let savedConfigsDir = sessionDir.appendingPathComponent("saved_configs", isDirectory: true)
        let configURL = sessionDir.appendingPathComponent("retroarch.cfg", isDirectory: false)
        let coreOptionsURL = sessionDir.appendingPathComponent("retroarch-core-options.cfg", isDirectory: false)

        try fm.createDirectory(at: ephemeralRunRoot, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ephemeralRunRoot.path)
        try fm.createDirectory(at: savedConfigsDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDir.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: savedConfigsDir.path)

        // Seed ephemeral core options from user's global non-secret core options AND per-core `.opt` files.
        if fm.fileExists(atPath: userCoreOptionsURL.path) {
            try? fm.copyItem(at: userCoreOptionsURL, to: coreOptionsURL)
        } else {
            try Data().write(to: coreOptionsURL, options: .atomic)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: coreOptionsURL.path)

        let userConfigParent = userBaseConfigURL.deletingLastPathComponent()
        if let subdirs = try? fm.contentsOfDirectory(at: userConfigParent, includingPropertiesForKeys: [.isDirectoryKey]) {
            for sub in subdirs {
                guard (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let files = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)
                else { continue }
                let destCoreDir = savedConfigsDir.appendingPathComponent(sub.lastPathComponent, isDirectory: true)
                for file in files {
                    let destination = destCoreDir.appendingPathComponent(file.lastPathComponent)
                    switch file.pathExtension.lowercased() {
                    case "opt":
                        try? fm.createDirectory(at: destCoreDir, withIntermediateDirectories: true)
                        try? fm.copyItem(at: file, to: destination)
                    case "cfg":
                        // Overrides load after the session config, so they must not carry keys Lar Games manages.
                        seed(file, to: destination) { keptOverrideLines($0) }
                    case "slangp", "glslp", "cgp":
                        seed(file, to: destination) { absoluteShaderPaths($0, presetDirectory: sub) }
                    default:
                        continue
                    }
                }
            }
        }

        // Build managed header lines WRITTEN FIRST so RetroArch's first-key-wins parser ALWAYS uses Lar's values!
        var headerLines: [String] = [
            "config_save_on_exit = \"false\"",
            "rgui_config_directory = \"\(escapeConfigValue(savedConfigsDir.path))\"",
            "core_options_path = \"\(escapeConfigValue(coreOptionsURL.path))\"",
            "menu_show_online_updater = \"false\"",
            "notification_show_autoconfig = \"false\"",
            "check_firmware_before_boot = \"false\"",
        ]
        if let libretroDirectory {
            headerLines.append("libretro_directory = \"\(escapeConfigValue(libretroDirectory.path))\"")
        }

        switch displayPolicy {
        case .desktopWindow:
            headerLines.append(contentsOf: [
                "video_fullscreen = \"false\"",
                "video_windowed_fullscreen = \"false\"",
                "video_window_show_decorations = \"true\"",
                "video_window_custom_size_enable = \"false\"",
                "video_window_save_positions = \"false\"",
            ])
        case .fullscreenWithMenuBar:
            let frame = screenMetrics.belowMenuBarFrame
            headerLines.append(contentsOf: [
                "video_fullscreen = \"false\"",
                "video_windowed_fullscreen = \"false\"",
                "video_window_show_decorations = \"false\"",
                "video_window_save_positions = \"true\"",
                "video_window_custom_size_enable = \"true\"",
                "video_window_auto_width_max = \"\(frame.width)\"",
                "video_window_auto_height_max = \"\(frame.height)\"",
                "video_windowed_position_x = \"\(frame.x)\"",
                "video_windowed_position_y = \"\(frame.y)\"",
                "video_windowed_position_width = \"\(frame.width)\"",
                "video_windowed_position_height = \"\(frame.height)\"",
            ])
        case .couchFullscreen, .entireScreen:
            headerLines.append(contentsOf: [
                "video_fullscreen = \"true\"",
                "video_windowed_fullscreen = \"true\"",
                "video_window_show_decorations = \"false\"",
                "video_window_custom_size_enable = \"false\"",
                "video_window_save_positions = \"false\"",
            ])
        }

        if let handoff = credentialHandoff,
           let username = handoff.retroAchievementsUsername, !username.isEmpty,
           let token = handoff.retroAchievementsToken, !token.isEmpty {
            headerLines.append(contentsOf: [
                "cheevos_enable = \"true\"",
                "cheevos_username = \"\(escapeConfigValue(username))\"",
                "cheevos_token = \"\(escapeConfigValue(token))\"",
                "cheevos_password = \"\"",
                "cheevos_hardcore_mode_enable = \"\(handoff.retroAchievementsHardcore ? "true" : "false")\"",
            ])
        } else {
            headerLines.append(contentsOf: [
                "cheevos_enable = \"false\"",
                "cheevos_username = \"\"",
                "cheevos_token = \"\"",
                "cheevos_password = \"\"",
            ])
        }

        var strippedBaseLines: [String] = []
        if fm.fileExists(atPath: userBaseConfigURL.path),
           let rawBase = try? String(contentsOf: userBaseConfigURL, encoding: .utf8) {
            for rawLine in rawBase.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                // Strip ALL `#include` directives (case-insensitive) so included sidecars cannot inject conflicting keys or tokens!
                if trimmed.lowercased().hasPrefix("#include") {
                    continue
                }
                if let eqIdx = trimmed.firstIndex(of: "=") {
                    let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces).lowercased()
                    if managedExactKeys.contains(key) || managedKeyPrefixes.contains(where: { key.hasPrefix($0) }) {
                        continue
                    }
                }
                strippedBaseLines.append(line)
            }
        }

        let fullContent = (headerLines + [""] + strippedBaseLines).joined(separator: "\n") + "\n"
        try Data(fullContent.utf8).write(to: configURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

        return SessionConfigResult(
            sessionDirectory: sessionDir,
            configURL: configURL,
            savedConfigsDirectory: savedConfigsDir,
            coreOptionsURL: coreOptionsURL
        )
    }

    private static func escapeConfigValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    /// Reads the user's effective `savefile_directory` and `savestate_directory` from `retroarch.cfg`
    /// (honoring `~` expansion, `"default"`, and `savefiles_in_content_dir` / `savestates_in_content_dir`)
    /// so save-container locks and PR 5 snapshots always target the real RetroArch save folders!
    public static func resolveEffectiveSaveDirectories(
        userBaseConfigURL: URL,
        userRetroArchRoot: URL,
        romURL: URL,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> (savesDir: String, statesDir: String) {
        var parsed: [String: String] = [:]
        if let raw = try? String(contentsOf: userBaseConfigURL, encoding: .utf8) {
            for rawLine in raw.split(whereSeparator: \.isNewline) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                      let eq = trimmed.firstIndex(of: "=")
                else { continue }
                let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                guard parsed[key] == nil else { continue } // RetroArch first-key-wins semantics!
                var val = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                parsed[key] = val
            }
        }

        func expandPath(_ rawValue: String?, fallback: URL) -> String {
            guard let rawValue, !rawValue.isEmpty, rawValue.lowercased() != "default" else {
                return fallback.standardizedFileURL.path
            }
            if rawValue == "~" {
                return homeDirectoryPath
            }
            if rawValue.hasPrefix("~/") {
                return URL(fileURLWithPath: homeDirectoryPath)
                    .appendingPathComponent(String(rawValue.dropFirst(2)))
                    .standardizedFileURL.path
            }
            return URL(fileURLWithPath: rawValue).standardizedFileURL.path
        }

        let contentDir = romURL.deletingLastPathComponent().standardizedFileURL.path
        let savesInContent = parsed["savefiles_in_content_dir"]?.lowercased() == "true"
        let statesInContent = parsed["savestates_in_content_dir"]?.lowercased() == "true"

        let savesDir = savesInContent
            ? contentDir
            : expandPath(parsed["savefile_directory"], fallback: userRetroArchRoot.appendingPathComponent("saves", isDirectory: true))
        let statesDir = statesInContent
            ? contentDir
            : expandPath(parsed["savestate_directory"], fallback: userRetroArchRoot.appendingPathComponent("states", isDirectory: true))

        return (savesDir, statesDir)
    }
}

// MARK: - 1. Native macOS Runner

public struct NativeMacOSRunner: GameRunner, Sendable {
    public let id: RunnerID = .nativeMacOS
    public let displayName: String = "Native macOS"
    public let supportedSystems: Set<PlatformSystem> = [.macOS]

    private let runtimeManager: RuntimeManager?
    private let paths: LarGamesPaths
    private let hostCapabilities: HostCapabilities
    private let profileStore: CompatibilityProfileStore

    public init(
        runtimeManager: RuntimeManager? = nil,
        paths: LarGamesPaths = .defaultLocal(),
        hostCapabilities: HostCapabilities = .current,
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore()
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.hostCapabilities = hostCapabilities
        self.profileStore = profileStore
    }

    public func runtimeStatus() async -> RuntimeStatus {
        guard hostCapabilities.supportsNativeAndEmulators else {
            return .unsupportedHost(reason: "Native macOS games require Apple silicon and macOS 26+.")
        }
        return .ready(
            version: "macOS \(hostCapabilities.macOSMajorVersion).\(hostCapabilities.macOSMinorVersion)",
            path: "/System/Library/CoreServices",
            source: .builtin
        )
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(
        request: InstallRequest,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        guard let appID = request.game.steamAppID else {
            throw RunnerError.installationNotSupported("Standalone macOS apps are added from local folders in Settings → Library.")
        }
        if request.preferLarManagedDepot, let runtimeManager {
            let status = await runtimeManager.resolveDepotDownloaderBinary()
            guard case let .ready(_, binaryPath, _, _) = status else {
                throw RunnerError.runtimeUnavailable("Windows Steam Downloader isn't installed yet. Install it in Runtimes & Updates.")
            }
            let installer = DepotDownloaderInstaller(depotDownloaderPath: binaryPath, paths: paths)
            return try await installer.installDepot(
                appID: appID,
                gameID: request.game.id,
                title: request.game.title,
                buildVariant: .macOS,
                progress: progress
            )
        }
        progress(InstallProgress(fractionCompleted: nil, message: "Opening Steam to install…"))
        return .handedOffToSteam(appID: appID)
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        guard hostCapabilities.supportsNativeAndEmulators else {
            throw RunnerError.unsupportedHost("Native macOS games require Apple silicon and macOS 26+.")
        }

        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()

        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)
        let protectedRoots = saveSpecs.map(\.path)

        var runnerOwned: [String: String] = ["LAR_SESSION_ID": sessionID]
        if let appID = game.steamAppID {
            runnerOwned["SteamAppId"] = "\(appID)"
            runnerOwned["SteamGameId"] = "\(appID)"
        }

        runnerOwned.merge(displayPolicy.sdlEnvironment) { _, new in new }

        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: runnerOwned
        )
        let args = (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? [])

        let nonEmptyCustomExe = installation.customExecutablePath.flatMap { $0.isEmpty ? nil : $0 }

        // Steam-owned macOS titles default to `steam://rungameid/<appId>` unless the user configured a custom executable.
        if installation.installOwner == .steam,
           let appID = game.steamAppID,
           nonEmptyCustomExe == nil,
           let steamURL = URL(string: "steam://rungameid/\(appID)") {
            let resolvedAppForBundle: String = {
                if let exe = installation.executablePath, !exe.isEmpty { return exe }
                if let profileTarget = effectiveProfile?.launchTarget, !profileTarget.isEmpty,
                   let contained = try? ExecutableResolver.resolveContainedProfileTarget(profileTarget, inside: installation.installPath) {
                    return contained
                }
                if let firstRanked = ExecutableResolver.rankedCandidates(in: installation.installPath, variant: .macOS, gameTitle: game.title).first {
                    return firstRanked
                }
                return installation.installPath
            }()
            let bundleID = Self.readBundleIdentifier(atPath: resolvedAppForBundle)
            return LaunchPlan(
                sessionID: sessionID,
                gameID: game.id,
                installationID: installation.id,
                runnerID: id,
                action: .openURL(steamURL),
                completionStrategy: .steamHandoff(appID: appID, expectedBundleID: bundleID),
                requestedDisplayPolicy: displayPolicy,
                effectiveDisplayPolicy: resolvedDisplay.effective,
                displayPolicySupport: resolvedDisplay.support,
                displayPolicyNote: resolvedDisplay.note,
                protectedSaveRoots: protectedRoots,
                trackedExecutablePath: resolvedAppForBundle,
                trackedBundleID: bundleID
            )
        }

        // Standalone macOS `.app` or `lar`-owned macOS build
        let targetPath: String
        if let explicit = nonEmptyCustomExe {
            targetPath = explicit
        } else if let profileTarget = effectiveProfile?.launchTarget, !profileTarget.isEmpty {
            targetPath = try ExecutableResolver.resolveContainedProfileTarget(profileTarget, inside: installation.installPath)
        } else if let exe = installation.executablePath, !exe.isEmpty {
            targetPath = exe
        } else {
            let ranked = ExecutableResolver.rankedCandidates(in: installation.installPath, variant: .macOS, gameTitle: game.title)
            if ranked.count == 1 {
                targetPath = ranked[0]
            } else if ranked.count > 1 {
                throw RunnerError.ambiguousExecutable(ranked)
            } else {
                throw RunnerError.missingExecutable("Could not locate a macOS application in \(installation.installPath).")
            }
        }

        let targetURL = URL(fileURLWithPath: targetPath)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw RunnerError.missingExecutable("Application not found at \(targetURL.path).")
        }
        let targetBundleID = Self.readBundleIdentifier(atPath: targetURL.path)

        if targetURL.pathExtension.lowercased() == "app" {
            return LaunchPlan(
                sessionID: sessionID,
                gameID: game.id,
                installationID: installation.id,
                runnerID: id,
                action: .openApplication(bundleURL: targetURL, arguments: args, environment: env),
                completionStrategy: .appBundle(bundleIdentifier: targetBundleID, appURL: targetURL),
                requestedDisplayPolicy: displayPolicy,
                effectiveDisplayPolicy: resolvedDisplay.effective,
                displayPolicySupport: resolvedDisplay.support,
                displayPolicyNote: resolvedDisplay.note,
                protectedSaveRoots: protectedRoots,
                trackedExecutablePath: targetURL.path,
                trackedBundleID: targetBundleID
            )
        }

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: targetURL,
                arguments: args,
                workingDirectory: targetURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            protectedSaveRoots: protectedRoots,
            trackedExecutablePath: targetURL.path,
            trackedBundleID: targetBundleID
        )
    }

    public func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec] {
        var specs: [SavePathSpec] = []
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }

    private static func readBundleIdentifier(atPath path: String) -> String? {
        var current = URL(fileURLWithPath: path).standardizedFileURL
        // Walk up ancestor components so `<Game>.app/Contents/MacOS/<Binary>` resolves its enclosing `.app`!
        while current.path != "/" {
            if current.pathExtension.lowercased() == "app" {
                let plistURL = current.appendingPathComponent("Contents/Info.plist")
                if let data = try? Data(contentsOf: plistURL),
                   let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                   let bundleID = plist["CFBundleIdentifier"] as? String,
                   !bundleID.isEmpty {
                    return bundleID
                }
                return nil
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }
}

// MARK: - 2. Windows ARM64 Proton / FEX + Metal Runner

public struct WindowsProtonRunner: GameRunner, Sendable {
    public let id: RunnerID = .windowsProton
    public let displayName: String = "Windows Runtime"
    public let supportedSystems: Set<PlatformSystem> = [.windows]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let steamClientInstallPath: String

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        steamClientInstallPath: String = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam").path
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.steamClientInstallPath = steamClientInstallPath
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveWindowsProtonRuntime()
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(
        request: InstallRequest,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        guard let appID = request.game.steamAppID else {
            throw RunnerError.installationNotSupported("Windows installation requires a Steam App ID.")
        }
        let status = await runtimeManager.resolveDepotDownloaderBinary()
        guard case let .ready(_, binaryPath, _, _) = status else {
            throw RunnerError.runtimeUnavailable("Windows Steam Downloader is not installed yet. Install it from Runtimes & Updates to download Windows Steam games.")
        }
        let installer = DepotDownloaderInstaller(depotDownloaderPath: binaryPath, paths: paths)
        return try await installer.installDepot(
            appID: appID,
            gameID: request.game.id,
            title: request.game.title,
            buildVariant: .windows,
            progress: progress
        )
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeManager.resolveWindowsProtonRuntime()
        let runtimePath: String
        let runtimeSource: RuntimeSource
        switch status {
        case let .ready(_, path, source, _):
            runtimePath = path
            runtimeSource = source
        case let .unsupportedHost(reason):
            throw RunnerError.unsupportedHost(reason)
        case .invalidSignature:
            throw RunnerError.runtimeUnavailable("The Windows runtime failed signature verification. Reinstall Protium.")
        case let .missing(guidance):
            throw RunnerError.runtimeUnavailable(guidance)
        }

        let runtimeURL = URL(fileURLWithPath: runtimePath, isDirectory: true)
        let wineURL = runtimeURL.appendingPathComponent("bin/wine")
        let wineserverURL = runtimeURL.appendingPathComponent("bin/wineserver")
        guard FileManager.default.fileExists(atPath: wineURL.path),
              FileManager.default.fileExists(atPath: wineserverURL.path)
        else {
            throw RunnerError.runtimeUnavailable("The Windows runtime is incomplete. Reinstall Protium.")
        }

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)

        // Resolve Windows `.exe` target using documented precedence:
        // 1. User custom_executable_path
        // 2. Profile launchTarget
        // 3. Scanner executablePath
        // 4. Ranked executable scan (throwing ambiguousExecutable for first-launch picker when multi-binary)
        let targetExePath: String
        if let custom = installation.customExecutablePath, !custom.isEmpty {
            targetExePath = custom
        } else if let profileTarget = effectiveProfile?.launchTarget, !profileTarget.isEmpty {
            targetExePath = try ExecutableResolver.resolveContainedProfileTarget(profileTarget, inside: installation.installPath)
        } else if let scanned = installation.executablePath, !scanned.isEmpty {
            targetExePath = scanned
        } else {
            let ranked = ExecutableResolver.rankedCandidates(in: installation.installPath, variant: .windows, gameTitle: game.title)
            if ranked.count == 1 {
                targetExePath = ranked[0]
            } else if ranked.count > 1 {
                throw RunnerError.ambiguousExecutable(ranked)
            } else {
                throw RunnerError.missingExecutable("Could not locate a Windows .exe in \(installation.installPath).")
            }
        }
        guard FileManager.default.fileExists(atPath: targetExePath) else {
            throw RunnerError.missingExecutable("Windows executable not found at \(targetExePath).")
        }

        // Prepare & isolate per-game Wine prefix (scanning and replacing outside-escaping symlinks).
        let prefixPath = (installation.winePrefixPath?.isEmpty == false)
            ? installation.winePrefixPath!
            : paths.prefixesDirectory.appendingPathComponent(game.id, isDirectory: true).path
        let prefixURL = URL(fileURLWithPath: prefixPath, isDirectory: true)
        do {
            _ = try WinePrefixIsolator.isolatePrefix(at: prefixURL)
        } catch {
            throw RunnerError.prefixIsolationFailed(error.localizedDescription)
        }

        let sessionID = UUID().uuidString.lowercased()
        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)

        var runnerDefaults: [String: String] = [
            "WINEDEBUG": "-all",
            "WINEMSYNC": "1",
        ]
        if let baseEnvPath = ProcessInfo.processInfo.environment["PATH"] {
            runnerDefaults["PATH"] = "\(runtimeURL.appendingPathComponent("bin").path):\(baseEnvPath)"
        }

        var runnerOwnedLast: [String: String] = [
            "WINEPREFIX": prefixURL.path,
            "WINELOADER": wineURL.path,
            "WINESERVER": wineserverURL.path,
            "LAR_SESSION_ID": sessionID,
        ]
        if let appID = game.steamAppID {
            runnerOwnedLast["SteamAppId"] = "\(appID)"
            runnerOwnedLast["SteamGameId"] = "\(appID)"
            runnerOwnedLast["STEAM_COMPAT_CLIENT_INSTALL_PATH"] = steamClientInstallPath
        }

        let env = try EnvironmentAllowlist.mergeEnvironment(
            runnerDefaults: runnerDefaults,
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: runnerOwnedLast
        )

        let gameArgs = (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? [])
        let arguments = [targetExePath] + gameArgs

        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)
        let pinnedPath = (runtimeSource == .managed) ? runtimePath : nil
        try await WinePrefixPreparer.prepare(prefixURL: prefixURL, runtimeURL: runtimeURL, environment: env)

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: wineURL,
                arguments: arguments,
                workingDirectory: URL(fileURLWithPath: targetExePath).deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .winePrefix(wineserverPath: wineserverURL.path, prefixPath: prefixURL.path),
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: pinnedPath,
            protectedSaveRoots: saveSpecs.map(\.path),
            winePrefixPath: prefixURL.path,
            trackedExecutablePath: targetExePath
        )
    }

    public func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec] {
        let prefixPath = (installation.winePrefixPath?.isEmpty == false)
            ? installation.winePrefixPath!
            : paths.prefixesDirectory.appendingPathComponent(game.id, isDirectory: true).path
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "wine-prefix-users",
                path: URL(fileURLWithPath: prefixPath).appendingPathComponent("drive_c/users").path,
                isolation: .gameScoped
            ),
        ]
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - 3. RetroArch Runner (Isolated Per-Session Config, Zero Token Leaks)

public struct RetroArchRunner: GameRunner, Sendable {
    public let id: RunnerID = .retroArch
    public let displayName: String = "RetroArch"
    public let supportedSystems: Set<PlatformSystem> = [
        .gameBoy, .gameBoyColor, .gameBoyAdvance, .virtualBoy, .snes, .nes, .n64,
        .gameCube, .wii, .nds, .n3ds, .psx, .psp, .saturn, .dreamcast,
        .genesis, .segaCD, .sega32X, .masterSystem, .gameGear,
        .pcEngine, .atari2600, .atari7800, .atariLynx,
        .neoGeo, .neoGeoPocket, .wonderSwan, .arcade,
    ]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let userConfigDirectory: URL
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics
    private let windowControlProvider: @Sendable () async -> Bool

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        userConfigDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch", isDirectory: true),
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay },
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.userConfigDirectory = userConfigDirectory
        self.screenMetricsProvider = screenMetricsProvider
        self.windowControlProvider = windowControlProvider
    }

    public static func coreFilename(for system: PlatformSystem) -> String? {
        switch system {
        case .gameBoy, .gameBoyColor: return "gambatte_libretro.dylib"
        case .gameBoyAdvance: return "mgba_libretro.dylib"
        case .virtualBoy: return "mednafen_vb_libretro.dylib"
        case .snes: return "snes9x_libretro.dylib"
        case .nes: return "mesen_libretro.dylib"
        case .n64: return "mupen64plus_next_libretro.dylib"
        case .gameCube, .wii: return "dolphin_libretro.dylib"
        case .nds: return "melondsds_libretro.dylib"
        case .n3ds: return "azahar_libretro.dylib"
        case .psx: return "swanstation_libretro.dylib"
        case .psp: return "ppsspp_libretro.dylib"
        case .saturn: return "mednafen_saturn_libretro.dylib"
        case .dreamcast: return "flycast_libretro.dylib"
        case .genesis, .segaCD, .masterSystem, .gameGear: return "genesis_plus_gx_libretro.dylib"
        case .sega32X: return "picodrive_libretro.dylib"
        case .pcEngine: return "mednafen_pce_fast_libretro.dylib"
        case .atari2600: return "stella_libretro.dylib"
        case .atari7800: return "prosystem_libretro.dylib"
        case .atariLynx: return "mednafen_lynx_libretro.dylib"
        case .neoGeo, .arcade: return "fbneo_libretro.dylib"
        case .neoGeoPocket: return "mednafen_ngp_libretro.dylib"
        case .wonderSwan: return "mednafen_wswan_libretro.dylib"
        default: return nil
        }
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["RetroArch"], managedID: "retroarch")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(
        request: InstallRequest,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("ROM games are added from local folders in Settings → Library.")
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeStatus()
        guard case let .ready(_, appPath, source, _) = status else {
            if case let .missing(guidance) = status, !guidance.isEmpty {
                throw RunnerError.runtimeUnavailable(guidance)
            }
            throw RunnerError.runtimeUnavailable("Install RetroArch to launch \(game.platformSystem.displayName) games.")
        }
        if source == .managed,
           let check = await runtimeManager.verifyManagedEmulatorIntegrity(appPath: appPath, managedID: "retroarch"),
           !check.isValid {
            throw RunnerError.runtimeUnavailable("RetroArch failed signature verification. Reinstall it in Runtimes & Updates.")
        }

        guard let coreName = Self.coreFilename(for: game.platformSystem) else {
            throw RunnerError.runtimeUnavailable("\(game.platformSystem.displayName) games aren't supported in RetroArch yet.")
        }
        let userCoreURL = userConfigDirectory.appendingPathComponent("cores/\(coreName)")
        let coreURL: URL
        if let resolvedCore = await runtimeManager.resolveRetroArchCorePath(coreName: coreName) {
            coreURL = resolvedCore
        } else if FileManager.default.fileExists(atPath: userCoreURL.path) {
            coreURL = userCoreURL
        } else {
            throw RunnerError.runtimeUnavailable("The \(game.platformSystem.displayName) core isn't installed yet. Install it from Game Details or Systems.")
        }

        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("ROM file not found at \(romURL.path).")
        }

        let binaryURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/RetroArch")
        guard FileManager.default.fileExists(atPath: binaryURL.path) else {
            throw RunnerError.runtimeUnavailable("RetroArch is incomplete. Reinstall it in Runtimes & Updates.")
        }

        let sessionID = UUID().uuidString.lowercased()
        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        // Validate environment & compute save specs BEFORE writing ephemeral RunTmp/<sessionId>/retroarch.cfg
        // so an invalid env override can never leave an orphaned config/token on disk!
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )
        let rawExtraArgs = (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? [])
        let extraArgs = Self.stripUnsafeConfigArgs(rawExtraArgs)
        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)

        let userBaseConfig = userConfigDirectory.appendingPathComponent("config/retroarch.cfg")
        let userCoreOpts = userConfigDirectory.appendingPathComponent("config/retroarch-core-options.cfg")
        let liveMetrics = await screenMetricsProvider()
        let startPolicy = displayPolicy.startPolicy(windowControl: await windowControlProvider())
        let isolated: RetroArchConfigIsolator.SessionConfigResult
        do {
            isolated = try RetroArchConfigIsolator.prepareSessionConfig(
                sessionID: sessionID,
                ephemeralRunRoot: paths.ephemeralRunDirectory,
                userBaseConfigURL: userBaseConfig,
                userCoreOptionsURL: userCoreOpts,
                displayPolicy: startPolicy,
                screenMetrics: liveMetrics,
                libretroDirectory: coreURL.deletingLastPathComponent(),
                credentialHandoff: credentialHandoff
            )
        } catch {
            throw RunnerError.configPreparationFailed(error.localizedDescription)
        }

        let arguments = ["--config", isolated.configURL.path, "-L", coreURL.path, romURL.path] + extraArgs

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: binaryURL,
                arguments: arguments,
                workingDirectory: romURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: source == .managed ? appPath : nil,
            ephemeralSessionDirectory: isolated.sessionDirectory,
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec] {
        let romURL = URL(fileURLWithPath: installation.installPath)
        let stem = romURL.deletingPathExtension().lastPathComponent
        let escapedStem = SaveGlobEscaper.escapeLiteral(stem)
        let userBaseConfig = userConfigDirectory.appendingPathComponent("config/retroarch.cfg")
        let effective = RetroArchConfigIsolator.resolveEffectiveSaveDirectories(
            userBaseConfigURL: userBaseConfig,
            userRetroArchRoot: userConfigDirectory,
            romURL: romURL
        )
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "retroarch-saves",
                path: effective.savesDir,
                isolation: .sharedDirectory,
                globPatterns: ["\(escapedStem).*", "\(escapedStem)/*"]
            ),
            SavePathSpec(
                rootID: "retroarch-states",
                path: effective.statesDir,
                isolation: .sharedDirectory,
                globPatterns: ["\(escapedStem).state*"]
            ),
        ]
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }

    /// Strips `-c`, attached `-c<path>` (including combining Unicode marks via raw UTF-8 byte scanning,
    /// matching `getopt_long`'s exact `char *` byte parser!), grouped short flags containing `-c`
    /// (`-vc/path`, `-Hc /path`), `--config`, `--appendconfig`, and their unambiguous GNU `getopt_long`
    /// prefixes (`--conf*`, `--ap*`) from EVERY token in user/profile extra arguments so they can never
    /// override Lar's isolated `0600` `RunTmp/<sessionId>/retroarch.cfg`.
    private static func stripUnsafeConfigArgs(_ args: [String]) -> [String] {
        // Exact RetroArch 1.22.2 `getopt_long` no-arg short option bytes (`hs:fvVS:A:U:DN:d:e:P:R:M:HC:F:L:r:c:`)
        let noArgShortBytes: Set<UInt8> = [
            UInt8(ascii: "h"), UInt8(ascii: "f"), UInt8(ascii: "v"),
            UInt8(ascii: "V"), UInt8(ascii: "D"), UInt8(ascii: "H"),
        ]
        let dashByte = UInt8(ascii: "-")
        let cByte = UInt8(ascii: "c")
        let eqByte = UInt8(ascii: "=")
        let configBytes = Array("--config".utf8)
        let appendConfigBytes = Array("--appendconfig".utf8)

        var result: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            let bytes = Array(arg.utf8)

            // Long options: `--config` (`--conf`+, >= 6 bytes) and `--appendconfig` (`--ap`+, >= 4 bytes)
            if bytes.count >= 4 && bytes[0] == dashByte && bytes[1] == dashByte {
                let eqIdx = bytes.firstIndex(of: eqByte)
                let optBytes = eqIdx.map { Array(bytes[..<$0]) } ?? bytes
                let isConfigOpt = optBytes.count >= 6 && configBytes.starts(with: optBytes)
                let isAppendConfigOpt = optBytes.count >= 4 && appendConfigBytes.starts(with: optBytes)
                if isConfigOpt || isAppendConfigOpt {
                    i += (eqIdx != nil) ? 1 : 2
                    continue
                }
                result.append(arg)
                i += 1
                continue
            }

            // Short option or grouped short options scanned strictly by raw UTF-8 bytes (`getopt_long` semantics!)
            if bytes.count >= 2 && bytes[0] == dashByte && bytes[1] != dashByte {
                var safePrefixBytes: [UInt8] = []
                var strippedC = false
                var cTakesNextArg = false
                for idx in 1..<bytes.count {
                    let b = bytes[idx]
                    if b == cByte {
                        strippedC = true
                        cTakesNextArg = (idx == bytes.count - 1)
                        break
                    } else if noArgShortBytes.contains(b) {
                        safePrefixBytes.append(b)
                    } else {
                        // Another short option that takes an argument consumes the remainder of this token.
                        // Do NOT skip the next argv token (prevents `--save -s -c /evil` smuggling!).
                        break
                    }
                }
                if strippedC {
                    if !safePrefixBytes.isEmpty {
                        result.append("-" + String(decoding: safePrefixBytes, as: UTF8.self))
                    }
                    i += cTakesNextArg ? 2 : 1
                    continue
                }
            }

            // Never stop scanning on `--` (preserves `--` when passed as an option value like `--save --`
            // while still stripping any subsequent `-c` / `--config` / `--appendconfig`!).
            result.append(arg)
            i += 1
        }
        return result
    }
}

// MARK: - 4. PPSSPP Runner (PSP)

public struct PPSSPPRunner: GameRunner, Sendable {
    public let id: RunnerID = .ppsspp
    public let displayName: String = "PPSSPP"
    public let supportedSystems: Set<PlatformSystem> = [.psp]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let ppssppSaveRoot: URL
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        ppssppSaveRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/ppsspp/PSP/SAVEDATA", isDirectory: true),
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay }
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.ppssppSaveRoot = ppssppSaveRoot
        self.screenMetricsProvider = screenMetricsProvider
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["PPSSPPSDL", "PPSSPP"], managedID: "ppsspp")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(request: InstallRequest, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("PSP ROMs are added from local folders in Settings → Library.")
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeStatus()
        guard case let .ready(_, appPath, source, _) = status else {
            if case let .missing(guidance) = status, !guidance.isEmpty {
                throw RunnerError.runtimeUnavailable(guidance)
            }
            throw RunnerError.runtimeUnavailable("Install PPSSPP to launch PlayStation Portable games.")
        }
        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("PSP image not found at \(romURL.path).")
        }

        let appURL = URL(fileURLWithPath: appPath)
        let binaryURL = ["PPSSPPSDL", "PPSSPP"]
            .map { appURL.appendingPathComponent("Contents/MacOS/\($0)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let binaryURL else {
            throw RunnerError.runtimeUnavailable("PPSSPP is incomplete. Reinstall it in Runtimes & Updates.")
        }

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID].merging(displayPolicy.sdlEnvironment) { _, new in new }
        )

        // Write an ephemeral per-session `--appendconfig=<path>` file (single-argument `=` syntax
        // required by PPSSPP 1.19.x and supported by 2.0.x) so PPSSPP honors exact macOS window
        // geometry for Desktop Window, Fullscreen + Menu Bar, and Couch Fullscreen. Note that
        // PPSSPP 2.x may save window dimensions to its own `ppsspp.ini` on exit.
        let fm = FileManager.default
        let sessionDir = paths.ephemeralRunDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let appendConfigURL = sessionDir.appendingPathComponent("ppsspp-display.ini", isDirectory: false)
        let iniContent: String
        var arguments: [String] = []
        switch displayPolicy {
        case .couchFullscreen, .entireScreen:
            arguments.append("--fullscreen")
            iniContent = """
            [Graphics]
            FullScreen = True
            """
        case .desktopWindow:
            arguments.append("--windowed")
            iniContent = """
            [Graphics]
            FullScreen = False
            WindowWidth = 1280
            WindowHeight = 720
            """
        case .fullscreenWithMenuBar:
            let frame = await screenMetricsProvider().belowMenuBarFrame
            arguments.append("--windowed")
            iniContent = """
            [Graphics]
            FullScreen = False
            WindowX = \(frame.x)
            WindowY = \(frame.y)
            WindowWidth = \(frame.width)
            WindowHeight = \(frame.height)
            """
        }

        do {
            try fm.createDirectory(at: paths.ephemeralRunDirectory, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.ephemeralRunDirectory.path)
            try fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDir.path)
            try Data((iniContent + "\n").utf8).write(to: appendConfigURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: appendConfigURL.path)
        } catch {
            throw RunnerError.configPreparationFailed("Could not prepare PPSSPP display config: \(error.localizedDescription)")
        }

        arguments.append(contentsOf: ["--appendconfig=\(appendConfigURL.path)", romURL.path])
        arguments.append(contentsOf: (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? []))

        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: binaryURL,
                arguments: arguments,
                workingDirectory: romURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: source == .managed ? appPath : nil,
            ephemeralSessionDirectory: sessionDir,
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(for game: GameRecord, installation: GameInstallation, override: GameOverride?) async throws -> [SavePathSpec] {
        let romURL = URL(fileURLWithPath: installation.installPath)
        let scopedPatterns: [String]
        let note: String
        if let discID = RetroAchievementsHasher.readPSPDiscID(fromISOAt: romURL) {
            let escapedID = SaveGlobEscaper.escapeLiteral(discID)
            scopedPatterns = ["\(escapedID)*", "\(escapedID)*/*"]
            note = "PSP SAVEDATA scoped to disc ID \(discID)."
        } else {
            scopedPatterns = []
            note = "Unscoped shared PSP SAVEDATA container (disc ID unavailable)."
        }
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "ppsspp-savedata",
                path: ppssppSaveRoot.path,
                isolation: .sharedDirectory,
                globPatterns: scopedPatterns,
                note: note
            ),
        ]
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - 5. Dolphin Runner (GameCube & Wii)

public struct DolphinRunner: GameRunner, Sendable {
    public let id: RunnerID = .dolphin
    public let displayName: String = "Dolphin"
    public let supportedSystems: Set<PlatformSystem> = [.gameCube, .wii]

    private let runtimeManager: RuntimeManager
    private let profileStore: CompatibilityProfileStore
    private let dolphinUserDir: URL
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics
    private let windowControlProvider: @Sendable () async -> Bool

    public init(
        runtimeManager: RuntimeManager,
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        dolphinUserDir: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Dolphin", isDirectory: true),
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay },
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.runtimeManager = runtimeManager
        self.profileStore = profileStore
        self.dolphinUserDir = dolphinUserDir
        self.screenMetricsProvider = screenMetricsProvider
        self.windowControlProvider = windowControlProvider
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["Dolphin"], managedID: "dolphin")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(request: InstallRequest, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("GameCube and Wii ROMs are added from local folders in Settings → Library.")
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeStatus()
        guard case let .ready(_, appPath, source, _) = status else {
            if case let .missing(guidance) = status, !guidance.isEmpty {
                throw RunnerError.runtimeUnavailable(guidance)
            }
            throw RunnerError.runtimeUnavailable("Install Dolphin to launch \(game.platformSystem.displayName) games.")
        }
        if source == .managed,
           let check = await runtimeManager.verifyManagedEmulatorIntegrity(appPath: appPath, managedID: "dolphin"),
           !check.isValid {
            throw RunnerError.runtimeUnavailable("Dolphin failed signature verification. Reinstall it in Runtimes & Updates.")
        }
        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("Disc image not found at \(romURL.path).")
        }
        let binaryURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/Dolphin")
        guard FileManager.default.fileExists(atPath: binaryURL.path) else {
            throw RunnerError.runtimeUnavailable("Dolphin is incomplete. Reinstall it in Runtimes & Updates.")
        }

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )

        let startPolicy = displayPolicy.startPolicy(windowControl: await windowControlProvider())
        let fullscreenFlag = startPolicy.startsFullscreen ? "True" : "False"
        var arguments = [
            "-b",
            "-C", "Dolphin.Analytics.Enabled=False",
            "-C", "Dolphin.Analytics.PermissionAsked=True",
            "-C", "Dolphin.AutoUpdate.UpdateTrack=",
            "-C", "Dolphin.Display.Fullscreen=\(fullscreenFlag)",
            "-C", "Dolphin.Display.RenderToMain=False",
            "-C", "Dolphin.Display.RenderWindowAutoSize=False",
        ]
        switch startPolicy {
        case .desktopWindow:
            arguments.append(contentsOf: [
                "-C", "Dolphin.Display.RenderWindowWidth=1280",
                "-C", "Dolphin.Display.RenderWindowHeight=720",
            ])
        case .fullscreenWithMenuBar:
            let frame = await screenMetricsProvider().belowMenuBarFrame
            arguments.append(contentsOf: [
                "-C", "Dolphin.Display.RenderWindowXPos=\(frame.x)",
                "-C", "Dolphin.Display.RenderWindowYPos=\(frame.y)",
                "-C", "Dolphin.Display.RenderWindowWidth=\(frame.width)",
                "-C", "Dolphin.Display.RenderWindowHeight=\(frame.height)",
            ])
        case .couchFullscreen, .entireScreen:
            break
        }
        arguments.append(contentsOf: ["-e", romURL.path])
        arguments.append(contentsOf: (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? []))

        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: binaryURL,
                arguments: arguments,
                workingDirectory: romURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: source == .managed ? appPath : nil,
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(for game: GameRecord, installation: GameInstallation, override: GameOverride?) async throws -> [SavePathSpec] {
        let sub = game.platformSystem == .wii ? "Wii/title" : "GC"
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "dolphin-\(game.platformSystem.rawValue)",
                path: dolphinUserDir.appendingPathComponent(sub).path,
                isolation: .sharedDirectory,
                note: "Shared Dolphin \(game.platformSystem.displayName) save container."
            ),
        ]
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - 6. Switch Runner (MacGlantine for Switch 1 & 2)

public struct SwitchRunner: GameRunner, Sendable {
    public let id: RunnerID = .switchMetal
    public let displayName: String = "MacGlantine"
    public let supportedSystems: Set<PlatformSystem> = [.nintendoSwitch, .nintendoSwitch2]

    private let runtimeManager: RuntimeManager
    private let profileStore: CompatibilityProfileStore
    private let windowControlProvider: @Sendable () async -> Bool

    public init(
        runtimeManager: RuntimeManager,
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.runtimeManager = runtimeManager
        self.profileStore = profileStore
        self.windowControlProvider = windowControlProvider
    }

    public static let detectedSwitchAppNames: [String] = ["MacGlantine"]

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: Self.detectedSwitchAppNames, managedID: "switch-metal")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(request: InstallRequest, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("Switch ROMs are added from local folders in Settings → Library.")
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeStatus()
        guard case let .ready(_, appPath, source, _) = status else {
            throw RunnerError.runtimeUnavailable("Choose and install MacGlantine (or another Switch emulator) to launch \(game.platformSystem.displayName) games.")
        }
        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("Switch ROM not found at \(romURL.path).")
        }

        let appURL = URL(fileURLWithPath: appPath)
        let isMacGlantine = appURL.deletingPathExtension().lastPathComponent.lowercased().contains("glantine")
        let binaryURL = Self.resolveAppExecutable(in: appURL, preferGlantineCLI: isMacGlantine)
        guard let binaryURL,
              PathConfinement.isContained(binaryURL, inside: appURL) else {
            throw RunnerError.runtimeUnavailable("MacGlantine appears to be incomplete. Reinstall it in Runtimes & Updates.")
        }

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )
        let startPolicy = displayPolicy.startPolicy(windowControl: await windowControlProvider())
        var arguments: [String] = []
        if isMacGlantine && binaryURL.lastPathComponent == "glantine-cli" {
            if startPolicy.startsFullscreen {
                arguments.append("--fullscreen")
            }
            arguments.append(contentsOf: ["-g", romURL.path])
        } else {
            if startPolicy.startsFullscreen {
                arguments.append("--fullscreen")
            }
            arguments.append(romURL.path)
        }
        arguments.append(contentsOf: (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? []))

        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: binaryURL,
                arguments: arguments,
                workingDirectory: romURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: source == .managed ? appPath : nil,
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(for game: GameRecord, installation: GameInstallation, override: GameOverride?) async throws -> [SavePathSpec] {
        var specs: [SavePathSpec] = []
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }

    static func resolveAppExecutable(in appURL: URL, preferGlantineCLI: Bool = false) -> URL? {
        let fm = FileManager.default
        if preferGlantineCLI {
            let cliURL = appURL.appendingPathComponent("Contents/MacOS/glantine-cli")
            if fm.isExecutableFile(atPath: cliURL.path) {
                return cliURL
            }
        }
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let execName = plist["CFBundleExecutable"] as? String,
           !execName.isEmpty {
            let candidate = appURL.appendingPathComponent("Contents/MacOS/\(execName)")
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        return (try? fm.contentsOfDirectory(at: macOSDir, includingPropertiesForKeys: nil))?
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            .first { fm.isExecutableFile(atPath: $0.path) }
    }
}

// MARK: - 7. Generic Standalone Apple Silicon Emulator Runner

public struct StandaloneEmulatorRunner: GameRunner, Sendable {
    public let suggestion: EmulatorSuggestion
    public var id: RunnerID { suggestion.runnerID }
    public var displayName: String { suggestion.displayName }
    public var supportedSystems: Set<PlatformSystem> { suggestion.supportedSystems }

    private let runtimeManager: RuntimeManager
    private let profileStore: CompatibilityProfileStore
    private let homeDirectory: URL
    private let windowControlProvider: @Sendable () async -> Bool

    public init(
        suggestion: EmulatorSuggestion,
        runtimeManager: RuntimeManager,
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.suggestion = suggestion
        self.runtimeManager = runtimeManager
        self.profileStore = profileStore
        self.homeDirectory = homeDirectory
        self.windowControlProvider = windowControlProvider
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(
            names: suggestion.appBundleNames,
            managedID: suggestion.managedRuntimeID
        )
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(
        request: InstallRequest,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("\(request.game.platformSystem.displayName) ROMs are added from local folders in Settings → Library.")
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeStatus()
        guard case let .ready(_, appPath, source, _) = status else {
            if case let .missing(guidance) = status, !guidance.isEmpty {
                throw RunnerError.runtimeUnavailable(guidance)
            }
            throw RunnerError.runtimeUnavailable("Choose and install \(displayName) to launch \(game.platformSystem.displayName) games.")
        }
        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("Game file not found at \(romURL.path).")
        }

        let appURL = URL(fileURLWithPath: appPath)
        guard let binaryURL = SwitchRunner.resolveAppExecutable(in: appURL),
              PathConfinement.isContained(binaryURL, inside: appURL) else {
            throw RunnerError.runtimeUnavailable("\(displayName) appears to be incomplete. Reinstall it in Runtimes & Updates.")
        }

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )

        let spec = suggestion.launchSpec
        let startPolicy = displayPolicy.startPolicy(windowControl: await windowControlProvider())
        var arguments = spec.baseArguments
        if let flag = startPolicy.startsFullscreen ? spec.fullscreenFlag : spec.windowedFlag {
            arguments.append(flag)
        }
        switch spec.romStyle {
        case .positional:
            arguments.append(romURL.path)
        case let .flagged(flag):
            arguments.append(contentsOf: [flag, romURL.path])
        }
        arguments.append(contentsOf: (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? []))

        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: binaryURL,
                arguments: arguments,
                workingDirectory: romURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: source == .managed ? appPath : nil,
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec] {
        var specs: [SavePathSpec] = []
        if let rel = suggestion.launchSpec.defaultSaveSubpathRelativeToHome, !rel.isEmpty {
            let path = homeDirectory.appendingPathComponent(rel, isDirectory: true).standardizedFileURL.path
            specs.append(SavePathSpec(
                rootID: "\(id.rawValue)-saves",
                path: path,
                isolation: .sharedDirectory,
                note: suggestion.launchSpec.saveNote ?? "Shared \(displayName) save container."
            ))
        }
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - Runner Registry

public struct RunnerRegistry: Sendable {
    private let runners: [RunnerID: any GameRunner]
    private let profileStore: CompatibilityProfileStore

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        hostCapabilities: HostCapabilities = .current,
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay },
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.profileStore = profileStore
        let specialized: [any GameRunner] = [
            NativeMacOSRunner(runtimeManager: runtimeManager, paths: paths, hostCapabilities: hostCapabilities, profileStore: profileStore),
            WindowsProtonRunner(runtimeManager: runtimeManager, paths: paths, profileStore: profileStore),
            RetroArchRunner(runtimeManager: runtimeManager, paths: paths, profileStore: profileStore, screenMetricsProvider: screenMetricsProvider, windowControlProvider: windowControlProvider),
            PPSSPPRunner(runtimeManager: runtimeManager, paths: paths, profileStore: profileStore, screenMetricsProvider: screenMetricsProvider),
            DolphinRunner(runtimeManager: runtimeManager, profileStore: profileStore, screenMetricsProvider: screenMetricsProvider, windowControlProvider: windowControlProvider),
            SwitchRunner(runtimeManager: runtimeManager, profileStore: profileStore, windowControlProvider: windowControlProvider),
        ]
        let specializedIDs = Set(specialized.map(\.id))
        let standalone: [any GameRunner] = EmulatorSuggestionCatalog.allSuggestions
            .filter { !specializedIDs.contains($0.runnerID) }
            .map { StandaloneEmulatorRunner(suggestion: $0, runtimeManager: runtimeManager, profileStore: profileStore, windowControlProvider: windowControlProvider) }
        self.runners = Dictionary(uniqueKeysWithValues: (specialized + standalone).map { ($0.id, $0) })
    }

    public func runner(for id: RunnerID) -> (any GameRunner)? {
        runners[id]
    }

    /// Resolves the appropriate runner for a logical game + selected installation + optional profile/override/system preference.
    public func resolveRunner(
        for game: GameRecord,
        installation: GameInstallation?,
        override: GameOverride?,
        profile: CompatibilityProfile? = nil,
        preferredSystemRunnerID: RunnerID? = nil
    ) -> (any GameRunner)? {
        if let explicitID = override?.runnerID, let explicit = runners[explicitID] {
            return explicit
        }
        if let inst = installation {
            switch inst.buildVariant {
            case .macOS: return runners[.nativeMacOS]
            case .windows: return runners[.windowsProton]
            case .rom: break
            }
        }
        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        if let profileRunnerID = effectiveProfile?.runnerID, let profRunner = runners[profileRunnerID] {
            return profRunner
        }
        if let preferredSystemRunnerID,
           EmulatorSuggestionCatalog.isSupported(preferredSystemRunnerID, for: game.platformSystem),
           let preferred = runners[preferredSystemRunnerID] {
            return preferred
        }
        let recommended = EmulatorSuggestionCatalog.recommendedRunnerID(for: game.platformSystem)
        return runners[recommended] ?? runners[.retroArch]
    }
}

import Foundation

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
            throw RunnerError.missingExecutable("Profile launchTarget must be relative: \(relativeTarget)")
        }
        let canonicalRoot = URL(fileURLWithPath: installPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let candidate = canonicalRoot.appendingPathComponent(relativeTarget).standardizedFileURL
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path.hasPrefix(rootPrefix), resolvedCandidate.path.hasPrefix(rootPrefix) else {
            throw RunnerError.missingExecutable("Profile launchTarget escapes game directory: \(relativeTarget)")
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
        let usersDir = resolvedPrefix.appendingPathComponent("drive_c/users", isDirectory: true)

        guard fm.fileExists(atPath: usersDir.path) else {
            // Pre-create an isolated `drive_c/users/steamuser` skeleton for clean first boot.
            let defaultUser = usersDir.appendingPathComponent("steamuser", isDirectory: true)
            for folder in ["Documents", "Desktop", "Downloads", "Saved Games", "AppData/Local", "AppData/Roaming"] {
                try fm.createDirectory(at: defaultUser.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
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
                    let logicalTarget: URL
                    if rawDest.hasPrefix("/") {
                        logicalTarget = URL(fileURLWithPath: rawDest).standardizedFileURL
                    } else {
                        logicalTarget = entry.deletingLastPathComponent()
                            .appendingPathComponent(rawDest)
                            .standardizedFileURL
                    }
                    let resolvedTarget = entry.resolvingSymlinksInPath().standardizedFileURL.path
                    let staysInside = (logicalTarget.path == resolvedPrefix.path || logicalTarget.path.hasPrefix(prefixRoot))
                        && (resolvedTarget == resolvedPrefix.path || resolvedTarget.hasPrefix(prefixRoot))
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
        "video_fullscreen",
        "video_windowed_fullscreen",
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

        // Seed ephemeral core options from user's global non-secret core options if present.
        if fm.fileExists(atPath: userCoreOptionsURL.path) {
            try? fm.copyItem(at: userCoreOptionsURL, to: coreOptionsURL)
        } else {
            try Data().write(to: coreOptionsURL, options: .atomic)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: coreOptionsURL.path)

        // Build managed header lines WRITTEN FIRST so RetroArch's first-key-wins parser ALWAYS uses Lar's values!
        var headerLines: [String] = [
            "config_save_on_exit = \"false\"",
            "rgui_config_directory = \"\(escapeConfigValue(savedConfigsDir.path))\"",
            "core_options_path = \"\(escapeConfigValue(coreOptionsURL.path))\"",
        ]

        switch displayPolicy {
        case .desktopWindow:
            headerLines.append(contentsOf: [
                "video_fullscreen = \"false\"",
                "video_windowed_fullscreen = \"false\"",
                "video_window_custom_size_enable = \"false\"",
                "video_window_save_positions = \"false\"",
            ])
        case .fullscreenWithMenuBar:
            let frame = screenMetrics.belowMenuBarFrame
            headerLines.append(contentsOf: [
                "video_fullscreen = \"false\"",
                "video_windowed_fullscreen = \"false\"",
                "video_window_save_positions = \"true\"",
                "video_window_custom_size_enable = \"true\"",
                "video_window_auto_width_max = \"\(frame.width)\"",
                "video_window_auto_height_max = \"\(frame.height)\"",
                "video_windowed_position_x = \"\(frame.x)\"",
                "video_windowed_position_y = \"\(frame.y)\"",
                "video_windowed_position_width = \"\(frame.width)\"",
                "video_windowed_position_height = \"\(frame.height)\"",
            ])
        case .couchFullscreen:
            headerLines.append(contentsOf: [
                "video_fullscreen = \"true\"",
                "video_windowed_fullscreen = \"true\"",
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
            return .unsupportedHost(reason: "Native macOS games require Apple silicon and macOS 15+.")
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
            guard case let .ready(_, binaryPath, _) = status else {
                throw RunnerError.runtimeUnavailable("Managed arm64 DepotDownloader is required to install Lar-managed macOS depots.")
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
        progress(InstallProgress(fractionCompleted: nil, message: "Handing off native macOS install to Steam…"))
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
            throw RunnerError.unsupportedHost("Native macOS games require Apple silicon and macOS 15+.")
        }

        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let profiles = profileStore.resolveProfiles(for: game)
        let bundledProfile = profile ?? profiles.bundled
        let userProfile = profiles.user
        let sessionID = UUID().uuidString.lowercased()

        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)
        let protectedRoots = saveSpecs.map(\.path)

        var runnerOwned: [String: String] = ["LAR_SESSION_ID": sessionID]
        if let appID = game.steamAppID {
            runnerOwned["SteamAppId"] = "\(appID)"
            runnerOwned["SteamGameId"] = "\(appID)"
        }

        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: bundledProfile?.envVars ?? [:],
            userProfileEnv: userProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: runnerOwned
        )
        let args = (bundledProfile?.launchArgs ?? []) + (userProfile?.launchArgs ?? []) + (override?.launchArgs ?? [])

        // Resolve bundle ID from `.app` if present for NSWorkspace tracking.
        let candidateAppPath = installation.customExecutablePath ?? installation.executablePath ?? installation.installPath
        let bundleID = Self.readBundleIdentifier(atPath: candidateAppPath)

        // Steam-owned macOS titles default to `steam://rungameid/<appId>` unless the user configured a custom executable.
        if installation.installOwner == .steam,
           let appID = game.steamAppID,
           (installation.customExecutablePath == nil || installation.customExecutablePath?.isEmpty == true),
           let steamURL = URL(string: "steam://rungameid/\(appID)") {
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
                trackedExecutablePath: candidateAppPath,
                trackedBundleID: bundleID
            )
        }

        // Standalone macOS `.app` or `lar`-owned macOS build
        let targetPath: String
        if let explicit = installation.customExecutablePath, !explicit.isEmpty {
            targetPath = explicit
        } else if let profileTarget = userProfile?.launchTarget ?? bundledProfile?.launchTarget, !profileTarget.isEmpty {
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

        if targetURL.pathExtension.lowercased() == "app" {
            return LaunchPlan(
                sessionID: sessionID,
                gameID: game.id,
                installationID: installation.id,
                runnerID: id,
                action: .openApplication(bundleURL: targetURL, arguments: args, environment: env),
                completionStrategy: .appBundle(bundleIdentifier: bundleID, appURL: targetURL),
                requestedDisplayPolicy: displayPolicy,
                effectiveDisplayPolicy: resolvedDisplay.effective,
                displayPolicySupport: resolvedDisplay.support,
                displayPolicyNote: resolvedDisplay.note,
                protectedSaveRoots: protectedRoots,
                trackedExecutablePath: targetURL.path,
                trackedBundleID: bundleID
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
            trackedBundleID: bundleID
        )
    }

    public func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec] {
        var specs: [SavePathSpec] = []
        for (idx, custom) in (override?.customSavePaths ?? []).enumerated() where !custom.isEmpty {
            specs.append(SavePathSpec(rootID: "custom-\(idx)", path: custom, isolation: .gameScoped))
        }
        return specs
    }

    private static func readBundleIdentifier(atPath path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension.lowercased() == "app" else { return nil }
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }
}

// MARK: - 2. Windows ARM64 Proton / FEX + Metal Runner

public struct WindowsProtonRunner: GameRunner, Sendable {
    public let id: RunnerID = .windowsProton
    public let displayName: String = "Windows Proton / FEX"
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
        guard case let .ready(_, binaryPath, _) = status else {
            throw RunnerError.runtimeUnavailable("Managed arm64 DepotDownloader is required to install Windows Steam depots.")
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
        case let .ready(_, path, source):
            runtimePath = path
            runtimeSource = source
        case let .unsupportedHost(reason):
            throw RunnerError.unsupportedHost(reason)
        case let .invalidSignature(detail):
            throw RunnerError.runtimeUnavailable("Windows ARM64 runtime signature check failed: \(detail)")
        case let .missing(guidance):
            throw RunnerError.runtimeUnavailable(guidance)
        }

        let runtimeURL = URL(fileURLWithPath: runtimePath, isDirectory: true)
        let wineURL = runtimeURL.appendingPathComponent("bin/wine")
        let wineserverURL = runtimeURL.appendingPathComponent("bin/wineserver")
        guard FileManager.default.fileExists(atPath: wineURL.path),
              FileManager.default.fileExists(atPath: wineserverURL.path)
        else {
            throw RunnerError.runtimeUnavailable("ARM64 runtime binaries missing under \(runtimePath).")
        }

        let profiles = profileStore.resolveProfiles(for: game)
        let bundledProfile = profile ?? profiles.bundled
        let userProfile = profiles.user

        // Resolve Windows `.exe` target using documented precedence:
        // 1. User custom_executable_path
        // 2. Profile launchTarget
        // 3. Scanner executablePath
        // 4. Ranked executable scan (throwing ambiguousExecutable for first-launch picker when multi-binary)
        let targetExePath: String
        if let custom = installation.customExecutablePath, !custom.isEmpty {
            targetExePath = custom
        } else if let profileTarget = userProfile?.launchTarget ?? bundledProfile?.launchTarget, !profileTarget.isEmpty {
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
            bundledProfileEnv: bundledProfile?.envVars ?? [:],
            userProfileEnv: userProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: runnerOwnedLast
        )

        let gameArgs = (bundledProfile?.launchArgs ?? []) + (userProfile?.launchArgs ?? []) + (override?.launchArgs ?? [])
        let arguments = [targetExePath] + gameArgs

        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)
        let pinnedPath = (runtimeSource == .managed) ? runtimePath : nil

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
        for (idx, custom) in (override?.customSavePaths ?? []).enumerated() where !custom.isEmpty {
            specs.append(SavePathSpec(rootID: "custom-\(idx)", path: custom, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - 3. RetroArch Runner (Isolated Per-Session Config, Zero Token Leaks)

public struct RetroArchRunner: GameRunner, Sendable {
    public let id: RunnerID = .retroArch
    public let displayName: String = "RetroArch"
    public let supportedSystems: Set<PlatformSystem> = [
        .gameBoy, .gameBoyColor, .gameBoyAdvance, .snes, .nes, .n64,
        .nds, .psx, .saturn, .dreamcast, .genesis, .masterSystem,
        .gameGear, .pcEngine, .atari2600, .neoGeo, .neoGeoPocket, .arcade,
    ]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let userConfigDirectory: URL
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        userConfigDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/RetroArch", isDirectory: true),
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay }
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.userConfigDirectory = userConfigDirectory
        self.screenMetricsProvider = screenMetricsProvider
    }

    public static func coreFilename(for system: PlatformSystem) -> String? {
        switch system {
        case .gameBoy, .gameBoyColor: return "gambatte_libretro.dylib"
        case .gameBoyAdvance: return "mgba_libretro.dylib"
        case .snes: return "snes9x_libretro.dylib"
        case .nes: return "mesen_libretro.dylib"
        case .n64: return "mupen64plus_next_libretro.dylib"
        case .nds: return "melondsds_libretro.dylib"
        case .psx: return "swanstation_libretro.dylib"
        case .saturn: return "mednafen_saturn_libretro.dylib"
        case .dreamcast: return "flycast_libretro.dylib"
        case .genesis, .masterSystem, .gameGear: return "genesis_plus_gx_libretro.dylib"
        case .pcEngine: return "mednafen_pce_fast_libretro.dylib"
        case .atari2600: return "stella_libretro.dylib"
        case .neoGeo, .arcade: return "fbneo_libretro.dylib"
        case .neoGeoPocket: return "mednafen_ngp_libretro.dylib"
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
        guard case let .ready(_, appPath, source) = status else {
            throw RunnerError.runtimeUnavailable("Install RetroArch.app to launch \(game.platformSystem.displayName) games.")
        }

        guard let coreName = Self.coreFilename(for: game.platformSystem) else {
            throw RunnerError.runtimeUnavailable("No RetroArch core mapping for \(game.platformSystem.displayName).")
        }
        let coreURL = userConfigDirectory.appendingPathComponent("cores/\(coreName)")
        guard FileManager.default.fileExists(atPath: coreURL.path) else {
            throw RunnerError.runtimeUnavailable("Required libretro core '\(coreName)' is not installed in \(coreURL.deletingLastPathComponent().path).")
        }

        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("ROM file not found at \(romURL.path).")
        }

        let binaryURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/RetroArch")
        guard FileManager.default.fileExists(atPath: binaryURL.path) else {
            throw RunnerError.runtimeUnavailable("RetroArch executable missing inside \(appPath).")
        }

        let sessionID = UUID().uuidString.lowercased()
        let userBaseConfig = userConfigDirectory.appendingPathComponent("config/retroarch.cfg")
        let userCoreOpts = userConfigDirectory.appendingPathComponent("config/retroarch-core-options.cfg")

        let liveMetrics = await screenMetricsProvider()
        let isolated: RetroArchConfigIsolator.SessionConfigResult
        do {
            isolated = try RetroArchConfigIsolator.prepareSessionConfig(
                sessionID: sessionID,
                ephemeralRunRoot: paths.ephemeralRunDirectory,
                userBaseConfigURL: userBaseConfig,
                userCoreOptionsURL: userCoreOpts,
                displayPolicy: displayPolicy,
                screenMetrics: liveMetrics,
                credentialHandoff: credentialHandoff
            )
        } catch {
            throw RunnerError.configPreparationFailed(error.localizedDescription)
        }

        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: profile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )
        let extraArgs = (profile?.launchArgs ?? []) + (override?.launchArgs ?? [])
        let arguments = ["--config", isolated.configURL.path, "-L", coreURL.path, romURL.path] + extraArgs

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
        let stem = URL(fileURLWithPath: installation.installPath).deletingPathExtension().lastPathComponent
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "retroarch-saves",
                path: userConfigDirectory.appendingPathComponent("saves").path,
                isolation: .sharedDirectory,
                globPatterns: ["\(stem).*", "\(stem)/*"]
            ),
            SavePathSpec(
                rootID: "retroarch-states",
                path: userConfigDirectory.appendingPathComponent("states").path,
                isolation: .sharedDirectory,
                globPatterns: ["\(stem).state*"]
            ),
        ]
        for (idx, custom) in (override?.customSavePaths ?? []).enumerated() where !custom.isEmpty {
            specs.append(SavePathSpec(rootID: "custom-\(idx)", path: custom, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - 4. PPSSPP Runner (PSP)

public struct PPSSPPRunner: GameRunner, Sendable {
    public let id: RunnerID = .ppsspp
    public let displayName: String = "PPSSPP"
    public let supportedSystems: Set<PlatformSystem> = [.psp]

    private let runtimeManager: RuntimeManager
    private let ppssppSaveRoot: URL

    public init(
        runtimeManager: RuntimeManager,
        ppssppSaveRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/ppsspp/PSP/SAVEDATA", isDirectory: true)
    ) {
        self.runtimeManager = runtimeManager
        self.ppssppSaveRoot = ppssppSaveRoot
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
        guard case let .ready(_, appPath, source) = status else {
            throw RunnerError.runtimeUnavailable("Install PPSSPPSDL.app to launch PlayStation Portable games.")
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
            throw RunnerError.runtimeUnavailable("PPSSPP executable missing inside \(appPath).")
        }

        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: profile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )
        var arguments: [String] = []
        if displayPolicy == .couchFullscreen {
            arguments.append("--fullscreen")
        }
        arguments.append(romURL.path)
        arguments.append(contentsOf: (profile?.launchArgs ?? []) + (override?.launchArgs ?? []))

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
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "ppsspp-savedata",
                path: ppssppSaveRoot.path,
                isolation: .sharedDirectory,
                note: "Shared PSP SAVEDATA container."
            ),
        ]
        for (idx, custom) in (override?.customSavePaths ?? []).enumerated() where !custom.isEmpty {
            specs.append(SavePathSpec(rootID: "custom-\(idx)", path: custom, isolation: .gameScoped))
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
    private let dolphinUserDir: URL

    public init(
        runtimeManager: RuntimeManager,
        dolphinUserDir: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Dolphin", isDirectory: true)
    ) {
        self.runtimeManager = runtimeManager
        self.dolphinUserDir = dolphinUserDir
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
        guard case let .ready(_, appPath, source) = status else {
            throw RunnerError.runtimeUnavailable("Install Dolphin.app to launch \(game.platformSystem.displayName) games.")
        }
        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("Disc image not found at \(romURL.path).")
        }
        let binaryURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/Dolphin")
        guard FileManager.default.fileExists(atPath: binaryURL.path) else {
            throw RunnerError.runtimeUnavailable("Dolphin executable missing inside \(appPath).")
        }

        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: profile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )

        let fullscreenFlag = (displayPolicy == .couchFullscreen) ? "True" : "False"
        var arguments = [
            "-b",
            "-C", "Dolphin.Display.Fullscreen=\(fullscreenFlag)",
            "-e", romURL.path,
        ]
        arguments.append(contentsOf: (profile?.launchArgs ?? []) + (override?.launchArgs ?? []))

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
        for (idx, custom) in (override?.customSavePaths ?? []).enumerated() where !custom.isEmpty {
            specs.append(SavePathSpec(rootID: "custom-\(idx)", path: custom, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - 6. Switch Runner (Detection-Only — Never Auto-Downloads)

public struct SwitchRunner: GameRunner, Sendable {
    public let id: RunnerID = .switchMetal
    public let displayName: String = "Switch Emulator"
    public let supportedSystems: Set<PlatformSystem> = [.nintendoSwitch]

    private let runtimeManager: RuntimeManager

    public init(runtimeManager: RuntimeManager) {
        self.runtimeManager = runtimeManager
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["Ryujinx", "Eden", "Sudachi"], managedID: "switch-metal")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(request: InstallRequest, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("Lar Games never downloads Switch emulators, keys, or firmware.")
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
        guard case let .ready(_, appPath, _) = status else {
            throw RunnerError.runtimeUnavailable("Install a local Switch emulator (Ryujinx, Eden, or Sudachi) in /Applications to launch Switch titles.")
        }
        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("Switch ROM not found at \(romURL.path).")
        }

        let appURL = URL(fileURLWithPath: appPath)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let binaryURL = (try? FileManager.default.contentsOfDirectory(at: macOSDir, includingPropertiesForKeys: nil))?
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        guard let binaryURL else {
            throw RunnerError.runtimeUnavailable("Executable missing inside \(appPath).")
        }

        let sessionID = UUID().uuidString.lowercased()
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: profile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )
        var arguments: [String] = []
        if displayPolicy == .couchFullscreen {
            arguments.append("--fullscreen")
        }
        arguments.append(romURL.path)
        arguments.append(contentsOf: (profile?.launchArgs ?? []) + (override?.launchArgs ?? []))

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
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(for game: GameRecord, installation: GameInstallation, override: GameOverride?) async throws -> [SavePathSpec] {
        var specs: [SavePathSpec] = []
        for (idx, custom) in (override?.customSavePaths ?? []).enumerated() where !custom.isEmpty {
            specs.append(SavePathSpec(rootID: "custom-\(idx)", path: custom, isolation: .gameScoped))
        }
        return specs
    }
}

// MARK: - Runner Registry

public struct RunnerRegistry: Sendable {
    private let runners: [RunnerID: any GameRunner]

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        hostCapabilities: HostCapabilities = .current,
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay }
    ) {
        let all: [any GameRunner] = [
            NativeMacOSRunner(runtimeManager: runtimeManager, paths: paths, hostCapabilities: hostCapabilities, profileStore: profileStore),
            WindowsProtonRunner(runtimeManager: runtimeManager, paths: paths, profileStore: profileStore),
            RetroArchRunner(runtimeManager: runtimeManager, paths: paths, screenMetricsProvider: screenMetricsProvider),
            PPSSPPRunner(runtimeManager: runtimeManager),
            DolphinRunner(runtimeManager: runtimeManager),
            SwitchRunner(runtimeManager: runtimeManager),
        ]
        self.runners = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }

    public func runner(for id: RunnerID) -> (any GameRunner)? {
        runners[id]
    }

    /// Resolves the appropriate runner for a logical game + selected installation + optional per-game override.
    public func resolveRunner(
        for game: GameRecord,
        installation: GameInstallation?,
        override: GameOverride?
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
        switch game.platformSystem {
        case .macOS: return runners[.nativeMacOS]
        case .windows: return runners[.windowsProton]
        case .psp: return runners[.ppsspp]
        case .gameCube, .wii: return runners[.dolphin]
        case .nintendoSwitch: return runners[.switchMetal]
        default: return runners[.retroArch]
        }
    }
}

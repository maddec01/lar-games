import Foundation

/// Runner for Windows Steam/PC titles via the intact signed ARM64 Proton/FEX + Metal runtime.
public struct WindowsProtonRunner: GameRunner, Sendable {
    public let id: RunnerID = .windowsProton
    public let displayName: String = "Windows Runtime"
    public let supportedSystems: Set<PlatformSystem> = [.windows]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let steamClientInstallPath: String
    private let configurator = WindowsProtonConfigurator()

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

        let usesDefaultPrefix = !(installation.winePrefixPath?.isEmpty == false)
        let prefixURL: URL
        let prefixAnchor: URL
        if usesDefaultPrefix {
            let resolved = paths.effectiveDefaultPrefixDirectory(forGameID: game.id)
            prefixURL = resolved.url
            prefixAnchor = resolved.anchorRoot
        } else {
            prefixURL = URL(fileURLWithPath: installation.winePrefixPath!, isDirectory: true)
            prefixAnchor = paths.dataRoot
        }
        do {
            if usesDefaultPrefix {
                if prefixAnchor == paths.dataRoot {
                    try ConfigFileWriter.ensureStorageAvailable(paths)
                }
                try ConfigFileWriter.verifyContainedDirectory(prefixURL, inside: prefixAnchor)
                try ConfigFileWriter.verifyContainedDirectory(prefixURL.appendingPathComponent("drive_c/users", isDirectory: true), inside: prefixAnchor)
            }
            _ = try WinePrefixIsolator.isolatePrefix(at: prefixURL)
        } catch {
            throw RunnerError.prefixIsolationFailed(error.localizedDescription)
        }

        let sessionID = UUID().uuidString.lowercased()
        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let launchCfg = configurator.launchConfiguration(
            settings: AppRuntimeSettings(paths: paths, globalDisplayPolicy: displayPolicy),
            effectiveDisplayPolicy: displayPolicy,
            installedRuntimePath: runtimePath
        )

        var runnerDefaults = launchCfg.environment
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
        let usesDefaultPrefix = !(installation.winePrefixPath?.isEmpty == false)
        let prefixURL: URL
        if usesDefaultPrefix {
            let resolved = paths.effectiveDefaultPrefixDirectory(forGameID: game.id)
            if resolved.anchorRoot == paths.dataRoot && paths.isUsingCustomStorageRoot && !paths.isStorageRootAvailable {
                throw RunnerError.runtimeUnavailable(
                    "Your storage location isn't available. Reconnect the drive or choose another location in Settings → Storage."
                )
            }
            try ConfigFileWriter.verifyContainedDirectory(resolved.url, inside: resolved.anchorRoot)
            try ConfigFileWriter.verifyContainedDirectory(
                resolved.url.appendingPathComponent("drive_c/users", isDirectory: true),
                inside: resolved.anchorRoot
            )
            prefixURL = resolved.url
        } else {
            prefixURL = URL(fileURLWithPath: installation.winePrefixPath!, isDirectory: true)
        }
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "wine-prefix-users",
                path: prefixURL.appendingPathComponent("drive_c/users").path,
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

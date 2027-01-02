import Foundation

/// Generic runner for standalone Apple Silicon native emulators (`Ryubing`, `Vita3K`, `RPCS3`,
/// `xemu`, `ares`, `mGBA`, `Flycast`, `Azahar`, `Panda3DS`, `melonDS`, `Cemu`, `DuckStation`,
/// `ARMSX2`, `Play!`, `SameBoy`, `Mesen`, `Lichii`, `Eglantine`), automatically consuming each
/// emulator's modular `RuntimeConfigurator` for isolated data dirs, CLI args, env vars, and save roots.
public struct StandaloneEmulatorRunner: GameRunner, Sendable {
    public let suggestion: EmulatorSuggestion
    public var id: RunnerID { suggestion.runnerID }
    public var displayName: String { suggestion.displayName }
    public var supportedSystems: Set<PlatformSystem> { suggestion.supportedSystems }

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let homeDirectory: URL
    private let windowControlProvider: @Sendable () async -> Bool

    public init(
        suggestion: EmulatorSuggestion,
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.suggestion = suggestion
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.homeDirectory = homeDirectory
        self.windowControlProvider = windowControlProvider
    }

    private var configurator: (any RuntimeConfigurator)? {
        RuntimeRegistry.configurator(for: suggestion.managedRuntimeID)
    }

    private func resolveIsolation(source: RuntimeSource?) throws -> Bool {
        guard let configurator, configurator.storageIsolation != .appManaged else { return false }
        switch RuntimeIsolationPolicy.resolveIsolation(
            runtimeID: suggestion.managedRuntimeID,
            source: source,
            paths: paths
        ) {
        case .isolated:
            return true
        case .unmanaged:
            return false
        case let .storageUnavailable(msg):
            throw RunnerError.runtimeUnavailable(msg)
        }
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
        throw RunnerError.installationNotSupported("\(request.game.platformSystem.displayName) ROMs are added from local folders in Settings → Folders.")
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

        let windowControl = await windowControlProvider()
        let appSettings = AppRuntimeSettings(
            paths: paths,
            globalDisplayPolicy: displayPolicy,
            windowControlEnabled: windowControl
        )
        let useManaged = try resolveIsolation(source: source)
        let launchCfg: RuntimeLaunchConfiguration
        if useManaged, let configurator {
            let dataDir = paths.emulatorDataDirectory(for: suggestion.managedRuntimeID)
            let candidateCfg = configurator.launchConfiguration(
                settings: appSettings,
                effectiveDisplayPolicy: displayPolicy,
                context: RuntimeInstallContext(path: appPath, source: source)
            )
            do {
                try ConfigFileWriter.ensureStorageAvailable(paths)
                try ConfigFileWriter.verifyContainedDirectory(dataDir, inside: paths.dataRoot)
                for root in candidateCfg.saveRoots {
                    try ConfigFileWriter.verifyContainedDirectory(URL(fileURLWithPath: root.path, isDirectory: true), inside: paths.dataRoot)
                }
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
            launchCfg = candidateCfg
        } else {
            launchCfg = RuntimeLaunchConfiguration()
        }

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()
        var runnerOwned: [String: String] = ["LAR_SESSION_ID": sessionID]
        runnerOwned.merge(launchCfg.environment) { _, new in new }

        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: runnerOwned
        )

        let spec = suggestion.launchSpec
        let startPolicy = displayPolicy.startPolicy(windowControl: windowControl)
        var arguments = launchCfg.arguments + spec.baseArguments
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
        let detectedSource: RuntimeSource?
        if case let .ready(_, _, src, _) = await runtimeStatus() {
            detectedSource = src
        } else {
            detectedSource = nil
        }
        var specs: [SavePathSpec] = []
        if try resolveIsolation(source: detectedSource), let configurator {
            let dataDir = paths.emulatorDataDirectory(for: suggestion.managedRuntimeID)
            let launchCfg = configurator.launchConfiguration(
                settings: AppRuntimeSettings(paths: paths),
                effectiveDisplayPolicy: .desktopWindow,
                context: RuntimeInstallContext(source: detectedSource)
            )
            do {
                try ConfigFileWriter.verifyContainedDirectory(dataDir, inside: paths.dataRoot)
                for root in launchCfg.saveRoots {
                    try ConfigFileWriter.verifyContainedDirectory(URL(fileURLWithPath: root.path, isDirectory: true), inside: paths.dataRoot)
                }
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
            specs.append(contentsOf: launchCfg.saveRoots)
        } else if let rel = suggestion.launchSpec.defaultSaveSubpathRelativeToHome, !rel.isEmpty {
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

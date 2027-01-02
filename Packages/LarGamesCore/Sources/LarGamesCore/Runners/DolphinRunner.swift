import Foundation

/// Runner for Dolphin (GameCube & Wii), wired to `DolphinConfigurator` so managed installs
/// use `-u <StorageRoot>/EmulatorData/dolphin`, Metal graphics, and isolated memory cards/Wii saves.
public struct DolphinRunner: GameRunner, Sendable {
    public let id: RunnerID = .dolphin
    public let displayName: String = "Dolphin"
    public let supportedSystems: Set<PlatformSystem> = [.gameCube, .wii]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let explicitUserDir: URL?
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics
    private let windowControlProvider: @Sendable () async -> Bool
    private let configurator = DolphinConfigurator()

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        dolphinUserDir: URL? = nil,
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay },
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.explicitUserDir = dolphinUserDir
        self.screenMetricsProvider = screenMetricsProvider
        self.windowControlProvider = windowControlProvider
    }

    private func resolveUserDirDecision(source: RuntimeSource?) -> RuntimeIsolationDecision {
        guard explicitUserDir == nil else { return .unmanaged }
        return RuntimeIsolationPolicy.resolveIsolation(runtimeID: "dolphin", source: source, paths: paths)
    }

    private func resolvedUserDir(source: RuntimeSource?) throws -> (url: URL, isManagedIsolated: Bool) {
        if let explicitUserDir {
            return (explicitUserDir, false)
        }
        switch resolveUserDirDecision(source: source) {
        case let .isolated(dir):
            return (dir, true)
        case .unmanaged:
            return (
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/Dolphin", isDirectory: true),
                false
            )
        case let .storageUnavailable(msg):
            throw RunnerError.runtimeUnavailable(msg)
        }
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["Dolphin"], managedID: "dolphin")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(request: InstallRequest, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("GameCube and Wii ROMs are added from local folders in Settings → Folders.")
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

        let liveMetrics = await screenMetricsProvider()
        let windowControl = await windowControlProvider()
        let resolvedUser = try resolvedUserDir(source: source)
        let isolatedDir: URL?
        if resolvedUser.isManagedIsolated {
            let dir = resolvedUser.url
            let saveSubdir = dir.appendingPathComponent(game.platformSystem == .wii ? "Wii/title" : "GC", isDirectory: true)
            do {
                try ConfigFileWriter.ensureStorageAvailable(paths)
                try ConfigFileWriter.verifyContainedDirectory(dir, inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(saveSubdir, inside: paths.dataRoot)
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
            isolatedDir = dir
        } else {
            isolatedDir = nil
        }

        let startPolicy = displayPolicy.startPolicy(windowControl: windowControl)
        var arguments = DolphinConfigurator.launchArguments(
            isolatedUserDirectory: isolatedDir,
            startPolicy: startPolicy,
            screenMetrics: liveMetrics
        )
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
        let detectedSource: RuntimeSource?
        if case let .ready(_, _, src, _) = await runtimeStatus() {
            detectedSource = src
        } else {
            detectedSource = nil
        }
        let resolvedUser = try resolvedUserDir(source: detectedSource)
        let saveDir = resolvedUser.url.appendingPathComponent(sub, isDirectory: true)
        if resolvedUser.isManagedIsolated {
            do {
                try ConfigFileWriter.verifyContainedDirectory(resolvedUser.url, inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(saveDir, inside: paths.dataRoot)
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
        }
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "dolphin-\(game.platformSystem.rawValue)",
                path: saveDir.path,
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

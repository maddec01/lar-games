import Foundation

/// Runner for PPSSPP (PlayStation Portable), wired to `PPSSPPConfigurator` so managed installs
/// isolate their memory stick (`--memstick=<StorageRoot>/EmulatorData/ppsspp`), Metal backend, and saves.
public struct PPSSPPRunner: GameRunner, Sendable {
    public let id: RunnerID = .ppsspp
    public let displayName: String = "PPSSPP"
    public let supportedSystems: Set<PlatformSystem> = [.psp]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let explicitSaveRoot: URL?
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics
    private let configurator = PPSSPPConfigurator()

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        ppssppSaveRoot: URL? = nil,
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay }
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.explicitSaveRoot = ppssppSaveRoot
        self.screenMetricsProvider = screenMetricsProvider
    }

    private func resolveMemstickMode(source: RuntimeSource?, version: String?) throws -> Bool {
        guard explicitSaveRoot == nil else { return false }
        switch RuntimeIsolationPolicy.resolveIsolation(runtimeID: "ppsspp", source: source, paths: paths) {
        case .isolated:
            return PPSSPPConfigurator.supportsMemstickFlag(version: version)
        case .unmanaged:
            return false
        case let .storageUnavailable(msg):
            throw RunnerError.runtimeUnavailable(msg)
        }
    }

    private func resolvedSaveRoot(source: RuntimeSource?, version: String?) throws -> (url: URL, isManagedIsolated: Bool) {
        if let explicitSaveRoot {
            return (explicitSaveRoot, false)
        }
        if try resolveMemstickMode(source: source, version: version) {
            return (configurator.saveDataDirectory(for: paths), true)
        }
        return (
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/ppsspp/PSP/SAVEDATA", isDirectory: true),
            false
        )
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["PPSSPPSDL", "PPSSPP"], managedID: "ppsspp")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(request: InstallRequest, progress: @escaping @Sendable (InstallProgress) -> Void) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("PSP ROMs are added from local folders in Settings → Folders.")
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
        guard case let .ready(version, appPath, source, _) = status else {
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

        let liveMetrics = await screenMetricsProvider()
        let useManaged = try resolveMemstickMode(source: source, version: version)
        if useManaged {
            do {
                try ConfigFileWriter.ensureStorageAvailable(paths)
                try ConfigFileWriter.verifyContainedDirectory(configurator.dataDirectory(for: paths), inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(configurator.saveDataDirectory(for: paths), inside: paths.dataRoot)
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
        }
        let appSettings = AppRuntimeSettings(
            paths: paths,
            globalDisplayPolicy: displayPolicy,
            screenMetrics: liveMetrics
        )

        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let sessionID = UUID().uuidString.lowercased()
        let launchCfg = configurator.launchConfiguration(
            settings: appSettings,
            effectiveDisplayPolicy: displayPolicy,
            context: RuntimeInstallContext(path: appPath, version: version, source: source)
        )

        var runnerOwned: [String: String] = ["LAR_SESSION_ID": sessionID]
        runnerOwned.merge(launchCfg.environment) { _, new in new }
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: runnerOwned
        )

        let fm = FileManager.default
        let sessionDir = paths.ephemeralRunDirectory.appendingPathComponent(sessionID, isDirectory: true)
        let appendConfigURL = sessionDir.appendingPathComponent("ppsspp-display.ini", isDirectory: false)
        let iniContent: String
        var arguments: [String] = []
        if useManaged {
            arguments.append(contentsOf: launchCfg.arguments)
        }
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
            let frame = liveMetrics.belowMenuBarFrame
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
        let resolvedRoot: (url: URL, isManagedIsolated: Bool)
        if let explicitSaveRoot {
            resolvedRoot = (explicitSaveRoot, false)
        } else {
            let status = await runtimeStatus()
            if case let .ready(version, _, source, _) = status {
                resolvedRoot = try resolvedSaveRoot(source: source, version: version)
            } else {
                resolvedRoot = try resolvedSaveRoot(source: nil, version: nil)
            }
        }
        if resolvedRoot.isManagedIsolated {
            do {
                try ConfigFileWriter.verifyContainedDirectory(configurator.dataDirectory(for: paths), inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(resolvedRoot.url, inside: paths.dataRoot)
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
        }
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "ppsspp-savedata",
                path: resolvedRoot.url.path,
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

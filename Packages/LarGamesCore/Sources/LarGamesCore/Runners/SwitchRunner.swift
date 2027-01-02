import Foundation

/// Runner for MacGlantine (Switch 1 & 2 native SwiftUI + Metal emulator).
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
        throw RunnerError.installationNotSupported("Switch ROMs are added from local folders in Settings → Folders.")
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

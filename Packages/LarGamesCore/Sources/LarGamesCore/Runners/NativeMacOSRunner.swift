import Foundation

/// Runner for native macOS Steam builds and standalone macOS `.app` titles.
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
            throw RunnerError.installationNotSupported("Standalone macOS apps are added from local folders in Settings → Folders.")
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

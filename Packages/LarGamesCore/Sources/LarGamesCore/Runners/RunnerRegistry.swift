import Foundation

/// Central registry assembling all `GameRunner` implementations and resolving which runner handles a game.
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
            DolphinRunner(runtimeManager: runtimeManager, paths: paths, profileStore: profileStore, screenMetricsProvider: screenMetricsProvider, windowControlProvider: windowControlProvider),
            SwitchRunner(runtimeManager: runtimeManager, profileStore: profileStore, windowControlProvider: windowControlProvider),
        ]
        let specializedIDs = Set(specialized.map(\.id))
        let standalone: [any GameRunner] = EmulatorSuggestionCatalog.allSuggestions
            .filter { !specializedIDs.contains($0.runnerID) }
            .map {
                StandaloneEmulatorRunner(
                    suggestion: $0,
                    runtimeManager: runtimeManager,
                    paths: paths,
                    profileStore: profileStore,
                    windowControlProvider: windowControlProvider
                )
            }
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

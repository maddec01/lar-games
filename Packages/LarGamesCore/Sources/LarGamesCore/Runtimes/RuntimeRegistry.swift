import Foundation

/// Single modular registry pairing every runtime & Apple Silicon emulator in Lar Games
/// with its decoupled `RuntimeConfigurator`.
///
/// Adding or modifying a runtime's configuration lives strictly in its configurator + this registry;
/// runners, post-install hooks, and UI details all read from here so they never drift out of sync.
public enum RuntimeRegistry: Sendable {
    /// All registered runtime configurators covering PC tooling and every suggested Apple Silicon emulator.
    public static let allConfigurators: [any RuntimeConfigurator] = {
        var list: [any RuntimeConfigurator] = [
            WindowsProtonConfigurator(),
            DepotDownloaderConfigurator(),
            RetroArchConfigurator(),
            DolphinConfigurator(),
            PPSSPPConfigurator(),
            RyubingConfigurator(),
            NativeSwitchEmulatorConfigurator(
                runtimeID: "switch-metal",
                displayName: "MacGlantine",
                fullscreenFlag: "--fullscreen",
                romFlag: "-g",
                rendererSummary: "Native Metal (KosmicKrisp)"
            ),
            NativeSwitchEmulatorConfigurator(
                runtimeID: "lichii",
                displayName: "Lichii",
                fullscreenFlag: "-f",
                romFlag: "-g",
                rendererSummary: "Native Apple Silicon arm64"
            ),
            NativeSwitchEmulatorConfigurator(
                runtimeID: "eglantine",
                displayName: "Eglantine",
                fullscreenFlag: "-f",
                romFlag: "-g",
                rendererSummary: "Native Apple Silicon arm64"
            ),
            Vita3KConfigurator(),
            XemuConfigurator(),
            AresConfigurator(),
            MGBAConfigurator(),
        ]

        let specializedIDs = Set(list.map(\.runtimeID))
        for suggestion in EmulatorSuggestionCatalog.allSuggestions where !specializedIDs.contains(suggestion.managedRuntimeID) {
            list.append(AppManagedEmulatorConfigurator(
                runtimeID: suggestion.managedRuntimeID,
                displayName: suggestion.displayName,
                rendererSummary: rendererSummary(for: suggestion.runnerID),
                launchSpec: suggestion.launchSpec
            ))
        }
        return list
    }()

    private static let byManagedID: [String: any RuntimeConfigurator] = Dictionary(
        uniqueKeysWithValues: allConfigurators.map { ($0.runtimeID, $0) }
    )

    /// Looks up the modular configurator for either a managed runtime ID (`"proton-arm64"`, `"retroarch"`,
    /// `"depotdownloader-arm64"`, `"dolphin"`, etc.) or a `RunnerID.rawValue` (`"windows-proton"`, etc.).
    public static func configurator(for id: String) -> (any RuntimeConfigurator)? {
        if let direct = byManagedID[id] {
            return direct
        }
        if let runner = RunnerID(rawValue: id), let managedID = runner.managedRuntimeID {
            return byManagedID[managedID]
        }
        return nil
    }

    public static func configurator(for runnerID: RunnerID) -> (any RuntimeConfigurator)? {
        guard let managedID = runnerID.managedRuntimeID else { return nil }
        return byManagedID[managedID]
    }

    /// Maps any UI/runner identifier (`"windows-proton"`, `"retroarch"`, `"depotdownloader-arm64"`)
    /// to its canonical managed runtime ID (`"proton-arm64"`, `"retroarch"`, `"depotdownloader-arm64"`).
    public static func canonicalManagedID(for id: String) -> String {
        if let runner = RunnerID(rawValue: id), let managedID = runner.managedRuntimeID {
            return managedID
        }
        return id
    }

    /// Maps a managed runtime ID back to its UI/runner lookup key (`"proton-arm64"` -> `"windows-proton"`).
    public static func uiKey(forManagedID managedID: String) -> String {
        switch managedID {
        case "proton-arm64": return RunnerID.windowsProton.rawValue
        default: return managedID
        }
    }

    private static func rendererSummary(for runnerID: RunnerID) -> String {
        switch runnerID {
        case .cemu: return "Native Metal (Apple Silicon)"
        case .azahar: return "Native Apple Silicon (Vulkan / MoltenVK)"
        case .panda3ds: return "Native Metal (Universal)"
        case .melonDS: return "Native arm64 JIT (OpenGL / Software)"
        case .sameBoy: return "Native Cocoa (Universal)"
        case .duckStation: return "Native Metal (Universal)"
        case .armsx2: return "Native arm64 JIT + Metal"
        case .playPS2: return "Native Apple Silicon HLE"
        case .rpcs3: return "Vulkan (MoltenVK) · LLVM arm64"
        case .flycast: return "Native Metal / MetalFX (Apple Silicon)"
        case .mesen: return "Native Apple Silicon arm64"
        default: return "Native Apple Silicon"
        }
    }
}

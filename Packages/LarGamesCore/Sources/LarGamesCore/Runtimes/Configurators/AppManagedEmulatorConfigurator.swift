import Foundation

/// Honest modular configurator for standalone Apple Silicon macOS emulators whose upstream macOS
/// builds manage user data in standard macOS directories (`RPCS3`, `Flycast`, `Cemu`, `Azahar`,
/// `Panda3DS`, `melonDS`, `DuckStation`, `ARMSX2`, `Play!`, `SameBoy`, `Mesen`).
///
/// Rather than writing unused decoy files or creating fragile symlinks in `~/Library/Application Support`,
/// Lar Games stores the managed `.app` bundle inside the user's Storage Location, applies every verified
/// launch flag and display policy cleanly, and tracks the emulator's real macOS save directory in Save Vault.
public struct AppManagedEmulatorConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String
    public let displayName: String
    public let rendererSummary: String
    public let launchSpec: EmulatorLaunchSpec
    public let storageIsolation: RuntimeStorageIsolationMode = .appManaged
    public var storageIsolationNote: String {
        "\(displayName) manages its own macOS user data folder; Lar Games keeps the `.app` bundle inside your storage location and configures verified launch flags and Save Vault paths."
    }

    public init(
        runtimeID: String,
        displayName: String,
        rendererSummary: String,
        launchSpec: EmulatorLaunchSpec
    ) {
        self.runtimeID = runtimeID
        self.displayName = displayName
        self.rendererSummary = rendererSummary
        self.launchSpec = launchSpec
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let installedRuntimePath = context.path
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
        let isInstalled = installedRuntimePath != nil
        var previewArgs = launchSpec.baseArguments
        if let flag = startPolicy.startsFullscreen ? launchSpec.fullscreenFlag : launchSpec.windowedFlag {
            previewArgs.append(flag)
        }
        switch launchSpec.romStyle {
        case .positional: previewArgs.append("<rom>")
        case let .flagged(flag): previewArgs.append(contentsOf: [flag, "<rom>"])
        }

        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        let defaultSavePath: String? = launchSpec.defaultSaveSubpathRelativeToHome.map {
            homeDir.appendingPathComponent($0, isDirectory: true).standardizedFileURL.path
        }

        var items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "\(runtimeID).bundle",
                label: "App Bundle Location",
                value: installedRuntimePath.map { ($0 as NSString).abbreviatingWithTildeInPath }
                    ?? ConfigFileWriter.displayPath(settings.paths.runtimesDirectory.appendingPathComponent(runtimeID)),
                category: .storage,
                detail: "Managed `.app` bundle is stored inside your chosen Lar Games storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "\(runtimeID).graphics",
                label: "Graphics Architecture",
                value: rendererSummary,
                category: .graphics,
                detail: "Verified Apple Silicon native (`arm64` / Universal) build — zero Rosetta 2 overhead.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "\(runtimeID).display",
                label: "Display Mode",
                value: displaySummary(requested: settings.globalDisplayPolicy, startPolicy: startPolicy),
                category: .display,
                detail: displayDetail(startPolicy: startPolicy),
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: false
            ),
        ]

        if let savePath = defaultSavePath {
            items.append(RuntimeConfigSetting(
                id: "\(runtimeID).saves",
                label: "Save Location (Emulator-Managed)",
                value: (savePath as NSString).abbreviatingWithTildeInPath,
                category: .saves,
                detail: "\(launchSpec.saveNote ?? "Standard macOS save folder.") Tracked automatically by Save Vault.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ))
        } else {
            items.append(RuntimeConfigSetting(
                id: "\(runtimeID).saves",
                label: "User Data & Saves",
                value: "Managed by \(displayName)",
                category: .saves,
                detail: "\(displayName) does not expose a verified CLI data-folder override on macOS; saves remain in its standard folder.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ))
        }

        return RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: nil,
            dataDirectoryExists: false,
            configFilePaths: [],
            existingConfigFilePaths: [],
            saveDirectoryPaths: defaultSavePath.map { [$0] } ?? [],
            settings: items,
            isConfiguredOnDisk: isInstalled,
            needsReconfiguration: false,
            lastConfiguredAt: nil,
            launchArgumentsPreview: previewArgs,
            launchEnvironmentPreview: [:]
        )
    }

    @discardableResult
    public func applyConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) throws -> RuntimeConfigurationReport {
        try ConfigFileWriter.ensureStorageAvailable(settings.paths)
        return describeConfiguration(settings: settings, context: context)
    }

    public func launchConfiguration(
        settings: AppRuntimeSettings,
        effectiveDisplayPolicy: DisplayPolicy,
        context: RuntimeInstallContext
    ) -> RuntimeLaunchConfiguration {
        let homeDir = FileManager.default.homeDirectoryForCurrentUser
        var saveRoots: [SavePathSpec] = []
        if let rel = launchSpec.defaultSaveSubpathRelativeToHome, !rel.isEmpty {
            let path = homeDir.appendingPathComponent(rel, isDirectory: true).standardizedFileURL.path
            saveRoots.append(SavePathSpec(
                rootID: "\(runtimeID)-saves",
                path: path,
                isolation: .sharedDirectory,
                note: launchSpec.saveNote ?? "Shared \(displayName) save container."
            ))
        }
        return RuntimeLaunchConfiguration(arguments: [], environment: [:], saveRoots: saveRoots)
    }

    private func displaySummary(requested: DisplayPolicy, startPolicy: DisplayPolicy) -> String {
        if startPolicy.startsFullscreen, let fs = launchSpec.fullscreenFlag {
            return "\(requested.title) (\(fs))"
        }
        if !startPolicy.startsFullscreen, let win = launchSpec.windowedFlag {
            return "\(requested.title) (\(win))"
        }
        return requested.title
    }

    private func displayDetail(startPolicy: DisplayPolicy) -> String {
        if startPolicy.startsFullscreen, let fs = launchSpec.fullscreenFlag {
            return "Passes `\(fs)` on launch to start fullscreen."
        }
        if !startPolicy.startsFullscreen, let win = launchSpec.windowedFlag {
            return "Passes `\(win)` on launch for windowed presentation."
        }
        return "Launches cleanly and hands off window arrangement to Lar Games when enabled."
    }
}

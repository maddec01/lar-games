import Foundation

/// Modular configurator for Ryubing (`ryubing` — Nintendo Switch 1).
/// Uses Ryujinx/Ryubing's native `--root-data-dir <dir>` flag so NAND, saves, keys, and shader caches
/// live inside `<StorageRoot>/EmulatorData/ryubing/`.
///
/// Note: Ryubing's `ConfigurationFileFormat.TryLoad` rejects a `Config.json` with `version == 0`
/// (renaming it as corrupt on first launch), so Lar Games never synthesizes an incomplete `Config.json`
/// from scratch — it passes `--root-data-dir` and `--hide-updates` on launch, and merges keys into
/// `Config.json` ONLY after Ryubing has initialized a valid schema with `version >= 1`.
public struct RyubingConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "ryubing"
    public let displayName: String = "Ryubing"
    public let storageIsolation: RuntimeStorageIsolationMode = .fullyIsolated
    public let storageIsolationNote: String =
        "Passed via `--root-data-dir` so Ryubing stores `Config.json`, Switch saves, keys, and shader caches strictly inside your Lar Games storage location."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func configJSONURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("Config.json", isDirectory: false)
    }

    public func saveDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("bis/user/save", isDirectory: true)
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Application Support/Ryujinx", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("bis/user/save", isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("system", isDirectory: true))
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let configURL = configJSONURL(for: settings.paths)
        let saveDir = saveDirectory(for: settings.paths)
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)

        let fm = FileManager.default
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let markerApplicable = marker != nil && (
            context.source != .systemApplication
                || marker?.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue
        )
        let existingFiles = ConfigFileWriter.existingPaths(from: [configURL.path])
        let configJSON: [String: Any]? = {
            guard existingFiles.contains(configURL.path),
                  let data = try? Data(contentsOf: configURL) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }()
        let hasAppliedGraphics = (configJSON?["graphics_backend"] as? String) == "Vulkan"
            && (configJSON?["enable_shader_cache"] as? Bool) == true
        let hasAppliedUpdates = (configJSON?["check_updates_on_start"] as? Bool) == false
        let isConfigured = markerApplicable && fm.fileExists(atPath: dataDir.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "ryubing.datadir",
                label: "Root Data Directory",
                value: ConfigFileWriter.displayPath(dataDir),
                category: .storage,
                detail: "Passed via `--root-data-dir` so NAND, firmware, keys, and configs stay in your Lar Games storage folder.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ryubing.graphics",
                label: "Graphics & Shader Cache",
                value: "Vulkan (MoltenVK) · Shader Cache On",
                category: .graphics,
                detail: "Preserves Ryubing's native schema on first launch and merges shader cache & Vulkan defaults into `Config.json` once initialized.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: hasAppliedGraphics
            ),
            RuntimeConfigSetting(
                id: "ryubing.display",
                label: "Display Mode",
                value: startPolicy.startsFullscreen ? "\(settings.globalDisplayPolicy.title) (--fullscreen)" : "\(settings.globalDisplayPolicy.title) (Windowed)",
                category: .display,
                detail: "Honors Display Mode and Arrange Game Windows when launching titles.",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "ryubing.updates",
                label: "Startup Update Prompts",
                value: "Disabled",
                category: .experience,
                detail: "Passes `--hide-updates` on launch and disables `check_updates_on_start` once `Config.json` exists.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: hasAppliedUpdates
            ),
            RuntimeConfigSetting(
                id: "ryubing.saves",
                label: "Switch Saves",
                value: ConfigFileWriter.displayPath(saveDir),
                category: .saves,
                detail: "Stored inside the isolated root data directory and tracked by Save Vault.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
        ]

        return RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: dataDir,
            dataDirectoryExists: fm.fileExists(atPath: dataDir.path),
            configFilePaths: [configURL.path],
            existingConfigFilePaths: existingFiles,
            saveDirectoryPaths: [saveDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: ["--root-data-dir", ConfigFileWriter.displayPath(dataDir), "--hide-updates"],
            launchEnvironmentPreview: [:]
        )
    }

    @discardableResult
    public func applyConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) throws -> RuntimeConfigurationReport {
        try ConfigFileWriter.ensureStorageAvailable(settings.paths)
        let anchor = settings.paths.dataRoot
        let dataDir = dataDirectory(for: settings.paths)
        let saveDir = saveDirectory(for: settings.paths)

        for dir in [dataDir, saveDir] {
            try ConfigFileWriter.ensureContainedDirectory(dir, inside: anchor)
        }

        let configURL = configJSONURL(for: settings.paths)
        var writtenConfigs: [String] = []
        // Only patch an existing valid Ryubing Config.json (`version >= 1`) so we never write a partial
        // schema that Ryubing's `TryLoad` would reject and rename on first launch.
        if let existingText = try ConfigFileWriter.readExistingTextIfPresent(at: configURL, inside: anchor) {
            let existingData = Data(existingText.utf8)
            guard let parsed = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
                throw RuntimeConfigurationError.configReadFailed(
                    "Existing Config.json isn't valid JSON. Refusing to overwrite Ryubing settings."
                )
            }
            if let schemaVersion = parsed["version"] as? Int, schemaVersion >= 1 {
                let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
                let merged = try JSONConfigEditor.merge(
                    existingData: existingData,
                    updates: [
                        "check_updates_on_start": false,
                        "enable_shader_cache": true,
                        "start_fullscreen": startPolicy.startsFullscreen,
                        "graphics_backend": "Vulkan",
                    ]
                )
                try ConfigFileWriter.writeAtomically(merged, to: configURL, inside: anchor)
                writtenConfigs.append(configURL.path)
            }
        }

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: writtenConfigs,
            configuredRuntimeSource: (context.source ?? .managed).rawValue
        )
        try marker.write(in: dataDir, anchorRoot: anchor)

        return describeConfiguration(settings: settings, context: context)
    }

    public func launchConfiguration(
        settings: AppRuntimeSettings,
        effectiveDisplayPolicy: DisplayPolicy,
        context: RuntimeInstallContext
    ) -> RuntimeLaunchConfiguration {
        let dataDir = dataDirectory(for: settings.paths)
        let saveDir = saveDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: ["--root-data-dir", dataDir.path, "--hide-updates"],
            environment: [:],
            saveRoots: [
                SavePathSpec(
                    rootID: "ryubing-saves",
                    path: saveDir.path,
                    isolation: .sharedDirectory,
                    note: "Isolated Ryubing Switch save container."
                ),
            ]
        )
    }
}

/// Configurator for native macOS Switch 1 & 2 emulators (`MacGlantine`, `Lichii`, `Eglantine`)
/// whose macOS builds manage their own app container/preferences natively.
public struct NativeSwitchEmulatorConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String
    public let displayName: String
    public let fullscreenFlag: String
    public let romFlag: String
    public let rendererSummary: String
    public let storageIsolation: RuntimeStorageIsolationMode = .appManaged
    public var storageIsolationNote: String {
        "\(displayName) manages its own macOS user data container; Lar Games stores the app bundle inside your storage location and configures launch flags."
    }

    public init(
        runtimeID: String,
        displayName: String,
        fullscreenFlag: String,
        romFlag: String = "-g",
        rendererSummary: String = "Native Metal (Apple Silicon)"
    ) {
        self.runtimeID = runtimeID
        self.displayName = displayName
        self.fullscreenFlag = fullscreenFlag
        self.romFlag = romFlag
        self.rendererSummary = rendererSummary
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let installedRuntimePath = context.path
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
        let isInstalled = installedRuntimePath != nil
        var previewArgs: [String] = []
        if startPolicy.startsFullscreen {
            previewArgs.append(fullscreenFlag)
        }
        previewArgs.append(contentsOf: [romFlag, "<rom>"])

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "\(runtimeID).bundle",
                label: "App Bundle Location",
                value: installedRuntimePath.map { ($0 as NSString).abbreviatingWithTildeInPath }
                    ?? ConfigFileWriter.displayPath(settings.paths.runtimesDirectory.appendingPathComponent(runtimeID)),
                category: .storage,
                detail: "Managed app binary lives inside your Lar Games storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "\(runtimeID).graphics",
                label: "Graphics Renderer",
                value: rendererSummary,
                category: .graphics,
                detail: "Runs natively on Apple Silicon Metal without Rosetta 2.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "\(runtimeID).display",
                label: "Display Mode",
                value: startPolicy.startsFullscreen ? "\(settings.globalDisplayPolicy.title) (\(fullscreenFlag))" : "\(settings.globalDisplayPolicy.title) (Windowed)",
                category: .display,
                detail: "Passes `\(fullscreenFlag)` when fullscreen is requested (or starts windowed for Lar Games window control).",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "\(runtimeID).userdata",
                label: "User Data & NAND",
                value: "Managed by \(displayName)",
                category: .saves,
                detail: "\(displayName) does not expose a CLI data-directory override on macOS; keys, firmware, and saves remain in its own app data folder.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ),
        ]

        return RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: nil,
            dataDirectoryExists: false,
            configFilePaths: [],
            existingConfigFilePaths: [],
            saveDirectoryPaths: [],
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
        RuntimeLaunchConfiguration()
    }
}

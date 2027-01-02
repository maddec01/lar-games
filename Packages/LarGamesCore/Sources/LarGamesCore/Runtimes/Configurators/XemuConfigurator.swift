import Foundation

/// Modular configurator for xemu (`xemu` — Original Xbox).
/// Uses `-config_path <StorageRoot>/EmulatorData/xemu/xemu.toml` so configuration and EEPROM
/// stay inside your storage location. Save Vault tracks only `eeprom.bin` (never hashing multi-GB
/// virtual Xbox HDD images).
public struct XemuConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "xemu"
    public let displayName: String = "xemu"
    public let storageIsolation: RuntimeStorageIsolationMode = .configAndSavesIsolated
    public let storageIsolationNote: String =
        "Launched with `-config_path` so `xemu.toml` and `eeprom.bin` live inside your Lar Games storage location (configure your Xbox BIOS/HDD paths in xemu's System settings)."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func tomlURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("xemu.toml", isDirectory: false)
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Application Support/xemu/xemu", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base)
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let configURL = tomlURL(for: settings.paths)
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
        let fm = FileManager.default
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let markerApplicable = marker != nil && (
            context.source != .systemApplication
                || marker?.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue
        )
        let existingFiles = ConfigFileWriter.existingPaths(from: [configURL.path])
        let isConfigured = markerApplicable && existingFiles.contains(configURL.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "xemu.config",
                label: "Isolated Config (`xemu.toml`)",
                value: ConfigFileWriter.displayPath(configURL),
                category: .storage,
                detail: "Passed via `-config_path` so xemu configuration and `eeprom.bin` stay inside your storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "xemu.display",
                label: "Display Mode",
                value: startPolicy.startsFullscreen ? "\(settings.globalDisplayPolicy.title) (-full-screen)" : "\(settings.globalDisplayPolicy.title) (Windowed)",
                category: .display,
                detail: "Sets `fullscreen_on_startup` in `xemu.toml` and passes `-full-screen` when requested.",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "xemu.updates",
                label: "Welcome & Update Prompts",
                value: "Disabled",
                category: .experience,
                detail: "Sets `[general] show_welcome = false` and `[general.updates] check = false` so Lar Games manages updates without popups.",
                influencedByAppSetting: nil,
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
            saveDirectoryPaths: [dataDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: ["-config_path", ConfigFileWriter.displayPath(configURL)],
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
        try ConfigFileWriter.ensureContainedDirectory(dataDir, inside: anchor)

        let configURL = tomlURL(for: settings.paths)
        let existing = try ConfigFileWriter.readExistingTextIfPresent(at: configURL, inside: anchor)
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
        let eepromPath = dataDir.appendingPathComponent("eeprom.bin").path

        let merged = TOMLSectionEditor.merge(
            existing: existing,
            sections: [
                .init(section: "general", values: [
                    ("show_welcome", "false"),
                ]),
                .init(section: "general.updates", values: [
                    ("check", "false"),
                ]),
                .init(section: "display.window", values: [
                    ("fullscreen_on_startup", startPolicy.startsFullscreen ? "true" : "false"),
                ]),
                .init(section: "sys.files", values: [
                    ("eeprom_path", TOMLSectionEditor.quote(eepromPath)),
                ]),
            ]
        )
        try ConfigFileWriter.writeTextAtomically(merged, to: configURL, inside: anchor)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [configURL.path],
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
        let configURL = tomlURL(for: settings.paths)
        let dataDir = dataDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: ["-config_path", configURL.path],
            environment: [:],
            saveRoots: [
                SavePathSpec(
                    rootID: "xemu-eeprom",
                    path: dataDir.path,
                    isolation: .sharedDirectory,
                    globPatterns: ["eeprom.bin"],
                    note: "Isolated xemu EEPROM configuration (excludes multi-GB Xbox HDD images)."
                ),
            ]
        )
    }
}

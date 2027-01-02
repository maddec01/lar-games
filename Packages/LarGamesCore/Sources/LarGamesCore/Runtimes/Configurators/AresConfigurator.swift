import Foundation

/// Modular configurator for ares (`ares` — Multi-System Metal).
/// Uses `--settings-file <StorageRoot>/EmulatorData/ares/settings.bml` to configure Metal video
/// output and isolate Saves and Firmware folders inside your storage location.
public struct AresConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "ares"
    public let displayName: String = "ares"
    public let storageIsolation: RuntimeStorageIsolationMode = .fullyIsolated
    public let storageIsolationNote: String =
        "Passed via `--settings-file` so `settings.bml`, Metal driver selection, console saves, and firmware live inside your Lar Games storage location."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func settingsFileURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("settings.bml", isDirectory: false)
    }

    public func savesDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("Saves", isDirectory: true)
    }

    public func firmwareDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("Firmware", isDirectory: true)
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Application Support/ares", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("Saves", isDirectory: true))
            || FileManager.default.fileExists(atPath: base.appendingPathComponent("settings.bml").path)
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let bmlURL = settingsFileURL(for: settings.paths)
        let savesDir = savesDirectory(for: settings.paths)
        let fm = FileManager.default
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let markerApplicable = marker != nil && (
            context.source != .systemApplication
                || marker?.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue
        )
        let existingFiles = ConfigFileWriter.existingPaths(from: [bmlURL.path])
        let isConfigured = markerApplicable && existingFiles.contains(bmlURL.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "ares.settings",
                label: "Isolated Settings (`settings.bml`)",
                value: ConfigFileWriter.displayPath(bmlURL),
                category: .storage,
                detail: "Launched with `--settings-file` so all ares configuration stays inside your storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ares.graphics",
                label: "Video Driver",
                value: "Metal",
                category: .graphics,
                detail: "Sets `Video/Driver: Metal` for Apple Silicon hardware acceleration.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ares.saves",
                label: "Saves & Firmware Directories",
                value: ConfigFileWriter.displayPath(savesDir),
                category: .saves,
                detail: "Redirects `Paths/Saves` and `Paths/Firmware` into your managed storage folder and Save Vault.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ares.display",
                label: "Display Mode",
                value: settings.globalDisplayPolicy.title,
                category: .display,
                detail: "Passes `--fullscreen` when requested (or windowed handoff with Arrange Game Windows).",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: false
            ),
        ]

        return RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: dataDir,
            dataDirectoryExists: fm.fileExists(atPath: dataDir.path),
            configFilePaths: [bmlURL.path],
            existingConfigFilePaths: existingFiles,
            saveDirectoryPaths: [savesDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: ["--settings-file", ConfigFileWriter.displayPath(bmlURL)],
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
        let savesDir = savesDirectory(for: settings.paths)
        let firmwareDir = firmwareDirectory(for: settings.paths)

        for dir in [dataDir, savesDir, firmwareDir] {
            try ConfigFileWriter.ensureContainedDirectory(dir, inside: anchor)
        }

        let bmlURL = settingsFileURL(for: settings.paths)
        let existing = try ConfigFileWriter.readExistingTextIfPresent(at: bmlURL, inside: anchor)
        let savesWithSlash = savesDir.path.hasSuffix("/") ? savesDir.path : savesDir.path + "/"
        let firmwareWithSlash = firmwareDir.path.hasSuffix("/") ? firmwareDir.path : firmwareDir.path + "/"
        let merged = BMLConfigEditor.merge(
            existing: existing,
            sections: [
                ("Video", [("Driver", "Metal")]),
                ("Paths", [
                    ("Saves", savesWithSlash),
                    ("Firmware", firmwareWithSlash),
                ]),
            ]
        )
        try ConfigFileWriter.writeTextAtomically(merged, to: bmlURL, inside: anchor)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [bmlURL.path],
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
        let bmlURL = settingsFileURL(for: settings.paths)
        let savesDir = savesDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: ["--settings-file", bmlURL.path],
            environment: [:],
            saveRoots: [
                SavePathSpec(
                    rootID: "ares-saves",
                    path: savesDir.path,
                    isolation: .sharedDirectory,
                    note: "Isolated ares multi-system save folder."
                ),
            ]
        )
    }
}

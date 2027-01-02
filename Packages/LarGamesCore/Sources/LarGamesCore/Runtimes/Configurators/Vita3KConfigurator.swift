import Foundation

/// Modular configurator for Vita3K (`vita3k` — PlayStation Vita).
/// Passes `-c <StorageRoot>/EmulatorData/vita3k/config.yml` with `pref-path` directed into managed storage
/// so firmware, installed Vita apps, and `ux0` save data live in your storage location.
/// Marked `.configAndSavesIsolated` because upstream Vita3K still initializes minor logs/UI configs
/// under `~/Library/Application Support/Vita3K`.
public struct Vita3KConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "vita3k"
    public let displayName: String = "Vita3K"
    public let storageIsolation: RuntimeStorageIsolationMode = .configAndSavesIsolated
    public let storageIsolationNote: String =
        "Passed via `-c <config.yml>` with `pref-path` in your storage location so firmware, Vita titles, and saves stay isolated (Vita3K still writes minor logs in ~/Library/Application Support/Vita3K)."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func configURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("config.yml", isDirectory: false)
    }

    public func saveDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("ux0/user/00/savedata", isDirectory: true)
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Application Support/Vita3K/Vita3K", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("ux0/user/00/savedata", isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("ux0/app", isDirectory: true))
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let configFile = configURL(for: settings.paths)
        let saveDir = saveDirectory(for: settings.paths)
        let fm = FileManager.default
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let markerApplicable = marker != nil && (
            context.source != .systemApplication
                || marker?.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue
        )
        let existingFiles = ConfigFileWriter.existingPaths(from: [configFile.path])
        let isConfigured = markerApplicable && existingFiles.contains(configFile.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "vita3k.prefpath",
                label: "Isolated Vita Storage (`pref-path`)",
                value: ConfigFileWriter.displayPath(dataDir),
                category: .storage,
                detail: "Launched with `-c <config.yml>` and `pref-path` directed to your storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "vita3k.renderer",
                label: "Graphics Renderer",
                value: "Vulkan (MoltenVK)",
                category: .graphics,
                detail: "Sets `backend-renderer: Vulkan` for Apple Silicon via MoltenVK.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "vita3k.display",
                label: "Display Mode",
                value: settings.globalDisplayPolicy.title,
                category: .display,
                detail: "Applies `--fullscreen` when requested (or windowed handoff with Arrange Game Windows).",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "vita3k.saves",
                label: "PS Vita Save Data",
                value: ConfigFileWriter.displayPath(saveDir),
                category: .saves,
                detail: "Stored inside `ux0/user/00/savedata` under your Lar Games storage location.",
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
            configFilePaths: [configFile.path],
            existingConfigFilePaths: existingFiles,
            saveDirectoryPaths: [saveDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: ["-c", ConfigFileWriter.displayPath(configFile)],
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

        let configFile = configURL(for: settings.paths)
        let existing = try ConfigFileWriter.readExistingTextIfPresent(at: configFile, inside: anchor)
        let prefPathWithSlash = dataDir.path.hasSuffix("/") ? dataDir.path : dataDir.path + "/"
        let escapedPref = prefPathWithSlash.replacingOccurrences(of: "\"", with: "\\\"")
        let merged = YAMLKeyEditor.merge(
            existing: existing,
            updates: [
                ("pref-path", "\"\(escapedPref)\""),
                ("backend-renderer", "Vulkan"),
                ("log-level", "4"),
                ("show-welcome", "false"),
            ]
        )
        try ConfigFileWriter.writeTextAtomically(merged, to: configFile, inside: anchor)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [configFile.path],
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
        let configFile = configURL(for: settings.paths)
        let saveDir = saveDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: ["-c", configFile.path],
            environment: [:],
            saveRoots: [
                SavePathSpec(
                    rootID: "vita3k-saves",
                    path: saveDir.path,
                    isolation: .sharedDirectory,
                    note: "Isolated Vita3K PlayStation Vita save container."
                ),
            ]
        )
    }
}

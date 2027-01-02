import Foundation

/// Modular configurator for mGBA (`mgba` — GBA / GBC / GB).
/// Redirects `XDG_CONFIG_HOME` into `<StorageRoot>/EmulatorData/mgba/config` (`src/core/config.c`)
/// and configures `savegamePath` & `savestatePath` inside managed storage.
/// Marked `.configAndSavesIsolated` because Qt on macOS also stores minor window prefs in `~/Library/Preferences`.
public struct MGBAConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "mgba"
    public let displayName: String = "mGBA"
    public let storageIsolation: RuntimeStorageIsolationMode = .configAndSavesIsolated
    public let storageIsolationNote: String =
        "Launched with `XDG_CONFIG_HOME` pointed into your Lar Games storage location so `config.ini`, saves, and save states stay isolated (Qt still stores minor window prefs in ~/Library/Preferences)."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func configHome(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("config", isDirectory: true)
    }

    public func configINIURL(for paths: LarGamesPaths) -> URL {
        configHome(for: paths).appendingPathComponent("mgba/config.ini", isDirectory: false)
    }

    public func savesDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("saves", isDirectory: true)
    }

    public func statesDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("states", isDirectory: true)
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Preferences/mgba", isDirectory: true)
        let xdg = homeDirectory.appendingPathComponent(".config/mgba", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base) || ConfigFileWriter.directoryHasEntries(at: xdg)
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let iniURL = configINIURL(for: settings.paths)
        let savesDir = savesDirectory(for: settings.paths)
        let statesDir = statesDirectory(for: settings.paths)
        let fm = FileManager.default
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let markerApplicable = marker != nil && (
            context.source != .systemApplication
                || marker?.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue
        )
        let existingFiles = ConfigFileWriter.existingPaths(from: [iniURL.path])
        let isConfigured = markerApplicable && existingFiles.contains(iniURL.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "mgba.xdg",
                label: "Isolated Config (`XDG_CONFIG_HOME`)",
                value: ConfigFileWriter.displayPath(configHome(for: settings.paths)),
                category: .storage,
                detail: "Redirects mGBA's `config.ini` inside your storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "mgba.saves",
                label: "Saves & Save States",
                value: ConfigFileWriter.displayPath(savesDir),
                category: .saves,
                detail: "Sets `savegamePath` and `savestatePath` inside managed storage so Save Vault tracks them cleanly.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "mgba.sync",
                label: "Audio & Frame Pacing",
                value: "Audio Sync On · Updates Off",
                category: .experience,
                detail: "Enables smooth audio-driven frame pacing and disables background update prompts.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "mgba.display",
                label: "Display Mode",
                value: settings.globalDisplayPolicy.title,
                category: .display,
                detail: "Passes `-f` when fullscreen is requested (or windowed handoff with Arrange Game Windows).",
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
            configFilePaths: [iniURL.path],
            existingConfigFilePaths: existingFiles,
            saveDirectoryPaths: [savesDir.path, statesDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: [],
            launchEnvironmentPreview: [
                "XDG_CONFIG_HOME": ConfigFileWriter.displayPath(configHome(for: settings.paths)),
            ]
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
        let cfgHome = configHome(for: settings.paths)
        let mgbaCfgDir = cfgHome.appendingPathComponent("mgba", isDirectory: true)
        let savesDir = savesDirectory(for: settings.paths)
        let statesDir = statesDirectory(for: settings.paths)

        for dir in [dataDir, cfgHome, mgbaCfgDir, savesDir, statesDir] {
            try ConfigFileWriter.ensureContainedDirectory(dir, inside: anchor)
        }

        let iniURL = configINIURL(for: settings.paths)
        let existing = try ConfigFileWriter.readExistingTextIfPresent(at: iniURL, inside: anchor)
        let merged = INIFileEditor.merge(
            existing: existing,
            updates: [
                .init(section: "ports.qt", values: [
                    ("savegamePath", savesDir.path),
                    ("savestatePath", statesDir.path),
                    ("audioSync", "1"),
                    ("videoSync", "0"),
                    ("updateAutoCheck", "0"),
                ]),
            ],
            spacesAroundEquals: false
        )
        try ConfigFileWriter.writeTextAtomically(merged, to: iniURL, inside: anchor)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [iniURL.path],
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
        let cfgHome = configHome(for: settings.paths)
        let savesDir = savesDirectory(for: settings.paths)
        let statesDir = statesDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: [],
            environment: [
                "XDG_CONFIG_HOME": cfgHome.path,
            ],
            saveRoots: [
                SavePathSpec(rootID: "mgba-saves", path: savesDir.path, isolation: .sharedDirectory, note: "Isolated mGBA save folder."),
                SavePathSpec(rootID: "mgba-states", path: statesDir.path, isolation: .sharedDirectory, note: "Isolated mGBA save states folder."),
            ]
        )
    }
}

import Foundation

/// Modular configurator for RetroArch (`retroarch`).
/// Isolates `retroarch.cfg`, saves, states, BIOS/system files, screenshots, caches, and cores
/// inside `<StorageRoot>/EmulatorData/retroarch/` and `<StorageRoot>/Cores/`.
public struct RetroArchConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "retroarch"
    public let displayName: String = "RetroArch"
    public let storageIsolation: RuntimeStorageIsolationMode = .configAndSavesIsolated
    public let storageIsolationNote: String =
        "Managed config, battery saves, save states, BIOS/system files, caches, and libretro cores stay inside your Lar Games storage location."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func baseConfigURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("config/retroarch.cfg", isDirectory: false)
    }

    public func coreOptionsURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("config/retroarch-core-options.cfg", isDirectory: false)
    }

    public func savesDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("saves", isDirectory: true)
    }

    public func statesDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("states", isDirectory: true)
    }

    /// Single source of truth for RetroArch display policy keys shared by `RetroArchConfigurator`
    /// and `RetroArchConfigIsolator`.
    public static func displayConfigPairs(
        for policy: DisplayPolicy,
        screenMetrics: DisplayScreenMetrics
    ) -> [(key: String, value: String)] {
        switch policy {
        case .desktopWindow:
            return [
                ("video_fullscreen", "false"),
                ("video_windowed_fullscreen", "false"),
                ("video_window_show_decorations", "true"),
                ("video_window_custom_size_enable", "false"),
                ("video_window_save_positions", "false"),
            ]
        case .fullscreenWithMenuBar:
            let frame = screenMetrics.belowMenuBarFrame
            return [
                ("video_fullscreen", "false"),
                ("video_windowed_fullscreen", "false"),
                ("video_window_show_decorations", "false"),
                ("video_window_save_positions", "true"),
                ("video_window_custom_size_enable", "true"),
                ("video_window_auto_width_max", "\(frame.width)"),
                ("video_window_auto_height_max", "\(frame.height)"),
                ("video_windowed_position_x", "\(frame.x)"),
                ("video_windowed_position_y", "\(frame.y)"),
                ("video_windowed_position_width", "\(frame.width)"),
                ("video_windowed_position_height", "\(frame.height)"),
            ]
        case .couchFullscreen, .entireScreen:
            return [
                ("video_fullscreen", "true"),
                ("video_windowed_fullscreen", "true"),
                ("video_window_show_decorations", "false"),
                ("video_window_custom_size_enable", "false"),
                ("video_window_save_positions", "false"),
            ]
        }
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Application Support/RetroArch", isDirectory: true)
        if ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("saves", isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("states", isDirectory: true)) {
            return true
        }
        // Also inspect any user-redirected `savefile_directory` / `savestate_directory` in the standard
        // macOS `retroarch.cfg` so updates never abandon saves kept in a custom folder.
        let cfgURL = base.appendingPathComponent("config/retroarch.cfg", isDirectory: false)
        guard FileManager.default.fileExists(atPath: cfgURL.path) else { return false }
        let dummyROM = base.appendingPathComponent("dummy.rom", isDirectory: false)
        let effective = RetroArchConfigIsolator.resolveEffectiveSaveDirectories(
            userBaseConfigURL: cfgURL,
            userRetroArchRoot: base,
            romURL: dummyROM,
            homeDirectoryPath: homeDirectory.path
        )
        return ConfigFileWriter.directoryHasEntries(at: URL(fileURLWithPath: effective.savesDir, isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: URL(fileURLWithPath: effective.statesDir, isDirectory: true))
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let configURL = baseConfigURL(for: settings.paths)
        let savesDir = savesDirectory(for: settings.paths)
        let statesDir = statesDirectory(for: settings.paths)
        let coresDir = settings.paths.retroArchCoresDirectory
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
                id: "retroarch.graphics",
                label: "Graphics Driver",
                value: "Metal",
                category: .graphics,
                detail: "Uses Apple Silicon's native Metal renderer (`video_driver = \"metal\"`) instead of OpenGL.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "retroarch.cores",
                label: "Libretro Cores Folder",
                value: ConfigFileWriter.displayPath(coresDir),
                category: .storage,
                detail: "Stores downloaded arm64 libretro cores inside your storage location (`libretro_directory`).",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "retroarch.saves",
                label: "Saves & Save States",
                value: ConfigFileWriter.displayPath(savesDir),
                category: .saves,
                detail: "Redirects battery saves (`savefile_directory`) and save states (`savestate_directory`) into managed storage.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "retroarch.display",
                label: "Display Mode",
                value: displayDescription(requested: settings.globalDisplayPolicy, startPolicy: startPolicy, windowControl: settings.windowControlEnabled),
                category: .display,
                detail: "Synced to your global Display Mode and Arrange Game Windows settings on every launch.",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "retroarch.popups",
                label: "Startup & Updater Prompts",
                value: "Suppressed",
                category: .experience,
                detail: "Disables online updater banners, autoconfig popups, and firmware warnings (`config_save_on_exit = \"false\"`).",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "retroarch.cheevos",
                label: "RetroAchievements Handoff",
                value: settings.retroAchievementsHardcore ? "Ephemeral Token (Hardcore)" : "Ephemeral Token (Softcore)",
                category: .security,
                detail: "Injected only into a `0600` per-session config under `RunTmp/` and deleted on exit — never saved to `retroarch.cfg`.",
                influencedByAppSetting: "RetroAchievements Hardcore",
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
            configFilePaths: [configURL.path],
            existingConfigFilePaths: existingFiles,
            saveDirectoryPaths: [savesDir.path, statesDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: ["--config", "<ephemeral-session-cfg>", "-L", "<core_libretro.dylib>"],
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
        let configDir = dataDir.appendingPathComponent("config", isDirectory: true)
        let savesDir = savesDirectory(for: settings.paths)
        let statesDir = statesDirectory(for: settings.paths)
        let systemDir = dataDir.appendingPathComponent("system", isDirectory: true)
        let screenshotsDir = dataDir.appendingPathComponent("screenshots", isDirectory: true)
        let cacheDir = dataDir.appendingPathComponent("cache", isDirectory: true)
        let coresDir = settings.paths.retroArchCoresDirectory

        for dir in [dataDir, configDir, savesDir, statesDir, systemDir, screenshotsDir, cacheDir, coresDir] {
            try ConfigFileWriter.ensureContainedDirectory(dir, inside: anchor)
        }

        let configURL = baseConfigURL(for: settings.paths)
        let existing = try ConfigFileWriter.readExistingTextIfPresent(at: configURL, inside: anchor)
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)

        var managedPairs: [(key: String, value: String)] = [
            ("video_driver", "metal"),
            ("libretro_directory", coresDir.path),
            ("savefile_directory", savesDir.path),
            ("savestate_directory", statesDir.path),
            ("system_directory", systemDir.path),
            ("screenshot_directory", screenshotsDir.path),
            ("cache_directory", cacheDir.path),
            ("config_save_on_exit", "false"),
            ("menu_show_online_updater", "false"),
            ("notification_show_autoconfig", "false"),
            ("check_firmware_before_boot", "false"),
        ]
        managedPairs.append(contentsOf: Self.displayConfigPairs(for: startPolicy, screenMetrics: settings.screenMetrics))

        let merged = RetroArchKeyValueEditor.merge(existing: existing, managedPairs: managedPairs)
        try ConfigFileWriter.writeTextAtomically(merged, to: configURL, inside: anchor)

        let coreOptsURL = coreOptionsURL(for: settings.paths)
        if !FileManager.default.fileExists(atPath: coreOptsURL.path) {
            try ConfigFileWriter.writeTextAtomically("", to: coreOptsURL, inside: anchor)
        }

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
        let savesDir = savesDirectory(for: settings.paths)
        let statesDir = statesDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: [],
            environment: [:],
            saveRoots: [
                SavePathSpec(rootID: "retroarch-saves", path: savesDir.path, isolation: .sharedDirectory),
                SavePathSpec(rootID: "retroarch-states", path: statesDir.path, isolation: .sharedDirectory),
            ]
        )
    }

    private func displayDescription(
        requested: DisplayPolicy,
        startPolicy: DisplayPolicy,
        windowControl: Bool
    ) -> String {
        if windowControl && requested.startsFullscreen && startPolicy == .desktopWindow {
            return "\(requested.title) (windowed handoff)"
        }
        return requested.title
    }
}

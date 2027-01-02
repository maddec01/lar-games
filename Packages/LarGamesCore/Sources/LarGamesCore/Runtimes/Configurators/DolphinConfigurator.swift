import Foundation

/// Modular configurator for Dolphin (`dolphin` — GameCube & Wii).
/// Isolates all user config, memory cards (`GC/`), Wii NAND (`Wii/`), save states, and shader caches
/// inside `<StorageRoot>/EmulatorData/dolphin/` using Dolphin's native `-u <userDir>` CLI option.
public struct DolphinConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "dolphin"
    public let displayName: String = "Dolphin"
    public let storageIsolation: RuntimeStorageIsolationMode = .fullyIsolated
    public let storageIsolationNote: String =
        "Passed via `-u <dir>` so all Dolphin configs, GameCube memory cards, Wii saves, and shader caches stay inside your Lar Games storage location."

    public init() {}

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func dolphinINIURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("Config/Dolphin.ini", isDirectory: false)
    }

    public func gfxINIURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("Config/GFX.ini", isDirectory: false)
    }

    /// Single source of truth for Dolphin launch flags shared by `DolphinConfigurator` and `DolphinRunner`.
    /// Only forces `GFXBackend=Metal` and `-u <userDir>` when `isolatedUserDirectory != nil` so unmanaged
    /// user `/Applications/Dolphin.app` setups keep their own graphics backend and user data directory.
    public static func launchArguments(
        isolatedUserDirectory: URL?,
        startPolicy: DisplayPolicy,
        screenMetrics: DisplayScreenMetrics
    ) -> [String] {
        let fullscreenFlag = startPolicy.startsFullscreen ? "True" : "False"
        var args: [String] = []
        if let userDir = isolatedUserDirectory {
            args.append(contentsOf: ["-u", userDir.path])
        }
        args.append(contentsOf: [
            "-b",
            "-C", "Dolphin.Analytics.Enabled=False",
            "-C", "Dolphin.Analytics.PermissionAsked=True",
            "-C", "Dolphin.AutoUpdate.UpdateTrack=",
        ])
        if isolatedUserDirectory != nil {
            args.append(contentsOf: ["-C", "Dolphin.Core.GFXBackend=Metal"])
        }
        args.append(contentsOf: [
            "-C", "Dolphin.Display.Fullscreen=\(fullscreenFlag)",
            "-C", "Dolphin.Display.RenderToMain=False",
            "-C", "Dolphin.Display.RenderWindowAutoSize=False",
        ])
        switch startPolicy {
        case .desktopWindow:
            args.append(contentsOf: [
                "-C", "Dolphin.Display.RenderWindowWidth=1280",
                "-C", "Dolphin.Display.RenderWindowHeight=720",
            ])
        case .fullscreenWithMenuBar:
            let frame = screenMetrics.belowMenuBarFrame
            args.append(contentsOf: [
                "-C", "Dolphin.Display.RenderWindowXPos=\(frame.x)",
                "-C", "Dolphin.Display.RenderWindowYPos=\(frame.y)",
                "-C", "Dolphin.Display.RenderWindowWidth=\(frame.width)",
                "-C", "Dolphin.Display.RenderWindowHeight=\(frame.height)",
            ])
        case .couchFullscreen, .entireScreen:
            break
        }
        return args
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent("Library/Application Support/Dolphin", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("GC", isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("Wii/title", isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("StateSaves", isDirectory: true))
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let dataDir = dataDirectory(for: settings.paths)
        let dolphinINI = dolphinINIURL(for: settings.paths)
        let gfxINI = gfxINIURL(for: settings.paths)
        let gcDir = dataDir.appendingPathComponent("GC", isDirectory: true)
        let wiiDir = dataDir.appendingPathComponent("Wii/title", isDirectory: true)
        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)

        let fm = FileManager.default
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let markerApplicable = marker != nil && (
            context.source != .systemApplication
                || marker?.configuredRuntimeSource == RuntimeSource.systemApplication.rawValue
        )
        let existingFiles = ConfigFileWriter.existingPaths(from: [dolphinINI.path, gfxINI.path])
        let isConfigured = markerApplicable
            && existingFiles.contains(dolphinINI.path)
            && existingFiles.contains(gfxINI.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "dolphin.userdir",
                label: "Isolated User Directory",
                value: ConfigFileWriter.displayPath(dataDir),
                category: .storage,
                detail: "Launched with `-u` pointing to managed storage so Dolphin leaves zero files in `~/Library/Application Support/Dolphin`.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "dolphin.graphics",
                label: "Graphics Backend & Shaders",
                value: "Metal · Async Ubershaders",
                category: .graphics,
                detail: "Sets `GFXBackend = Metal` with dual-core execution and asynchronous ubershaders (`ShaderCompilationMode = 2`) for smooth Apple Silicon frame pacing.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "dolphin.display",
                label: "Display Mode",
                value: startPolicy.startsFullscreen ? "\(settings.globalDisplayPolicy.title) (Fullscreen)" : "\(settings.globalDisplayPolicy.title) (Detached Render Window)",
                category: .display,
                detail: "Uses `RenderToMain = False` and applies your Display Mode geometry (`RenderWindowAutoSize = False`).",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "dolphin.popups",
                label: "Analytics & Update Popups",
                value: "Suppressed",
                category: .experience,
                detail: "Disables first-run telemetry dialog (`Analytics.PermissionAsked = True`), auto-update checks, and stop confirmations.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "dolphin.saves",
                label: "GameCube & Wii Saves",
                value: "\(ConfigFileWriter.displayPath(gcDir)) · Wii/title",
                category: .saves,
                detail: "Memory cards and Wii title saves live inside the isolated user directory and are tracked by Save Vault.",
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
            configFilePaths: [dolphinINI.path, gfxINI.path],
            existingConfigFilePaths: existingFiles,
            saveDirectoryPaths: [gcDir.path, wiiDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: markerApplicable ? marker?.configuredAt : nil,
            launchArgumentsPreview: ["-u", ConfigFileWriter.displayPath(dataDir), "-b"],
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
        let configDir = dataDir.appendingPathComponent("Config", isDirectory: true)
        let gcDir = dataDir.appendingPathComponent("GC", isDirectory: true)
        let wiiTitleDir = dataDir.appendingPathComponent("Wii/title", isDirectory: true)
        let statesDir = dataDir.appendingPathComponent("StateSaves", isDirectory: true)
        let cacheDir = dataDir.appendingPathComponent("Cache", isDirectory: true)

        for dir in [dataDir, configDir, gcDir, wiiTitleDir, statesDir, cacheDir] {
            try ConfigFileWriter.ensureContainedDirectory(dir, inside: anchor)
        }

        let startPolicy = settings.globalDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
        let fullscreenStr = startPolicy.startsFullscreen ? "True" : "False"

        var displayValues: [(key: String, value: String)] = [
            ("Fullscreen", fullscreenStr),
            ("RenderToMain", "False"),
            ("RenderWindowAutoSize", "False"),
        ]
        if startPolicy == .desktopWindow {
            displayValues.append((key: "RenderWindowWidth", value: "1280"))
            displayValues.append((key: "RenderWindowHeight", value: "720"))
        } else if startPolicy == .fullscreenWithMenuBar {
            let frame = settings.screenMetrics.belowMenuBarFrame
            displayValues.append((key: "RenderWindowXPos", value: "\(frame.x)"))
            displayValues.append((key: "RenderWindowYPos", value: "\(frame.y)"))
            displayValues.append((key: "RenderWindowWidth", value: "\(frame.width)"))
            displayValues.append((key: "RenderWindowHeight", value: "\(frame.height)"))
        }

        let dolphinINI = dolphinINIURL(for: settings.paths)
        let existingDolphin = try ConfigFileWriter.readExistingTextIfPresent(at: dolphinINI, inside: anchor)
        let mergedDolphin = INIFileEditor.merge(
            existing: existingDolphin,
            updates: [
                .init(section: "Analytics", values: [
                    ("Enabled", "False"),
                    ("PermissionAsked", "True"),
                ]),
                .init(section: "AutoUpdate", values: [
                    ("UpdateTrack", ""),
                ]),
                .init(section: "Core", values: [
                    ("GFXBackend", "Metal"),
                    ("CPUThread", "True"),
                ]),
                .init(section: "Display", values: displayValues),
                .init(section: "Interface", values: [
                    ("ConfirmStop", "False"),
                ]),
            ]
        )
        try ConfigFileWriter.writeTextAtomically(mergedDolphin, to: dolphinINI, inside: anchor)

        let gfxINI = gfxINIURL(for: settings.paths)
        let existingGFX = try ConfigFileWriter.readExistingTextIfPresent(at: gfxINI, inside: anchor)
        let mergedGFX = INIFileEditor.merge(
            existing: existingGFX,
            updates: [
                .init(section: "Settings", values: [
                    ("ShaderCompilationMode", "2"),
                    ("WaitForShadersBeforeStarting", "True"),
                ]),
            ]
        )
        try ConfigFileWriter.writeTextAtomically(mergedGFX, to: gfxINI, inside: anchor)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [dolphinINI.path, gfxINI.path],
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
        let startPolicy = effectiveDisplayPolicy.startPolicy(windowControl: settings.windowControlEnabled)
        let args = Self.launchArguments(
            isolatedUserDirectory: dataDir,
            startPolicy: startPolicy,
            screenMetrics: settings.screenMetrics
        )
        return RuntimeLaunchConfiguration(
            arguments: args,
            environment: [:],
            saveRoots: [
                SavePathSpec(
                    rootID: "dolphin-gc",
                    path: dataDir.appendingPathComponent("GC", isDirectory: true).path,
                    isolation: .sharedDirectory,
                    note: "Shared Dolphin GameCube save container."
                ),
                SavePathSpec(
                    rootID: "dolphin-wii",
                    path: dataDir.appendingPathComponent("Wii/title", isDirectory: true).path,
                    isolation: .sharedDirectory,
                    note: "Shared Dolphin Wii save container."
                ),
            ]
        )
    }
}

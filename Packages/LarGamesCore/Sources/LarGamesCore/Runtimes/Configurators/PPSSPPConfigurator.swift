import Foundation

/// Modular configurator for PPSSPP (`ppsspp` — PlayStation Portable).
/// Isolates the entire PSP memory stick (`PSP/SYSTEM/ppsspp.ini`, `PSP/SAVEDATA/`, `PSP/PPSSPP_STATE/`)
/// inside `<StorageRoot>/EmulatorData/ppsspp/` using PPSSPP 2.0+'s native `--memstick=<dir>` flag.
public struct PPSSPPConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "ppsspp"
    public let displayName: String = "PPSSPP"
    public let storageIsolation: RuntimeStorageIsolationMode = .fullyIsolated
    public let storageIsolationNote: String =
        "Passed via `--memstick=<dir>` (PPSSPP 2.0+) so `ppsspp.ini`, PSP savedata, and save states stay strictly inside your Lar Games storage location."

    public init() {}

    /// `--memstick=<dir>` was introduced in PPSSPP 2.0; older 1.19.x builds reject unknown flags or ignore it.
    /// When `version` is `nil` or unparseable, fails conservatively (`false`) unless `allowUnknownDefault` is
    /// passed (used only for pre-install preview where Lar Games installs latest PPSSPP 2.0+).
    public static func supportsMemstickFlag(version: String?, allowUnknownDefault: Bool = false) -> Bool {
        guard let version else { return allowUnknownDefault }
        let trimmed = RuntimeUpdateService.normalizedVersionString(version)
        guard !trimmed.isEmpty, trimmed.first?.isNumber == true else { return allowUnknownDefault }
        return RuntimeUpdateService.compareVersions(trimmed, "2.0.0") != .orderedAscending
    }

    /// Reads the PPSSPP bundle version from `Info.plist` when the caller supplied only an app path.
    public static func resolvedVersion(from context: RuntimeInstallContext) -> String? {
        if let v = context.version, !v.isEmpty { return v }
        guard let appPath = context.path else { return nil }
        let plistURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return (plist["CFBundleShortVersionString"] as? String) ?? (plist["CFBundleVersion"] as? String)
    }

    public func hasExistingStandardMacOSData(homeDirectory: URL) -> Bool {
        let base = homeDirectory.appendingPathComponent(".config/ppsspp/PSP", isDirectory: true)
        return ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("SAVEDATA", isDirectory: true))
            || ConfigFileWriter.directoryHasEntries(at: base.appendingPathComponent("PPSSPP_STATE", isDirectory: true))
    }

    public func dataDirectory(for paths: LarGamesPaths) -> URL {
        paths.emulatorDataDirectory(for: runtimeID)
    }

    public func iniURL(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("PSP/SYSTEM/ppsspp.ini", isDirectory: false)
    }

    public func saveDataDirectory(for paths: LarGamesPaths) -> URL {
        dataDirectory(for: paths).appendingPathComponent("PSP/SAVEDATA", isDirectory: true)
    }

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let resolvedVer = Self.resolvedVersion(from: context)
        let isInstalled = context.path != nil
        let supportsIsolation = Self.supportsMemstickFlag(version: resolvedVer, allowUnknownDefault: !isInstalled)

        if !supportsIsolation {
            let legacySave = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/ppsspp/PSP/SAVEDATA", isDirectory: true)
            let versionLabel = resolvedVer ?? "unknown version"
            return RuntimeConfigurationReport(
                runtimeID: runtimeID,
                displayName: displayName,
                storageIsolation: .appManaged,
                storageIsolationNote: "Installed PPSSPP (\(versionLabel)) is older than 2.0 and does not support `--memstick`. Update to PPSSPP 2.0+ for full storage isolation; Lar Games still configures per-launch display mode via `--appendconfig`.",
                dataDirectory: nil,
                dataDirectoryExists: false,
                configFilePaths: [],
                existingConfigFilePaths: [],
                saveDirectoryPaths: [legacySave.path],
                settings: [
                    RuntimeConfigSetting(
                        id: "ppsspp.legacy.version",
                        label: "Memory Stick Isolation",
                        value: "Requires PPSSPP 2.0+ (found \(versionLabel))",
                        category: .storage,
                        detail: "PPSSPP 1.19.x stores configs and saves in `~/.config/ppsspp`. Update PPSSPP to enable isolated storage.",
                        influencedByAppSetting: nil,
                        isAppliedOnDisk: false
                    ),
                    RuntimeConfigSetting(
                        id: "ppsspp.display",
                        label: "Display Mode",
                        value: settings.globalDisplayPolicy.title,
                        category: .display,
                        detail: "Applied on launch via ephemeral `--appendconfig`.",
                        influencedByAppSetting: "Display Mode",
                        isAppliedOnDisk: false
                    ),
                    RuntimeConfigSetting(
                        id: "ppsspp.saves",
                        label: "PSP Save Data",
                        value: ConfigFileWriter.displayPath(legacySave),
                        category: .saves,
                        detail: "Standard macOS PPSSPP savedata folder, tracked by Save Vault.",
                        influencedByAppSetting: nil,
                        isAppliedOnDisk: false
                    ),
                ],
                isConfiguredOnDisk: false,
                needsReconfiguration: false,
                lastConfiguredAt: nil,
                launchArgumentsPreview: ["--appendconfig=<session-display.ini>"],
                launchEnvironmentPreview: settings.globalDisplayPolicy.sdlEnvironment
            )
        }

        let dataDir = dataDirectory(for: settings.paths)
        let configURL = iniURL(for: settings.paths)
        let saveDir = saveDataDirectory(for: settings.paths)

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
                id: "ppsspp.memstick",
                label: "Memory Stick & Config",
                value: ConfigFileWriter.displayPath(dataDir),
                category: .storage,
                detail: "Launched with `--memstick` on PPSSPP 2.0+ so configs, saves, and states stay inside your storage location.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ppsspp.graphics",
                label: "Graphics Backend",
                value: "Metal",
                category: .graphics,
                detail: "Configures native Metal rendering (`GraphicsBackend = METAL`) for Apple Silicon GPUs.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ppsspp.display",
                label: "Display Mode",
                value: settings.globalDisplayPolicy.title,
                category: .display,
                detail: "Applies window/fullscreen defaults in `ppsspp.ini` and per-launch `--appendconfig` (with `SDL_VIDEO_MAC_FULLSCREEN_SPACES=0` for Entire Screen).",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ppsspp.updates",
                label: "Update Checks",
                value: "Disabled",
                category: .experience,
                detail: "Sets `CheckForNewVersion = False` since Lar Games checks and installs PPSSPP updates directly.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "ppsspp.saves",
                label: "PSP Save Data",
                value: ConfigFileWriter.displayPath(saveDir),
                category: .saves,
                detail: "Disc-ID scoped save data stored in the isolated memory stick and backed up by Save Vault.",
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
            launchArgumentsPreview: ["--memstick=\(ConfigFileWriter.displayPath(dataDir))", "--appendconfig=<session-display.ini>"],
            launchEnvironmentPreview: settings.globalDisplayPolicy.sdlEnvironment
        )
    }

    @discardableResult
    public func applyConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) throws -> RuntimeConfigurationReport {
        let resolvedVer = Self.resolvedVersion(from: context)
        guard Self.supportsMemstickFlag(version: resolvedVer, allowUnknownDefault: context.path == nil) else {
            return describeConfiguration(settings: settings, context: context)
        }
        try ConfigFileWriter.ensureStorageAvailable(settings.paths)
        let anchor = settings.paths.dataRoot
        let dataDir = dataDirectory(for: settings.paths)
        let systemDir = dataDir.appendingPathComponent("PSP/SYSTEM", isDirectory: true)
        let saveDir = saveDataDirectory(for: settings.paths)
        let stateDir = dataDir.appendingPathComponent("PSP/PPSSPP_STATE", isDirectory: true)
        let cheatsDir = dataDir.appendingPathComponent("PSP/CHEATS", isDirectory: true)

        for dir in [dataDir, systemDir, saveDir, stateDir, cheatsDir] {
            try ConfigFileWriter.ensureContainedDirectory(dir, inside: anchor)
        }

        let configURL = iniURL(for: settings.paths)
        let existing = try ConfigFileWriter.readExistingTextIfPresent(at: configURL, inside: anchor)
        let isFullscreen = settings.globalDisplayPolicy.startsFullscreen

        let merged = INIFileEditor.merge(
            existing: existing,
            updates: [
                .init(section: "General", values: [
                    ("FirstRun", "False"),
                    ("CheckForNewVersion", "False"),
                ]),
                .init(section: "Graphics", values: [
                    ("GraphicsBackend", "METAL"),
                    ("FullScreen", isFullscreen ? "True" : "False"),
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
        let resolvedVer = Self.resolvedVersion(from: context)
        guard Self.supportsMemstickFlag(version: resolvedVer, allowUnknownDefault: context.path == nil) else {
            let legacySave = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/ppsspp/PSP/SAVEDATA", isDirectory: true)
            return RuntimeLaunchConfiguration(
                arguments: [],
                environment: effectiveDisplayPolicy.sdlEnvironment,
                saveRoots: [
                    SavePathSpec(
                        rootID: "ppsspp-savedata",
                        path: legacySave.path,
                        isolation: .sharedDirectory,
                        note: "Standard macOS PPSSPP SAVEDATA container."
                    ),
                ]
            )
        }
        let dataDir = dataDirectory(for: settings.paths)
        let saveDir = saveDataDirectory(for: settings.paths)
        return RuntimeLaunchConfiguration(
            arguments: ["--memstick=\(dataDir.path)"],
            environment: effectiveDisplayPolicy.sdlEnvironment,
            saveRoots: [
                SavePathSpec(
                    rootID: "ppsspp-savedata",
                    path: saveDir.path,
                    isolation: .sharedDirectory,
                    note: "Isolated PPSSPP SAVEDATA container."
                ),
            ]
        )
    }
}

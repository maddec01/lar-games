import Foundation

/// Modular configurator for the ARM64 Windows Proton/FEX runtime (`proton-arm64` / `windows-proton`).
/// Ensures isolated per-game Wine prefixes and managed Windows Steam game libraries live inside
/// `<StorageRoot>/Prefixes` and `<StorageRoot>/Library`, leaving zero footprint on the Mac when an
/// external drive or custom storage folder is selected.
public struct WindowsProtonConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "proton-arm64"
    public let displayName: String = "Windows Runtime"
    public let storageIsolation: RuntimeStorageIsolationMode = .fullyIsolated
    public let storageIsolationNote: String =
        "Per-game Windows prefixes (`Prefixes/`) and Lar-managed Windows Steam downloads (`Library/`) live inside your Lar Games storage location, with host-escaping user symlinks replaced automatically."

    public init() {}

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let prefixesDir = settings.paths.prefixesDirectory
        let libraryDir = settings.paths.managedLibraryDirectory
        let dataDir = settings.paths.emulatorDataDirectory(for: runtimeID)
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let isConfigured = marker != nil && FileManager.default.fileExists(atPath: prefixesDir.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "proton.prefixes",
                label: "Isolated Wine Prefixes",
                value: ConfigFileWriter.displayPath(prefixesDir),
                category: .storage,
                detail: "Each Windows game gets its own `0700` prefix; symlinks pointing to `~/Documents` or `~/Desktop` are replaced with prefix-local folders.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "proton.library",
                label: "Windows Game Downloads",
                value: ConfigFileWriter.displayPath(libraryDir),
                category: .storage,
                detail: "Windows Steam depots downloaded via DepotDownloader are stored under this folder.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "proton.sync",
                label: "Synchronization & Logging",
                value: "WINEMSYNC=1 · WINEDEBUG=-all",
                category: .graphics,
                detail: "Enables macOS Mach-based msync synchronization and silences Wine debug spam for lower CPU overhead.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "proton.display",
                label: "Window Management",
                value: settings.windowControlEnabled ? "\(settings.globalDisplayPolicy.title) (Arranged by Lar Games)" : "\(settings.globalDisplayPolicy.title) (In-Game)",
                category: .display,
                detail: "Honors your global Display Mode and Arrange Game Windows setting without modifying Steam's files.",
                influencedByAppSetting: "Display Mode",
                isAppliedOnDisk: false
            ),
            RuntimeConfigSetting(
                id: "proton.signing",
                label: "Signature & FEX Entitlements",
                value: "Team \(RuntimeManager.protiumExpectedTeamID) · Verified",
                category: .security,
                detail: "Verifies intact Apple Developer ID signatures and Apple FEX entitlements on `wine`, `wineserver`, and `lsteamclient.so` without ever re-signing.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ),
        ]

        return RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: prefixesDir,
            dataDirectoryExists: FileManager.default.fileExists(atPath: prefixesDir.path),
            configFilePaths: [],
            existingConfigFilePaths: [],
            saveDirectoryPaths: [prefixesDir.path],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: marker?.configuredAt,
            launchArgumentsPreview: ["<game.exe>"],
            launchEnvironmentPreview: [
                "WINEMSYNC": "1",
                "WINEDEBUG": "-all",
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
        let dataDir = settings.paths.emulatorDataDirectory(for: runtimeID)
        try ConfigFileWriter.ensureContainedDirectory(settings.paths.prefixesDirectory, inside: anchor)
        try ConfigFileWriter.ensureContainedDirectory(settings.paths.managedLibraryDirectory, inside: anchor)
        try ConfigFileWriter.ensureContainedDirectory(dataDir, inside: anchor)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [],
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
        RuntimeLaunchConfiguration(
            arguments: [],
            environment: [
                "WINEDEBUG": "-all",
                "WINEMSYNC": "1",
            ],
            saveRoots: []
        )
    }
}

/// Modular configurator for the managed arm64 Windows Steam Downloader (`depotdownloader-arm64`).
public struct DepotDownloaderConfigurator: RuntimeConfigurator, Sendable {
    public let runtimeID: String = "depotdownloader-arm64"
    public let displayName: String = "Windows Steam Downloader"
    public let storageIsolation: RuntimeStorageIsolationMode = .fullyIsolated
    public let storageIsolationNote: String =
        "Downloads Windows Steam game files into your Lar Games storage location while keeping .NET auth tokens isolated in a private local `0700` session directory."

    public init() {}

    public func describeConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) -> RuntimeConfigurationReport {
        let libraryDir = settings.paths.managedLibraryDirectory
        let sessionDir = settings.paths.steamSessionDirectory
        let dataDir = settings.paths.emulatorDataDirectory(for: runtimeID)
        let marker = RuntimeConfigurationMarker.read(in: dataDir)
        let isConfigured = marker != nil && FileManager.default.fileExists(atPath: libraryDir.path)
        let needsReconfig = isConfigured && marker?.settingsSignature != settings.configurationSignature

        let items: [RuntimeConfigSetting] = [
            RuntimeConfigSetting(
                id: "depot.downloads",
                label: "Game Install Folder",
                value: ConfigFileWriter.displayPath(libraryDir),
                category: .storage,
                detail: "Windows Steam game files are downloaded into `<Storage>/Library/Steam/<appId>/windows/` without touching macOS Steam.",
                influencedByAppSetting: "Storage Location",
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "depot.session",
                label: "Isolated Session HOME",
                value: ConfigFileWriter.displayPath(sessionDir),
                category: .security,
                detail: "Overrides child `HOME` to a local `0700` folder so .NET IsolatedStorage stays private on this Mac and never touches Steam's `config.vdf`.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: true
            ),
            RuntimeConfigSetting(
                id: "depot.auth",
                label: "Interactive QR Login",
                value: "-qr · -remember-password",
                category: .experience,
                detail: "Authenticates via QR code without ever passing credentials on the command line.",
                influencedByAppSetting: nil,
                isAppliedOnDisk: false
            ),
        ]

        return RuntimeConfigurationReport(
            runtimeID: runtimeID,
            displayName: displayName,
            storageIsolation: storageIsolation,
            storageIsolationNote: storageIsolationNote,
            dataDirectory: libraryDir,
            dataDirectoryExists: FileManager.default.fileExists(atPath: libraryDir.path),
            configFilePaths: [],
            existingConfigFilePaths: [],
            saveDirectoryPaths: [],
            settings: items,
            isConfiguredOnDisk: isConfigured,
            needsReconfiguration: needsReconfig,
            lastConfiguredAt: marker?.configuredAt,
            launchArgumentsPreview: ["-os", "windows", "-qr", "-remember-password"],
            launchEnvironmentPreview: ["HOME": ConfigFileWriter.displayPath(sessionDir)]
        )
    }

    @discardableResult
    public func applyConfiguration(
        settings: AppRuntimeSettings,
        context: RuntimeInstallContext
    ) throws -> RuntimeConfigurationReport {
        try ConfigFileWriter.ensureStorageAvailable(settings.paths)
        let anchor = settings.paths.dataRoot
        let dataDir = settings.paths.emulatorDataDirectory(for: runtimeID)
        try ConfigFileWriter.ensureContainedDirectory(settings.paths.managedLibraryDirectory, inside: anchor)
        try ConfigFileWriter.ensureContainedDirectory(dataDir, inside: anchor)

        let fm = FileManager.default
        try fm.createDirectory(at: settings.paths.steamSessionDirectory, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settings.paths.steamSessionDirectory.path)

        let marker = RuntimeConfigurationMarker(
            runtimeID: runtimeID,
            settingsSignature: settings.configurationSignature,
            configFiles: [],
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
        RuntimeLaunchConfiguration(
            arguments: [],
            environment: ["HOME": settings.paths.steamSessionDirectory.path],
            saveRoots: []
        )
    }
}

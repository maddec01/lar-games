import Foundation

/// Coordinates describing, applying, refreshing, and cleaning up modular runtime configurations.
///
/// Called automatically:
/// 1. Immediately after any runtime is installed, updated, or reinstalled (`RuntimeUpdateService`).
/// 2. Whenever app settings that influence runtime configs change (Storage Location, Display Mode,
///    Arrange Game Windows).
/// 3. On user request ("Apply Config" / "Reapply Config") from Runtimes & Updates.
public struct RuntimeConfigurationService: Sendable {
    public init() {}

    /// Pure description of a runtime's effective configuration under `settings` (no disk writes).
    public func describe(
        runtimeID: String,
        settings: AppRuntimeSettings,
        installedRuntimePath: String? = nil,
        installedVersion: String? = nil,
        installedSource: RuntimeSource? = nil
    ) -> RuntimeConfigurationReport? {
        guard let configurator = RuntimeRegistry.configurator(for: runtimeID) else {
            return nil
        }
        return configurator.describeConfiguration(
            settings: settings,
            context: RuntimeInstallContext(
                path: installedRuntimePath,
                version: installedVersion,
                source: installedSource
            )
        )
    }

    /// Describes configurations for every known runtime/emulator, keyed by UI key
    /// (`RunnerID.rawValue` and `"depotdownloader-arm64"`).
    public func describeAll(
        summaries: [DetectedRuntimeSummary],
        depotDownloaderStatus: RuntimeStatus,
        settings: AppRuntimeSettings
    ) -> [String: RuntimeConfigurationReport] {
        let statusByID = Dictionary(
            uniqueKeysWithValues: summaries.map { ($0.runnerID.rawValue, $0.status) }
        )

        var reports: [String: RuntimeConfigurationReport] = [:]
        for configurator in RuntimeRegistry.allConfigurators {
            let uiKey = RuntimeRegistry.uiKey(forManagedID: configurator.runtimeID)
            let status: RuntimeStatus? = (configurator.runtimeID == "depotdownloader-arm64")
                ? depotDownloaderStatus
                : statusByID[uiKey]
            let context: RuntimeInstallContext
            if case let .ready(version, path, source, _) = status {
                context = RuntimeInstallContext(path: path, version: version, source: source)
            } else {
                context = RuntimeInstallContext()
            }
            reports[uiKey] = configurator.describeConfiguration(
                settings: settings,
                context: context
            )
        }
        return reports
    }

    /// Applies on-disk configuration for a single runtime (typically right after install/update/reinstall).
    @discardableResult
    public func apply(
        runtimeID: String,
        settings: AppRuntimeSettings,
        installedRuntimePath: String? = nil,
        installedVersion: String? = nil,
        installedSource: RuntimeSource? = nil
    ) throws -> RuntimeConfigurationReport? {
        guard let configurator = RuntimeRegistry.configurator(for: runtimeID) else {
            return nil
        }
        return try configurator.applyConfiguration(
            settings: settings,
            context: RuntimeInstallContext(
                path: installedRuntimePath,
                version: installedVersion,
                source: installedSource
            )
        )
    }

    /// Checks whether `runtimeID`'s standard macOS user data directory already holds existing files.
    public func hasExistingStandardMacOSData(
        runtimeID: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        guard let configurator = RuntimeRegistry.configurator(for: runtimeID) else { return false }
        return configurator.hasExistingStandardMacOSData(homeDirectory: homeDirectory)
    }

    /// Re-applies configuration ONLY to runtimes whose active installation ALREADY has an applicable
    /// Lar-managed `.lar-configured.json` marker (so unmanaged `/Applications` setups and legacy
    /// pre-upgrade installs are never silently hijacked into empty folders). Any write failure is
    /// captured on the runtime's report (`lastError`) rather than silently swallowed.
    @discardableResult
    public func applyToConfiguredRuntimes(
        summaries: [DetectedRuntimeSummary],
        depotDownloaderStatus: RuntimeStatus,
        settings: AppRuntimeSettings
    ) -> [String: RuntimeConfigurationReport] {
        guard settings.paths.isStorageRootAvailable else {
            return describeAll(
                summaries: summaries,
                depotDownloaderStatus: depotDownloaderStatus,
                settings: settings
            )
        }

        var errorsByUIKey: [String: String] = [:]

        for summary in summaries {
            guard case let .ready(version, path, source, _) = summary.status else { continue }
            guard let managedID = summary.runnerID.managedRuntimeID else { continue }
            guard case .isolated = RuntimeIsolationPolicy.resolveIsolation(
                runtimeID: managedID,
                source: source,
                paths: settings.paths
            ) else { continue }
            do {
                _ = try apply(
                    runtimeID: managedID,
                    settings: settings,
                    installedRuntimePath: path,
                    installedVersion: version,
                    installedSource: source
                )
            } catch {
                errorsByUIKey[summary.runnerID.rawValue] = error.localizedDescription
            }
        }

        if case let .ready(depotVer, depotPath, depotSource, _) = depotDownloaderStatus,
           case .isolated = RuntimeIsolationPolicy.resolveIsolation(
               runtimeID: "depotdownloader-arm64",
               source: depotSource,
               paths: settings.paths
           ) {
            do {
                _ = try apply(
                    runtimeID: "depotdownloader-arm64",
                    settings: settings,
                    installedRuntimePath: depotPath,
                    installedVersion: depotVer,
                    installedSource: depotSource
                )
            } catch {
                errorsByUIKey["depotdownloader-arm64"] = error.localizedDescription
            }
        }

        var reports = describeAll(
            summaries: summaries,
            depotDownloaderStatus: depotDownloaderStatus,
            settings: settings
        )
        for (uiKey, errMsg) in errorsByUIKey {
            if let report = reports[uiKey] {
                reports[uiKey] = report.withError(errMsg)
            }
        }
        return reports
    }

    /// Cleanly removes Lar-managed data under `<StorageRoot>/EmulatorData/<runtimeID>`, refusing if any
    /// protected path (such as an explicitly configured Save Vault) overlaps the directory.
    public func removeManagedData(
        runtimeID: String,
        paths: LarGamesPaths,
        protectedPaths: [URL] = []
    ) throws {
        guard let configurator = RuntimeRegistry.configurator(for: runtimeID) else { return }
        try configurator.removeManagedData(paths: paths, protectedPaths: protectedPaths)
    }
}

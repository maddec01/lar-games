import Foundation
import Testing
@testable import LarGamesCore

@Suite("Unified App Storage & Modular Runtime Configuration")
struct RuntimeConfigurationTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lar-games-rtcfg-\(name)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private struct AlwaysPassVerifier: CodeSignVerifying {
        func verifyBinary(atPath path: String, expectedTeamID: String?, requiredEntitlements: [String]) async -> CodeSignCheckResult {
            CodeSignCheckResult(isValid: true, teamID: expectedTeamID, entitlements: Set(requiredEntitlements), detail: "OK")
        }
    }

    // MARK: 1. Unified App Storage Root, Usage Measurement & Artwork Cache Confinement/Migration

    @Test("LarGamesPaths routes portable data to storageRoot, ArtworkDiskCache blocks symlink escape & migrates custom overrides")
    func testUnifiedStoragePathsArtworkConfinementAndMigration() async throws {
        let root = try makeTempDir("paths")
        defer { try? FileManager.default.removeItem(at: root) }

        let localSupport = root.appendingPathComponent("LocalAppSupport", isDirectory: true)
        let externalSSD = root.appendingPathComponent("ExternalSSD/LarGames", isDirectory: true)
        let secondSSD = root.appendingPathComponent("SecondSSD/LarGames", isDirectory: true)
        let outsideVictim = root.appendingPathComponent("OutsideVictim", isDirectory: true)
        try FileManager.default.createDirectory(at: externalSSD, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondSSD, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideVictim, withIntermediateDirectories: true)

        let paths = LarGamesPaths(applicationSupportRoot: localSupport, storageRoot: externalSSD)
        #expect(paths.isUsingCustomStorageRoot)
        #expect(paths.dataRoot == externalSSD)
        #expect(paths.runtimesDirectory == externalSSD.appendingPathComponent("Runtimes", isDirectory: true))
        #expect(paths.retroArchCoresDirectory == externalSSD.appendingPathComponent("Cores", isDirectory: true))
        #expect(paths.emulatorDataDirectory(for: "dolphin") == externalSSD.appendingPathComponent("EmulatorData/dolphin", isDirectory: true))
        #expect(paths.defaultSaveVaultDirectory == externalSSD.appendingPathComponent("SaveVault", isDirectory: true))
        #expect(paths.prefixesDirectory == externalSSD.appendingPathComponent("Prefixes", isDirectory: true))
        #expect(paths.managedLibraryDirectory == externalSSD.appendingPathComponent("Library", isDirectory: true))
        #expect(paths.artworkCacheDirectory == externalSSD.appendingPathComponent("ArtworkCache", isDirectory: true))

        // Machine-local state stays strictly under applicationSupportRoot
        #expect(paths.databaseURL == localSupport.appendingPathComponent("library.sqlite", isDirectory: false))
        #expect(paths.restoreRecoveryDirectory == localSupport.appendingPathComponent("RestoreRecovery", isDirectory: true))
        #expect(paths.ephemeralRunDirectory == localSupport.appendingPathComponent("RunTmp", isDirectory: true))
        #expect(paths.steamSessionDirectory == localSupport.appendingPathComponent("SteamSession", isDirectory: true))

        // StorageLocationUsage counts files inside `.app` packages
        let appBinary = paths.runtimesDirectory.appendingPathComponent("dolphin/2609/Dolphin.app/Contents/MacOS/Dolphin")
        try FileManager.default.createDirectory(at: appBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0xAB, count: 4096).write(to: appBinary)
        let usage = StorageLocationUsage.measure(paths: paths)
        #expect(usage.categories.first { $0.id == "runtimes" }?.bytes == 4096)

        // ArtworkDiskCache rejects symlinked ArtworkCache pointing outside storageRoot (sentinel survives!)
        let sentinel = outsideVictim.appendingPathComponent("do-not-delete.txt")
        try Data("SAFE".utf8).write(to: sentinel)
        try FileManager.default.createSymbolicLink(at: paths.artworkCacheDirectory, withDestinationURL: outsideVictim)
        let tamperedCache = ArtworkDiskCache(rootDirectory: paths.artworkCacheDirectory, storageAnchorRoot: paths.dataRoot)
        await #expect(throws: ArtworkDiskCacheError.self) {
            try await tamperedCache.clearCache(includeUserOverrides: true)
        }
        #expect(FileManager.default.fileExists(atPath: sentinel.path))

        // Real custom artwork override migrates cleanly across storage roots
        try FileManager.default.removeItem(at: paths.artworkCacheDirectory)
        let customCover = paths.artworkCacheDirectory.appendingPathComponent("custom/cover/abc123.png")
        try FileManager.default.createDirectory(at: customCover.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("PNG-BYTES".utf8).write(to: customCover)

        let secondPaths = paths.withStorageRoot(secondSSD)
        let copied = try ArtworkDiskCache.migrateCustomOverrides(
            from: paths.artworkCacheDirectory,
            to: secondPaths.artworkCacheDirectory,
            oldAnchor: paths.dataRoot,
            newAnchor: secondPaths.dataRoot
        )
        #expect(copied == 1)
        let migratedCover = secondPaths.artworkCacheDirectory.appendingPathComponent("custom/cover/abc123.png")
        #expect(try String(contentsOf: migratedCover, encoding: .utf8) == "PNG-BYTES")
    }

    // MARK: 2. Config Mergers, Honest macOS Isolation Tiers & App Setting Reactivity

    @Test("Configurators preserve user keys, deduplicate INI keys, respect Ryubing schema, and classify RPCS3/Flycast honestly")
    func testConfigMergersHonestTiersAndReactivity() throws {
        let root = try makeTempDir("configurators")
        defer { try? FileManager.default.removeItem(at: root) }

        let localSupport = root.appendingPathComponent("Local", isDirectory: true)
        let storageRoot = root.appendingPathComponent("MySSD/LarGames", isDirectory: true)
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        let paths = LarGamesPaths(applicationSupportRoot: localSupport, storageRoot: storageRoot)

        // Every suggested emulator + PC tooling has a configurator; RPCS3 & Flycast are honestly .appManaged on macOS
        for suggestion in EmulatorSuggestionCatalog.allSuggestions {
            let cfg = try #require(RuntimeRegistry.configurator(for: suggestion.runnerID))
            let report = cfg.describeConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)
            #expect(!report.settings.isEmpty)
        }
        #expect(RuntimeRegistry.configurator(for: .rpcs3)?.storageIsolation == .appManaged)
        #expect(RuntimeRegistry.configurator(for: .flycast)?.storageIsolation == .appManaged)
        #expect(RuntimeRegistry.configurator(for: .vita3k)?.storageIsolation == .configAndSavesIsolated)
        #expect(RuntimeRegistry.configurator(for: .mgba)?.storageIsolation == .configAndSavesIsolated)

        // INIFileEditor deduplicates duplicate managed keys while preserving unrelated user keys
        let dupINI = """
        [Display]
        Fullscreen = True
        UserCustom = keep
        Fullscreen = True
        """
        let mergedINI = INIFileEditor.merge(
            existing: dupINI,
            updates: [.init(section: "Display", values: [("Fullscreen", "False")])]
        )
        #expect(mergedINI.components(separatedBy: "Fullscreen = False").count == 2)
        #expect(!mergedINI.contains("Fullscreen = True"))
        #expect(mergedINI.contains("UserCustom = keep"))

        // Toggling retroAchievementsHardcore does NOT invalidate non-RA emulator disk signatures
        let baseSettings = AppRuntimeSettings(paths: paths, globalDisplayPolicy: .desktopWindow, windowControlEnabled: false, retroAchievementsHardcore: false)
        let raToggledSettings = AppRuntimeSettings(paths: paths, globalDisplayPolicy: .desktopWindow, windowControlEnabled: false, retroAchievementsHardcore: true)
        #expect(baseSettings.configurationSignature == raToggledSettings.configurationSignature)

        // Dolphin: preserves user section across display mode updates
        let dolphinCfg = DolphinConfigurator()
        _ = try dolphinCfg.applyConfiguration(settings: baseSettings, installedRuntimePath: nil)
        let dURL = dolphinCfg.dolphinINIURL(for: paths)
        try Data(((try String(contentsOf: dURL, encoding: .utf8)) + "\n[UserPad]\nBtn = X\n").utf8).write(to: dURL)
        let fsSettings = AppRuntimeSettings(paths: paths, globalDisplayPolicy: .couchFullscreen, windowControlEnabled: false)
        #expect(dolphinCfg.describeConfiguration(settings: fsSettings, installedRuntimePath: nil).needsReconfiguration)
        _ = try dolphinCfg.applyConfiguration(settings: fsSettings, installedRuntimePath: nil)
        let dAfter = try String(contentsOf: dURL, encoding: .utf8)
        #expect(dAfter.contains("Fullscreen = True"))
        #expect(dAfter.contains("Btn = X"))

        // Ryubing: does NOT synthesize partial schema-less Config.json; only patches existing valid schema (`version >= 1`)
        let ryuCfg = RyubingConfigurator()
        _ = try ryuCfg.applyConfiguration(settings: baseSettings, installedRuntimePath: nil)
        #expect(!FileManager.default.fileExists(atPath: ryuCfg.configJSONURL(for: paths).path))
        let seededValid = try JSONSerialization.data(withJSONObject: ["version": 56, "custom_key": "keep"], options: [.prettyPrinted])
        try seededValid.write(to: ryuCfg.configJSONURL(for: paths))
        _ = try ryuCfg.applyConfiguration(settings: fsSettings, installedRuntimePath: nil)
        let patchedRyu = try JSONSerialization.jsonObject(with: Data(contentsOf: ryuCfg.configJSONURL(for: paths))) as? [String: Any]
        #expect(patchedRyu?["version"] as? Int == 56)
        #expect(patchedRyu?["custom_key"] as? String == "keep")
        #expect(patchedRyu?["start_fullscreen"] as? Bool == true)

        // xemu: sets [general.updates] check = false, does not clobber user skip_boot_anim, scopes save root to eeprom.bin
        let xemuCfg = XemuConfigurator()
        let xemuURL = xemuCfg.tomlURL(for: paths)
        try FileManager.default.createDirectory(at: xemuURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[general]\nskip_boot_anim = true\n".utf8).write(to: xemuURL)
        _ = try xemuCfg.applyConfiguration(settings: fsSettings, installedRuntimePath: nil)
        let xemuText = try String(contentsOf: xemuURL, encoding: .utf8)
        #expect(xemuText.contains("skip_boot_anim = true"))
        #expect(xemuText.contains("[general.updates]"))
        #expect(xemuText.contains("check = false"))
        let xemuLaunch = xemuCfg.launchConfiguration(settings: fsSettings, effectiveDisplayPolicy: .couchFullscreen, installedRuntimePath: nil)
        #expect(xemuLaunch.saveRoots.first?.globPatterns == ["eeprom.bin"])

        // ares: writes both Saves and Firmware paths while preserving existing keys
        let aresCfg = AresConfigurator()
        _ = try aresCfg.applyConfiguration(settings: fsSettings, installedRuntimePath: nil)
        let aresText = try String(contentsOf: aresCfg.settingsFileURL(for: paths), encoding: .utf8)
        #expect(aresText.contains("Driver: Metal"))
        #expect(aresText.contains("Saves:"))
        #expect(aresText.contains("Firmware:"))

        // PPSSPP 1.19.x vs 2.0+ `--memstick` version gating
        #expect(!PPSSPPConfigurator.supportsMemstickFlag(version: "1.19.3"))
        #expect(PPSSPPConfigurator.supportsMemstickFlag(version: "2.0.0"))
        #expect(PPSSPPConfigurator.supportsMemstickFlag(version: "2.0.2"))
    }

    // MARK: 3. Security: Symlink Escape Rejection, Protected Vault Overlap & Clean Uninstall

    @Test("ConfigFileWriter & uninstall reject symlink escapes and overlapping Save Vaults while clean uninstall removes all runtime data")
    func testSymlinkConfinementProtectedVaultAndCleanUninstall() async throws {
        let root = try makeTempDir("security")
        defer { try? FileManager.default.removeItem(at: root) }

        let localSupport = root.appendingPathComponent("Local", isDirectory: true)
        let storageRoot = root.appendingPathComponent("SSD/LarGames", isDirectory: true)
        let outsideDir = root.appendingPathComponent("OutsideVictim", isDirectory: true)
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let paths = LarGamesPaths(applicationSupportRoot: localSupport, storageRoot: storageRoot)

        // Symlinked EmulatorData escaping storageRoot rejected on write
        try FileManager.default.createSymbolicLink(at: paths.emulatorDataRootDirectory, withDestinationURL: outsideDir)
        #expect(throws: RuntimeConfigurationError.self) {
            try DolphinConfigurator().applyConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)
        }
        #expect((try FileManager.default.contentsOfDirectory(atPath: outsideDir.path)).isEmpty)

        // DepotDownloader rejects symlinked Library directory escaping storageRoot
        try FileManager.default.createSymbolicLink(at: paths.managedLibraryDirectory, withDestinationURL: outsideDir)
        let depot = DepotDownloaderInstaller(depotDownloaderPath: "/usr/bin/true", paths: paths)
        #expect(throws: RunnerError.self) {
            _ = try depot.prepareProcessSpec(appID: 440, buildVariant: .windows)
        }
        try FileManager.default.removeItem(at: paths.managedLibraryDirectory)
        try FileManager.default.removeItem(at: paths.emulatorDataRootDirectory)

        // Install managed Dolphin, apply config, and place a protected Vault inside EmulatorData/dolphin
        let rtManager = RuntimeManager(paths: paths)
        let verDir = paths.runtimesDirectory.appendingPathComponent("dolphin/2609", isDirectory: true)
        let bin = verDir.appendingPathComponent("Dolphin.app/Contents/MacOS/Dolphin")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: bin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        try FileManager.default.createSymbolicLink(
            atPath: paths.runtimesDirectory.appendingPathComponent("dolphin/current").path,
            withDestinationPath: "2609"
        )
        _ = try DolphinConfigurator().applyConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)

        // 1. Both Runtimes/dolphin/Vault AND EmulatorData/dolphin/Vault MUST be preflighted before deleting ANYTHING!
        let runtimeVault = paths.runtimesDirectory.appendingPathComponent("dolphin/Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: runtimeVault, withIntermediateDirectories: true)
        let rtBlob = runtimeVault.appendingPathComponent("rt-blob.dat")
        try Data("RT_SAVED".utf8).write(to: rtBlob)
        await #expect(throws: RuntimeConfigurationError.self) {
            try await rtManager.uninstallManagedRuntime(runtimeID: "dolphin", removeManagedData: false, protectedPaths: [runtimeVault])
        }
        #expect(FileManager.default.fileExists(atPath: rtBlob.path))
        #expect(FileManager.default.fileExists(atPath: bin.path))
        try FileManager.default.removeItem(at: runtimeVault)

        let nestedVault = paths.emulatorDataDirectory(for: "dolphin").appendingPathComponent("Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedVault, withIntermediateDirectories: true)
        let blobFile = nestedVault.appendingPathComponent("blob.dat")
        try Data("SAVED".utf8).write(to: blobFile)

        // Uninstall with removeManagedData: true MUST refuse BEFORE deleting Runtimes/dolphin!
        await #expect(throws: RuntimeConfigurationError.self) {
            try await rtManager.uninstallManagedRuntime(runtimeID: "dolphin", removeManagedData: true, protectedPaths: [nestedVault])
        }
        #expect(FileManager.default.fileExists(atPath: blobFile.path))
        #expect(FileManager.default.fileExists(atPath: bin.path))

        // Without overlapping vault, pin blocks uninstall; after unpin, both Runtimes/dolphin & EmulatorData/dolphin are removed
        try FileManager.default.removeItem(at: nestedVault)
        await rtManager.pinRuntimePath(verDir.appendingPathComponent("Dolphin.app").path, sessionID: "s1")
        await #expect(throws: RuntimeManagerError.self) {
            try await rtManager.uninstallManagedRuntime(runtimeID: "dolphin", removeManagedData: true)
        }
        await rtManager.unpinRuntimePath(verDir.appendingPathComponent("Dolphin.app").path, sessionID: "s1")
        try await rtManager.uninstallManagedRuntime(runtimeID: "dolphin", removeManagedData: true)
        #expect(!FileManager.default.fileExists(atPath: paths.runtimesDirectory.appendingPathComponent("dolphin").path))
        #expect(!FileManager.default.fileExists(atPath: paths.emulatorDataDirectory(for: "dolphin").path))

        // Non-UTF-8 existing Dolphin.ini is preserved and throws configReadFailed instead of overwriting
        _ = try DolphinConfigurator().applyConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)
        let dINI = DolphinConfigurator().dolphinINIURL(for: paths)
        let badBytes = Data([0xFF, 0xFE, 0x00, 0x80])
        try badBytes.write(to: dINI)
        #expect(throws: RuntimeConfigurationError.self) {
            try DolphinConfigurator().applyConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)
        }
        #expect((try Data(contentsOf: dINI)) == badBytes)

        // Legacy local Windows prefix is preserved on upgrade to custom storage root
        let legacyPrefix = localSupport.appendingPathComponent("Prefixes/game-legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyPrefix, withIntermediateDirectories: true)
        let resolvedLegacy = paths.effectiveDefaultPrefixDirectory(forGameID: "game-legacy")
        #expect(resolvedLegacy.url.standardizedFileURL == legacyPrefix.standardizedFileURL)
        #expect(resolvedLegacy.anchorRoot.standardizedFileURL == localSupport.standardizedFileURL)
        let resolvedFresh = paths.effectiveDefaultPrefixDirectory(forGameID: "game-new")
        #expect(resolvedFresh.url.standardizedFileURL == paths.prefixesDirectory.appendingPathComponent("game-new", isDirectory: true).standardizedFileURL)
    }

    // MARK: 4. Runners: Isolation Opt-In, Unmanaged /Applications Respect, Symlink Fail-Closed & SavePathResolver

    @Test("Runners isolate configured runtimes, never hijack unmanaged /Applications apps, fail closed on symlinked data, and SavePathResolver honors preferred emulator")
    func testRunnerIsolationUnmanagedAppsAndSaveResolver() async throws {
        let root = try makeTempDir("runner-isolation")
        defer { try? FileManager.default.removeItem(at: root) }

        let localSupport = root.appendingPathComponent("Local", isDirectory: true)
        let storageRoot = root.appendingPathComponent("SSD/LarGames", isDirectory: true)
        let fakeAppsDir = root.appendingPathComponent("Applications", isDirectory: true)
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppsDir, withIntermediateDirectories: true)
        let paths = LarGamesPaths(applicationSupportRoot: localSupport, storageRoot: storageRoot)

        let rtManager = RuntimeManager(
            paths: paths,
            codeSignVerifier: AlwaysPassVerifier(),
            applicationsDirectory: fakeAppsDir
        )

        func makeAppBundle(at dir: URL, appName: String, execName: String, version: String = "2.0.2") throws -> URL {
            let appURL = dir.appendingPathComponent("\(appName).app", isDirectory: true)
            let binURL = appURL.appendingPathComponent("Contents/MacOS/\(execName)")
            try FileManager.default.createDirectory(at: binURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: binURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
            let plist: [String: Any] = ["CFBundleExecutable": execName, "CFBundleShortVersionString": version]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: appURL.appendingPathComponent("Contents/Info.plist"))
            return appURL
        }

        let romFile = root.appendingPathComponent("game.gba")
        try Data("ROM".utf8).write(to: romFile)

        // 1. Unmanaged /Applications/Dolphin.app with custom storageRoot MUST NOT be hijacked into empty EmulatorData/dolphin
        //    and MUST NOT force GFXBackend=Metal!
        _ = try makeAppBundle(at: fakeAppsDir, appName: "Dolphin", execName: "Dolphin")
        let gcGame = GameRecord(canonicalKey: "rom:gc:1", title: "Melee", source: .rom, platformSystem: .gameCube)
        let gcInst = GameInstallation(gameID: gcGame.id, buildVariant: .rom, installOwner: .user, installPath: romFile.path)
        let dolphinRunner = DolphinRunner(runtimeManager: rtManager, paths: paths)
        let unmanagedPlan = try await dolphinRunner.prepareLaunch(
            game: gcGame, installation: gcInst, displayPolicy: .desktopWindow, profile: nil, override: nil, credentialHandoff: nil
        )
        if case let .spawnProcess(_, args, _, _) = unmanagedPlan.action {
            #expect(!args.contains("-u"))
            #expect(!args.contains("Dolphin.Core.GFXBackend=Metal"))
        } else {
            Issue.record("Expected spawnProcess for unmanaged Dolphin")
        }

        // 1b. Even if an orphaned `.managed` marker exists in EmulatorData/dolphin (e.g. after runtime-only uninstall),
        // unmanaged `/Applications/Dolphin.app` MUST NOT inherit it!
        _ = try DolphinConfigurator().applyConfiguration(
            settings: AppRuntimeSettings(paths: paths),
            context: RuntimeInstallContext(source: .managed)
        )
        let stillUnmanagedPlan = try await dolphinRunner.prepareLaunch(
            game: gcGame, installation: gcInst, displayPolicy: .desktopWindow, profile: nil, override: nil, credentialHandoff: nil
        )
        if case let .spawnProcess(_, args, _, _) = stillUnmanagedPlan.action {
            #expect(!args.contains("-u"))
        } else {
            Issue.record("Expected spawnProcess for unmanaged Dolphin with orphaned managed marker")
        }

        // 2. Once explicitly configured for `.systemApplication`, DolphinRunner isolates with `-u` and Metal
        _ = try DolphinConfigurator().applyConfiguration(
            settings: AppRuntimeSettings(paths: paths),
            context: RuntimeInstallContext(source: .systemApplication)
        )
        let configuredPlan = try await dolphinRunner.prepareLaunch(
            game: gcGame, installation: gcInst, displayPolicy: .desktopWindow, profile: nil, override: nil, credentialHandoff: nil
        )
        if case let .spawnProcess(_, args, _, _) = configuredPlan.action {
            #expect(args.contains("-u"))
            #expect(args.contains(paths.emulatorDataDirectory(for: "dolphin").path))
            #expect(args.contains("Dolphin.Core.GFXBackend=Metal"))
        } else {
            Issue.record("Expected spawnProcess for configured Dolphin")
        }

        // 2b. PPSSPP 1.19.3 reports `.appManaged` and omits `--memstick` consistently in report & launch config
        let ppsspp119 = PPSSPPConfigurator().describeConfiguration(
            settings: AppRuntimeSettings(paths: paths),
            context: RuntimeInstallContext(path: "/Applications/PPSSPP.app", version: "1.19.3", source: .systemApplication)
        )
        #expect(ppsspp119.storageIsolation == .appManaged)
        #expect(!ppsspp119.launchArgumentsPreview.contains { $0.hasPrefix("--memstick") })
        let ppsspp119Launch = PPSSPPConfigurator().launchConfiguration(
            settings: AppRuntimeSettings(paths: paths),
            effectiveDisplayPolicy: .desktopWindow,
            context: RuntimeInstallContext(path: "/Applications/PPSSPP.app", version: "1.19.3", source: .systemApplication)
        )
        #expect(!ppsspp119Launch.arguments.contains { $0.hasPrefix("--memstick") })

        // 3. Configured RetroArchRunner isolates saves/states/cores strictly under storageRoot
        let raVerDir = paths.runtimesDirectory.appendingPathComponent("retroarch/1.22", isDirectory: true)
        _ = try makeAppBundle(at: raVerDir, appName: "RetroArch", execName: "RetroArch", version: "1.22")
        try FileManager.default.createSymbolicLink(
            atPath: paths.runtimesDirectory.appendingPathComponent("retroarch/current").path,
            withDestinationPath: "1.22"
        )
        _ = try RetroArchConfigurator().applyConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)
        let coreFile = paths.retroArchCoresDirectory.appendingPathComponent("mgba_libretro.dylib")
        try Data("CORE".utf8).write(to: coreFile)

        let gbaGame = GameRecord(canonicalKey: "rom:gba:1", title: "Minish Cap", source: .rom, platformSystem: .gameBoyAdvance)
        let gbaInst = GameInstallation(gameID: gbaGame.id, buildVariant: .rom, installOwner: .user, installPath: romFile.path)
        let raRunner = RetroArchRunner(runtimeManager: rtManager, paths: paths)
        let raPlan = try await raRunner.prepareLaunch(
            game: gbaGame, installation: gbaInst, displayPolicy: .desktopWindow, profile: nil, override: nil, credentialHandoff: nil
        )
        #expect(raPlan.protectedSaveRoots.contains(RetroArchConfigurator().savesDirectory(for: paths).path))
        if let ephem = raPlan.ephemeralSessionDirectory {
            let sessionCfg = try String(contentsOf: ephem.appendingPathComponent("retroarch.cfg"), encoding: .utf8)
            #expect(sessionCfg.contains("video_driver = \"metal\""))
            #expect(sessionCfg.contains("libretro_directory = \"\(paths.retroArchCoresDirectory.path)\""))
        } else {
            Issue.record("Expected ephemeralSessionDirectory for RetroArch")
        }

        // 4. SavePathResolver honors preferredSystemRunnerID (mGBA vs RetroArch)
        _ = try MGBAConfigurator().applyConfiguration(settings: AppRuntimeSettings(paths: paths), installedRuntimePath: nil)
        let registry = RunnerRegistry(runtimeManager: rtManager, paths: paths)
        let resolver = SavePathResolver(runnerRegistry: registry, manifestStore: .bundled(), paths: paths)
        let mgbaPlan = await resolver.resolve(for: gbaGame, installation: gbaInst, override: nil, preferredSystemRunnerID: .mgba)
        #expect(mgbaPlan.specs.contains { $0.path == MGBAConfigurator().savesDirectory(for: paths).path })
        let raSavePlan = await resolver.resolve(for: gbaGame, installation: gbaInst, override: nil, preferredSystemRunnerID: .retroArch)
        #expect(raSavePlan.specs.contains { $0.path == RetroArchConfigurator().savesDirectory(for: paths).path })

        // 5. Nested symlink escape (`EmulatorData/dolphin/GC -> Outside`) fails closed in BOTH DolphinRunner & SavePathResolver!
        let outsideEscape = root.appendingPathComponent("EscapeTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideEscape, withIntermediateDirectories: true)
        let dolphinDataDir = paths.emulatorDataDirectory(for: "dolphin")
        let dolphinGCDir = dolphinDataDir.appendingPathComponent("GC", isDirectory: true)
        try FileManager.default.removeItem(at: dolphinGCDir)
        try FileManager.default.createSymbolicLink(at: dolphinGCDir, withDestinationURL: outsideEscape)
        await #expect(throws: RunnerError.self) {
            _ = try await dolphinRunner.prepareLaunch(
                game: gcGame, installation: gcInst, displayPolicy: .desktopWindow, profile: nil, override: nil, credentialHandoff: nil
            )
        }
        let escapedSavePlan = await resolver.resolve(for: gcGame, installation: gcInst, override: nil, preferredSystemRunnerID: .dolphin)
        #expect(!escapedSavePlan.specs.contains { $0.expectedResolvedPath?.contains("EscapeTarget") == true })

        // 6. Disconnected custom storage root fails closed instead of silently falling back to personal ~/Library/Application Support/Dolphin
        let offlinePaths = LarGamesPaths(
            applicationSupportRoot: localSupport,
            storageRoot: URL(fileURLWithPath: "/Volumes/LarGamesDisconnectedDrive-\(UUID().uuidString)/LarGames", isDirectory: true)
        )
        let offlineRT = RuntimeManager(paths: offlinePaths, codeSignVerifier: AlwaysPassVerifier(), applicationsDirectory: fakeAppsDir)
        let offlineDolphin = DolphinRunner(runtimeManager: offlineRT, paths: offlinePaths)
        await #expect(throws: RunnerError.self) {
            _ = try await offlineDolphin.prepareLaunch(
                game: gcGame, installation: gcInst, displayPolicy: .desktopWindow, profile: nil, override: nil, credentialHandoff: nil
            )
        }
        let offlineResolver = SavePathResolver(
            runnerRegistry: RunnerRegistry(runtimeManager: offlineRT, paths: offlinePaths),
            manifestStore: .bundled(),
            paths: offlinePaths
        )
        let offlineSavePlan = await offlineResolver.resolve(for: gcGame, installation: gcInst, override: nil, preferredSystemRunnerID: .dolphin)
        #expect(offlineSavePlan.specs.isEmpty)
    }

    // MARK: 5. Post-Install Auto-Configuration Hook & Failure Isolation

    @Test("RuntimeConfigurationService applies only to configured runtimes and surfaces write errors instead of swallowing")
    func testConfigurationServiceFilteringAndErrorSurfacing() throws {
        let root = try makeTempDir("cfg-service")
        defer { try? FileManager.default.removeItem(at: root) }

        let localSupport = root.appendingPathComponent("Local", isDirectory: true)
        let storageRoot = root.appendingPathComponent("SSD/LarGames", isDirectory: true)
        let outsideDir = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let paths = LarGamesPaths(applicationSupportRoot: localSupport, storageRoot: storageRoot)

        // Pre-configure Dolphin for `.systemApplication`, leave PPSSPP unconfigured
        let initialSettings = AppRuntimeSettings(paths: paths, globalDisplayPolicy: .desktopWindow)
        _ = try DolphinConfigurator().applyConfiguration(
            settings: initialSettings,
            context: RuntimeInstallContext(path: "/Applications/Dolphin.app", version: "2609", source: .systemApplication)
        )

        let summaries: [DetectedRuntimeSummary] = [
            DetectedRuntimeSummary(runnerID: .dolphin, displayName: "Dolphin", status: .ready(version: "2609", path: "/Applications/Dolphin.app", source: .systemApplication), detail: ""),
            DetectedRuntimeSummary(runnerID: .ppsspp, displayName: "PPSSPP", status: .ready(version: "2.0.2", path: "/Applications/PPSSPP.app", source: .systemApplication), detail: ""),
        ]

        let service = RuntimeConfigurationService()
        let updatedSettings = AppRuntimeSettings(paths: paths, globalDisplayPolicy: .couchFullscreen)
        let reports = service.applyToConfiguredRuntimes(
            summaries: summaries,
            depotDownloaderStatus: .missing(guidance: ""),
            settings: updatedSettings
        )
        // Dolphin was previously configured -> updated cleanly; PPSSPP was NOT configured -> untouched!
        #expect(reports["dolphin"]?.isConfiguredOnDisk == true)
        #expect(reports["dolphin"]?.needsReconfiguration == false)
        #expect(reports["dolphin"]?.lastError == nil)
        #expect(reports["ppsspp"]?.isConfiguredOnDisk == false)
        #expect(!FileManager.default.fileExists(atPath: PPSSPPConfigurator().iniURL(for: paths).path))

        // If Dolphin's config file is turned into a symlink escape, applyToConfiguredRuntimes surfaces lastError!
        let dINI = DolphinConfigurator().dolphinINIURL(for: paths)
        try FileManager.default.removeItem(at: dINI)
        try FileManager.default.createSymbolicLink(at: dINI, withDestinationURL: outsideDir.appendingPathComponent("evil.ini"))
        let errorReports = service.applyToConfiguredRuntimes(
            summaries: summaries,
            depotDownloaderStatus: .missing(guidance: ""),
            settings: AppRuntimeSettings(paths: paths, globalDisplayPolicy: .fullscreenWithMenuBar)
        )
        #expect(errorReports["dolphin"]?.lastError != nil)
    }

    // MARK: 6. Legacy Prefix Symlink Confinement, Redirected RetroArch Saves & Lost-Drive Vault Recovery

    @Test("Legacy local Wine prefix blocks nested symlinks, RetroArch detects redirected saves, and no-copy vault switch allows later migrations")
    func testLegacyPrefixConfinementRetroArchRedirectAndVaultRecovery() async throws {
        let root = try makeTempDir("recovery-edge")
        defer { try? FileManager.default.removeItem(at: root) }

        let localSupport = root.appendingPathComponent("Local", isDirectory: true)
        let storageRoot = root.appendingPathComponent("SSD/LarGames", isDirectory: true)
        let outsideDir = root.appendingPathComponent("OutsideVictim", isDirectory: true)
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let paths = LarGamesPaths(applicationSupportRoot: localSupport, storageRoot: storageRoot)

        // 1. Legacy local Wine prefix with symlinked `drive_c/users -> OutsideVictim` is blocked by SavePathResolver!
        let winGame = GameRecord(canonicalKey: "steam:win:legacy", title: "Legacy Win", source: .steam, platformSystem: .windows, steamAppID: 620)
        let winInst = GameInstallation(gameID: winGame.id, buildVariant: .windows, installOwner: .user, installPath: root.path)
        let legacyDriveC = localSupport.appendingPathComponent("Prefixes/\(winGame.id)/drive_c", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDriveC, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: legacyDriveC.appendingPathComponent("users", isDirectory: true),
            withDestinationURL: outsideDir
        )
        let rtManager = RuntimeManager(paths: paths)
        let resolver = SavePathResolver(
            runnerRegistry: RunnerRegistry(
                runtimeManager: rtManager,
                paths: paths,
                hostCapabilities: HostCapabilities(macOSMajorVersion: 27, macOSMinorVersion: 0, isAppleSilicon: true)
            ),
            manifestStore: .bundled(),
            paths: paths
        )
        let winPlan = await resolver.resolve(for: winGame, installation: winInst, override: nil)
        #expect(!winPlan.specs.contains { $0.expectedResolvedPath?.contains("OutsideVictim") == true })

        // 2. RetroArchConfigurator.hasExistingStandardMacOSData detects redirected `savefile_directory` in retroarch.cfg
        let fakeHome = root.appendingPathComponent("FakeHome", isDirectory: true)
        let raCfgDir = fakeHome.appendingPathComponent("Library/Application Support/RetroArch/config", isDirectory: true)
        let customRASaves = root.appendingPathComponent("CustomRASaves", isDirectory: true)
        try FileManager.default.createDirectory(at: raCfgDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customRASaves, withIntermediateDirectories: true)
        try Data("SAVE".utf8).write(to: customRASaves.appendingPathComponent("zelda.srm"))
        try Data("savefile_directory = \"\(customRASaves.path)\"\n".utf8)
            .write(to: raCfgDir.appendingPathComponent("retroarch.cfg"))
        #expect(RetroArchConfigurator().hasExistingStandardMacOSData(homeDirectory: fakeHome) == true)

        // 3. SaveVaultManager confirmed no-copy switch from an unmounted drive unblocks future migrations while verifying new snapshots
        let db = try SQLiteDatabase(path: localSupport.appendingPathComponent("vault-test.sqlite").path)
        let repo = LibraryRepository(database: db)
        let monitor = ProcessSessionMonitor(repository: repo, runtimeManager: rtManager, paths: paths)
        await monitor.startupReconcile()
        let saveDir = root.appendingPathComponent("LiveSaves", isDirectory: true)
        try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        let saveFile = saveDir.appendingPathComponent("slot1.sav")
        try Data("PROGRESS_V1".utf8).write(to: saveFile)

        let vault1 = root.appendingPathComponent("Vault1", isDirectory: true)
        let unmountedVault = URL(fileURLWithPath: "/Volumes/LarGamesLostSSD-\(UUID().uuidString)/SaveVault", isDirectory: true)
        let vault2 = root.appendingPathComponent("Vault2", isDirectory: true)
        let vault3 = root.appendingPathComponent("Vault3", isDirectory: true)

        try await repo.reconcileDiscoveredItems([
            DiscoveredGameItem(canonicalKey: "rom:gba:vault", title: "Vault Test", source: .rom, platformSystem: .gameBoyAdvance, buildVariant: .rom, installOwner: .user, installPath: root.path),
        ], scannedScopes: [])
        let game = try #require((try await repo.fetchLibraryGames()).first).game

        let vaultMgr = SaveVaultManager(repository: repo, sessionMonitor: monitor, paths: paths, vaultRootURL: vault1)
        let savePlan = ResolvedSavePlan(gameID: game.id, specs: [SavePathSpec(rootID: "test-saves", path: saveDir.path, isolation: .gameScoped)])
        _ = try await vaultMgr.createSnapshot(gameID: game.id, savePlan: savePlan, trigger: .manual, settleMilliseconds: 0)

        // Simulate the drive disappearing (unmounted volume)
        await vaultMgr.setVaultRoot(unmountedVault)
        await #expect(throws: SaveVaultError.self) {
            _ = try await vaultMgr.migrateVaultRoot(to: vault2, allowEmptyStartWhenSourceUnavailable: false)
        }
        // Confirmed Switch Without Copying switches cleanly to vault2
        _ = try await vaultMgr.migrateVaultRoot(to: vault2, allowEmptyStartWhenSourceUnavailable: true)

        // Take a fresh snapshot in vault2 (even reusing identical V1 bytes!), verify deleting its blob still fails
        // migration (abandoned snapshot IDs never conceal missing files in newer snapshots!), then restore & migrate cleanly.
        let v2Snap = try await vaultMgr.createSnapshot(gameID: game.id, savePlan: savePlan, trigger: .manual, settleMilliseconds: 0)
        if case let .created(snapRecord) = v2Snap, let sha = snapRecord.decodedManifest?.files.first?.blobSHA256 {
            let blobFile = vault2.appendingPathComponent("blobs/\(String(sha.prefix(2)))/\(sha)")
            let backupBlob = try Data(contentsOf: blobFile)
            try FileManager.default.removeItem(at: blobFile)
            await #expect(throws: SaveVaultError.self) {
                _ = try await vaultMgr.migrateVaultRoot(to: vault3, allowEmptyStartWhenSourceUnavailable: false)
            }
            try backupBlob.write(to: blobFile)
        }
        let migratedCount = try await vaultMgr.migrateVaultRoot(to: vault3, allowEmptyStartWhenSourceUnavailable: false)
        #expect(migratedCount > 0)
        #expect(await vaultMgr.currentVaultRoot().standardizedFileURL.path.hasSuffix("Vault3"))
    }
}

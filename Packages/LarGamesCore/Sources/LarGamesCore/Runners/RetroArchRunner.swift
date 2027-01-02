import Foundation

// MARK: - RetroArch Isolated Session Config (`docs/ARCHITECTURE.md` §6)

public enum RetroArchConfigIsolator: Sendable {
    /// All keys owned by Lar Games — stripped from any copied base `retroarch.cfg` AND written
    /// at the very top of the isolated session config (because RetroArch's parser keeps the FIRST occurrence!).
    public static let managedKeyPrefixes: [String] = [
        "cheevos_",
    ]

    public static let managedExactKeys: Set<String> = [
        "config_save_on_exit",
        "rgui_config_directory",
        "core_options_path",
        "libretro_directory",
        "menu_show_online_updater",
        "notification_show_autoconfig",
        "check_firmware_before_boot",
        "video_fullscreen",
        "video_windowed_fullscreen",
        "video_window_show_decorations",
        "video_window_auto_width_max",
        "video_window_auto_height_max",
        "video_window_save_positions",
        "video_window_custom_size_enable",
        "video_windowed_position_x",
        "video_windowed_position_y",
        "video_windowed_position_width",
        "video_windowed_position_height",
    ]

    public struct SessionConfigResult: Sendable, Equatable {
        public let sessionDirectory: URL
        public let configURL: URL
        public let savedConfigsDirectory: URL
        public let coreOptionsURL: URL
    }

    private static func seed(_ source: URL, to destination: URL, transform: (String) -> String) {
        guard let text = try? String(contentsOf: source, encoding: .utf8) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(transform(text).utf8).write(to: destination, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    /// Drops includes, keys Lar Games manages, and save locations, which Save Vault reads from the main config.
    static func keptOverrideLines(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).filter { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("#include") { return false }
            guard let equals = trimmed.firstIndex(of: "=") else { return true }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            return !managedExactKeys.contains(key)
                && !(managedKeyPrefixes + ["savefile", "savestate", "sort_save"]).contains { key.hasPrefix($0) }
        }.joined(separator: "\n")
    }

    /// Presets point at shaders relative to their own folder, which changes in the session copy.
    static func absoluteShaderPaths(_ text: String, presetDirectory: URL) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line -> String in
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[1].isEmpty, !parts[1].hasPrefix("/") else { return String(line) }
            let target = presetDirectory.appendingPathComponent(String(parts[1])).standardizedFileURL
            guard parts[1].contains("."), FileManager.default.fileExists(atPath: target.path) else { return String(line) }
            return "\(parts[0])\"\(target.path)\"\(parts[2])"
        }.joined(separator: "\n")
    }

    /// Creates `RunTmp/<sessionId>/` (`0700`), copies & strips the base `retroarch.cfg`
    /// (removing all Lar-managed keys AND all `#include` directives), prepends Lar's managed keys
    /// AT THE TOP of `RunTmp/<sessionId>/retroarch.cfg` (`0600`), redirects `rgui_config_directory`
    /// inside the ephemeral session directory, and seeds read-only non-secret core options.
    public static func prepareSessionConfig(
        sessionID: String,
        ephemeralRunRoot: URL,
        userBaseConfigURL: URL,
        userCoreOptionsURL: URL,
        displayPolicy: DisplayPolicy,
        screenMetrics: DisplayScreenMetrics = .defaultMacDisplay,
        libretroDirectory: URL? = nil,
        credentialHandoff: RunnerCredentialHandoff?
    ) throws -> SessionConfigResult {
        let fm = FileManager.default
        let sessionDir = ephemeralRunRoot.appendingPathComponent(sessionID, isDirectory: true)
        let savedConfigsDir = sessionDir.appendingPathComponent("saved_configs", isDirectory: true)
        let configURL = sessionDir.appendingPathComponent("retroarch.cfg", isDirectory: false)
        let coreOptionsURL = sessionDir.appendingPathComponent("retroarch-core-options.cfg", isDirectory: false)

        try fm.createDirectory(at: ephemeralRunRoot, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ephemeralRunRoot.path)
        try fm.createDirectory(at: savedConfigsDir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDir.path)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: savedConfigsDir.path)

        if fm.fileExists(atPath: userCoreOptionsURL.path) {
            try? fm.copyItem(at: userCoreOptionsURL, to: coreOptionsURL)
        } else {
            try Data().write(to: coreOptionsURL, options: .atomic)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: coreOptionsURL.path)

        let userConfigParent = userBaseConfigURL.deletingLastPathComponent()
        if let subdirs = try? fm.contentsOfDirectory(at: userConfigParent, includingPropertiesForKeys: [.isDirectoryKey]) {
            for sub in subdirs {
                guard (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let files = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)
                else { continue }
                let destCoreDir = savedConfigsDir.appendingPathComponent(sub.lastPathComponent, isDirectory: true)
                for file in files {
                    let destination = destCoreDir.appendingPathComponent(file.lastPathComponent)
                    switch file.pathExtension.lowercased() {
                    case "opt":
                        try? fm.createDirectory(at: destCoreDir, withIntermediateDirectories: true)
                        try? fm.copyItem(at: file, to: destination)
                    case "cfg":
                        seed(file, to: destination) { keptOverrideLines($0) }
                    case "slangp", "glslp", "cgp":
                        seed(file, to: destination) { absoluteShaderPaths($0, presetDirectory: sub) }
                    default:
                        continue
                    }
                }
            }
        }

        var headerLines: [String] = [
            "config_save_on_exit = \"false\"",
            "rgui_config_directory = \"\(escapeConfigValue(savedConfigsDir.path))\"",
            "core_options_path = \"\(escapeConfigValue(coreOptionsURL.path))\"",
            "menu_show_online_updater = \"false\"",
            "notification_show_autoconfig = \"false\"",
            "check_firmware_before_boot = \"false\"",
        ]
        if let libretroDirectory {
            headerLines.append("libretro_directory = \"\(escapeConfigValue(libretroDirectory.path))\"")
        }

        for pair in RetroArchConfigurator.displayConfigPairs(for: displayPolicy, screenMetrics: screenMetrics) {
            headerLines.append("\(pair.key) = \"\(escapeConfigValue(pair.value))\"")
        }

        if let handoff = credentialHandoff,
           let username = handoff.retroAchievementsUsername, !username.isEmpty,
           let token = handoff.retroAchievementsToken, !token.isEmpty {
            headerLines.append(contentsOf: [
                "cheevos_enable = \"true\"",
                "cheevos_username = \"\(escapeConfigValue(username))\"",
                "cheevos_token = \"\(escapeConfigValue(token))\"",
                "cheevos_password = \"\"",
                "cheevos_hardcore_mode_enable = \"\(handoff.retroAchievementsHardcore ? "true" : "false")\"",
            ])
        } else {
            headerLines.append(contentsOf: [
                "cheevos_enable = \"false\"",
                "cheevos_username = \"\"",
                "cheevos_token = \"\"",
                "cheevos_password = \"\"",
            ])
        }

        var strippedBaseLines: [String] = []
        if fm.fileExists(atPath: userBaseConfigURL.path),
           let rawBase = try? String(contentsOf: userBaseConfigURL, encoding: .utf8) {
            for rawLine in rawBase.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                let line = String(rawLine)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.lowercased().hasPrefix("#include") {
                    continue
                }
                if let eqIdx = trimmed.firstIndex(of: "=") {
                    let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespaces).lowercased()
                    if managedExactKeys.contains(key) || managedKeyPrefixes.contains(where: { key.hasPrefix($0) }) {
                        continue
                    }
                }
                strippedBaseLines.append(line)
            }
        }

        let fullContent = (headerLines + [""] + strippedBaseLines).joined(separator: "\n") + "\n"
        try Data(fullContent.utf8).write(to: configURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

        return SessionConfigResult(
            sessionDirectory: sessionDir,
            configURL: configURL,
            savedConfigsDirectory: savedConfigsDir,
            coreOptionsURL: coreOptionsURL
        )
    }

    private static func escapeConfigValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
    }

    /// Reads the effective `savefile_directory` and `savestate_directory` from `retroarch.cfg`
    /// (honoring `~` expansion, `"default"`, and `savefiles_in_content_dir` / `savestates_in_content_dir`)
    /// so save-container locks and Save Vault snapshots always target the real RetroArch save folders.
    public static func resolveEffectiveSaveDirectories(
        userBaseConfigURL: URL,
        userRetroArchRoot: URL,
        romURL: URL,
        homeDirectoryPath: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> (savesDir: String, statesDir: String) {
        var parsed: [String: String] = [:]
        if let raw = try? String(contentsOf: userBaseConfigURL, encoding: .utf8) {
            for rawLine in raw.split(whereSeparator: \.isNewline) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                      let eq = trimmed.firstIndex(of: "=")
                else { continue }
                let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
                guard parsed[key] == nil else { continue }
                var val = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                parsed[key] = val
            }
        }

        func expandPath(_ rawValue: String?, fallback: URL) -> String {
            guard let rawValue, !rawValue.isEmpty, rawValue.lowercased() != "default" else {
                return fallback.standardizedFileURL.path
            }
            if rawValue == "~" {
                return homeDirectoryPath
            }
            if rawValue.hasPrefix("~/") {
                return URL(fileURLWithPath: homeDirectoryPath)
                    .appendingPathComponent(String(rawValue.dropFirst(2)))
                    .standardizedFileURL.path
            }
            return URL(fileURLWithPath: rawValue).standardizedFileURL.path
        }

        let contentDir = romURL.deletingLastPathComponent().standardizedFileURL.path
        let savesInContent = parsed["savefiles_in_content_dir"]?.lowercased() == "true"
        let statesInContent = parsed["savestates_in_content_dir"]?.lowercased() == "true"

        let savesDir = savesInContent
            ? contentDir
            : expandPath(parsed["savefile_directory"], fallback: userRetroArchRoot.appendingPathComponent("saves", isDirectory: true))
        let statesDir = statesInContent
            ? contentDir
            : expandPath(parsed["savestate_directory"], fallback: userRetroArchRoot.appendingPathComponent("states", isDirectory: true))

        return (savesDir, statesDir)
    }
}

// MARK: - RetroArch Runner

public struct RetroArchRunner: GameRunner, Sendable {
    public let id: RunnerID = .retroArch
    public let displayName: String = "RetroArch"
    public let supportedSystems: Set<PlatformSystem> = [
        .gameBoy, .gameBoyColor, .gameBoyAdvance, .virtualBoy, .snes, .nes, .n64,
        .gameCube, .wii, .nds, .n3ds, .psx, .psp, .saturn, .dreamcast,
        .genesis, .segaCD, .sega32X, .masterSystem, .gameGear,
        .pcEngine, .atari2600, .atari7800, .atariLynx,
        .neoGeo, .neoGeoPocket, .wonderSwan, .arcade,
    ]

    private let runtimeManager: RuntimeManager
    private let paths: LarGamesPaths
    private let profileStore: CompatibilityProfileStore
    private let explicitUserConfigDirectory: URL?
    private let screenMetricsProvider: @Sendable () async -> DisplayScreenMetrics
    private let windowControlProvider: @Sendable () async -> Bool
    private let configurator = RetroArchConfigurator()

    public init(
        runtimeManager: RuntimeManager,
        paths: LarGamesPaths = .defaultLocal(),
        profileStore: CompatibilityProfileStore = CompatibilityProfileStore(),
        userConfigDirectory: URL? = nil,
        screenMetricsProvider: @escaping @Sendable () async -> DisplayScreenMetrics = { .defaultMacDisplay },
        windowControlProvider: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.runtimeManager = runtimeManager
        self.paths = paths
        self.profileStore = profileStore
        self.explicitUserConfigDirectory = userConfigDirectory
        self.screenMetricsProvider = screenMetricsProvider
        self.windowControlProvider = windowControlProvider
    }

    /// Resolves the active RetroArch config/data root:
    /// 1. Explicit test/caller override if supplied,
    /// 2. Managed `<StorageRoot>/EmulatorData/retroarch` ONLY when Lar Games has explicitly configured it
    ///    (`.lar-configured.json` present — created automatically on fresh install/update or via "Apply Config"),
    /// 3. Standard `~/Library/Application Support/RetroArch` for unmanaged `/Applications` or legacy installs.
    private func activeConfigDirectory(source: RuntimeSource?) throws -> (url: URL, isManagedIsolated: Bool) {
        if let explicitUserConfigDirectory {
            return (explicitUserConfigDirectory, false)
        }
        switch RuntimeIsolationPolicy.resolveIsolation(runtimeID: "retroarch", source: source, paths: paths) {
        case let .isolated(dir):
            return (dir, true)
        case .unmanaged:
            return (
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/RetroArch", isDirectory: true),
                false
            )
        case let .storageUnavailable(msg):
            throw RunnerError.runtimeUnavailable(msg)
        }
    }

    public static func coreFilename(for system: PlatformSystem) -> String? {
        switch system {
        case .gameBoy, .gameBoyColor: return "gambatte_libretro.dylib"
        case .gameBoyAdvance: return "mgba_libretro.dylib"
        case .virtualBoy: return "mednafen_vb_libretro.dylib"
        case .snes: return "snes9x_libretro.dylib"
        case .nes: return "mesen_libretro.dylib"
        case .n64: return "mupen64plus_next_libretro.dylib"
        case .gameCube, .wii: return "dolphin_libretro.dylib"
        case .nds: return "melondsds_libretro.dylib"
        case .n3ds: return "azahar_libretro.dylib"
        case .psx: return "swanstation_libretro.dylib"
        case .psp: return "ppsspp_libretro.dylib"
        case .saturn: return "mednafen_saturn_libretro.dylib"
        case .dreamcast: return "flycast_libretro.dylib"
        case .genesis, .segaCD, .masterSystem, .gameGear: return "genesis_plus_gx_libretro.dylib"
        case .sega32X: return "picodrive_libretro.dylib"
        case .pcEngine: return "mednafen_pce_fast_libretro.dylib"
        case .atari2600: return "stella_libretro.dylib"
        case .atari7800: return "prosystem_libretro.dylib"
        case .atariLynx: return "mednafen_lynx_libretro.dylib"
        case .neoGeo, .arcade: return "fbneo_libretro.dylib"
        case .neoGeoPocket: return "mednafen_ngp_libretro.dylib"
        case .wonderSwan: return "mednafen_wswan_libretro.dylib"
        default: return nil
        }
    }

    public func runtimeStatus() async -> RuntimeStatus {
        await runtimeManager.resolveEmulatorApp(names: ["RetroArch"], managedID: "retroarch")
    }

    public func displayPolicySupport(for policy: DisplayPolicy) -> DisplayPolicySupport {
        DisplayPolicyEngine.support(for: policy, runnerID: id)
    }

    public func install(
        request: InstallRequest,
        progress: @escaping @Sendable (InstallProgress) -> Void
    ) async throws -> InstallOutcome {
        throw RunnerError.installationNotSupported("ROM games are added from local folders in Settings → Folders.")
    }

    public func prepareLaunch(
        game: GameRecord,
        installation: GameInstallation,
        displayPolicy: DisplayPolicy,
        profile: CompatibilityProfile?,
        override: GameOverride?,
        credentialHandoff: RunnerCredentialHandoff?
    ) async throws -> LaunchPlan {
        let status = await runtimeStatus()
        guard case let .ready(_, appPath, source, _) = status else {
            if case let .missing(guidance) = status, !guidance.isEmpty {
                throw RunnerError.runtimeUnavailable(guidance)
            }
            throw RunnerError.runtimeUnavailable("Install RetroArch to launch \(game.platformSystem.displayName) games.")
        }
        if source == .managed,
           let check = await runtimeManager.verifyManagedEmulatorIntegrity(appPath: appPath, managedID: "retroarch"),
           !check.isValid {
            throw RunnerError.runtimeUnavailable("RetroArch failed signature verification. Reinstall it in Runtimes & Updates.")
        }

        let liveMetrics = await screenMetricsProvider()
        let windowControl = await windowControlProvider()
        let resolvedConfig = try activeConfigDirectory(source: source)
        let configRoot = resolvedConfig.url
        if resolvedConfig.isManagedIsolated {
            do {
                try ConfigFileWriter.ensureStorageAvailable(paths)
                try ConfigFileWriter.verifyContainedDirectory(configRoot, inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(configurator.savesDirectory(for: paths), inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(configurator.statesDirectory(for: paths), inside: paths.dataRoot)
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
        }

        guard let coreName = Self.coreFilename(for: game.platformSystem) else {
            throw RunnerError.runtimeUnavailable("\(game.platformSystem.displayName) games aren't supported in RetroArch yet.")
        }
        guard let coreURL = await runtimeManager.resolveRetroArchCorePath(coreName: coreName) else {
            throw RunnerError.runtimeUnavailable("The \(game.platformSystem.displayName) core isn't installed yet. Install it from Game Details or Systems.")
        }

        let romURL = URL(fileURLWithPath: installation.installPath)
        guard FileManager.default.fileExists(atPath: romURL.path) else {
            throw RunnerError.missingExecutable("ROM file not found at \(romURL.path).")
        }

        let binaryURL = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/MacOS/RetroArch")
        guard FileManager.default.fileExists(atPath: binaryURL.path) else {
            throw RunnerError.runtimeUnavailable("RetroArch is incomplete. Reinstall it in Runtimes & Updates.")
        }

        let sessionID = UUID().uuidString.lowercased()
        let effectiveProfile = profile ?? profileStore.mergedProfile(for: game)
        let env = try EnvironmentAllowlist.mergeEnvironment(
            bundledProfileEnv: effectiveProfile?.envVars ?? [:],
            overrideEnv: override?.envVars ?? [:],
            runnerOwnedLast: ["LAR_SESSION_ID": sessionID]
        )
        let rawExtraArgs = (effectiveProfile?.launchArgs ?? []) + (override?.launchArgs ?? [])
        let extraArgs = Self.stripUnsafeConfigArgs(rawExtraArgs)
        let resolvedDisplay = DisplayPolicyEngine.resolve(requested: displayPolicy, runnerID: id)
        let saveSpecs = try await savePathSpecs(for: game, installation: installation, override: override)

        let userBaseConfig = configRoot.appendingPathComponent("config/retroarch.cfg")
        let userCoreOpts = configRoot.appendingPathComponent("config/retroarch-core-options.cfg")
        let startPolicy = displayPolicy.startPolicy(windowControl: windowControl)
        let isolated: RetroArchConfigIsolator.SessionConfigResult
        do {
            isolated = try RetroArchConfigIsolator.prepareSessionConfig(
                sessionID: sessionID,
                ephemeralRunRoot: paths.ephemeralRunDirectory,
                userBaseConfigURL: userBaseConfig,
                userCoreOptionsURL: userCoreOpts,
                displayPolicy: startPolicy,
                screenMetrics: liveMetrics,
                libretroDirectory: coreURL.deletingLastPathComponent(),
                credentialHandoff: credentialHandoff
            )
        } catch {
            throw RunnerError.configPreparationFailed(error.localizedDescription)
        }

        let arguments = ["--config", isolated.configURL.path, "-L", coreURL.path, romURL.path] + extraArgs

        return LaunchPlan(
            sessionID: sessionID,
            gameID: game.id,
            installationID: installation.id,
            runnerID: id,
            action: .spawnProcess(
                executableURL: binaryURL,
                arguments: arguments,
                workingDirectory: romURL.deletingLastPathComponent(),
                environment: env
            ),
            completionStrategy: .childProcess,
            requestedDisplayPolicy: displayPolicy,
            effectiveDisplayPolicy: resolvedDisplay.effective,
            displayPolicySupport: resolvedDisplay.support,
            displayPolicyNote: resolvedDisplay.note,
            pinnedRuntimePath: source == .managed ? appPath : nil,
            ephemeralSessionDirectory: isolated.sessionDirectory,
            protectedSaveRoots: saveSpecs.map(\.path),
            trackedExecutablePath: romURL.path
        )
    }

    public func savePathSpecs(
        for game: GameRecord,
        installation: GameInstallation,
        override: GameOverride?
    ) async throws -> [SavePathSpec] {
        let romURL = URL(fileURLWithPath: installation.installPath)
        let stem = romURL.deletingPathExtension().lastPathComponent
        let escapedStem = SaveGlobEscaper.escapeLiteral(stem)
        let detectedSource: RuntimeSource?
        if case let .ready(_, _, src, _) = await runtimeStatus() {
            detectedSource = src
        } else {
            detectedSource = nil
        }
        let resolvedConfig = try activeConfigDirectory(source: detectedSource)
        let configRoot = resolvedConfig.url
        let userBaseConfig = configRoot.appendingPathComponent("config/retroarch.cfg")
        let effective = RetroArchConfigIsolator.resolveEffectiveSaveDirectories(
            userBaseConfigURL: userBaseConfig,
            userRetroArchRoot: configRoot,
            romURL: romURL
        )
        if resolvedConfig.isManagedIsolated {
            do {
                try ConfigFileWriter.verifyContainedDirectory(configRoot, inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(URL(fileURLWithPath: effective.savesDir, isDirectory: true), inside: paths.dataRoot)
                try ConfigFileWriter.verifyContainedDirectory(URL(fileURLWithPath: effective.statesDir, isDirectory: true), inside: paths.dataRoot)
            } catch {
                throw RunnerError.configPreparationFailed(error.localizedDescription)
            }
        }
        var specs: [SavePathSpec] = [
            SavePathSpec(
                rootID: "retroarch-saves",
                path: effective.savesDir,
                isolation: .sharedDirectory,
                globPatterns: ["\(escapedStem).*", "\(escapedStem)/*"]
            ),
            SavePathSpec(
                rootID: "retroarch-states",
                path: effective.statesDir,
                isolation: .sharedDirectory,
                globPatterns: ["\(escapedStem).state*"]
            ),
        ]
        for custom in (override?.customSavePaths ?? []) where !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = CustomSavePathExpander.expand(custom)
            specs.append(SavePathSpec(rootID: SaveRootIDGenerator.customRootID(expandedPath: expanded), path: expanded, isolation: .gameScoped))
        }
        return specs
    }

    /// Strips `-c`, attached `-c<path>`, grouped short flags containing `-c`, `--config`, `--appendconfig`,
    /// and their unambiguous GNU `getopt_long` prefixes from EVERY token in user/profile extra arguments.
    private static func stripUnsafeConfigArgs(_ args: [String]) -> [String] {
        let noArgShortBytes: Set<UInt8> = [
            UInt8(ascii: "h"), UInt8(ascii: "f"), UInt8(ascii: "v"),
            UInt8(ascii: "V"), UInt8(ascii: "D"), UInt8(ascii: "H"),
        ]
        let dashByte = UInt8(ascii: "-")
        let cByte = UInt8(ascii: "c")
        let eqByte = UInt8(ascii: "=")
        let configBytes = Array("--config".utf8)
        let appendConfigBytes = Array("--appendconfig".utf8)

        var result: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            let bytes = Array(arg.utf8)

            if bytes.count >= 4 && bytes[0] == dashByte && bytes[1] == dashByte {
                let eqIdx = bytes.firstIndex(of: eqByte)
                let optBytes = eqIdx.map { Array(bytes[..<$0]) } ?? bytes
                let isConfigOpt = optBytes.count >= 6 && configBytes.starts(with: optBytes)
                let isAppendConfigOpt = optBytes.count >= 4 && appendConfigBytes.starts(with: optBytes)
                if isConfigOpt || isAppendConfigOpt {
                    i += (eqIdx != nil) ? 1 : 2
                    continue
                }
                result.append(arg)
                i += 1
                continue
            }

            if bytes.count >= 2 && bytes[0] == dashByte && bytes[1] != dashByte {
                var safePrefixBytes: [UInt8] = []
                var strippedC = false
                var cTakesNextArg = false
                for idx in 1..<bytes.count {
                    let b = bytes[idx]
                    if b == cByte {
                        strippedC = true
                        cTakesNextArg = (idx == bytes.count - 1)
                        break
                    } else if noArgShortBytes.contains(b) {
                        safePrefixBytes.append(b)
                    } else {
                        break
                    }
                }
                if strippedC {
                    if !safePrefixBytes.isEmpty {
                        result.append("-" + String(decoding: safePrefixBytes, as: UTF8.self))
                    }
                    i += cTakesNextArg ? 2 : 1
                    continue
                }
            }

            result.append(arg)
            i += 1
        }
        return result
    }
}

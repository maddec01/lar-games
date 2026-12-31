import Foundation

/// Declarative per-title compatibility entry loaded from bundled `CompatibilityProfiles`
/// or user-supplied `compatibility-overrides.json`.
public struct CompatibilityProfile: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let canonicalKey: String?
    public let steamAppID: Int?
    public let title: String
    public let preferredBuild: PreferredBuild?
    public let runnerID: RunnerID?
    public let launchTarget: String?
    public let launchArgs: [String]
    public let envVars: [String: String]
    public let displayPolicy: DisplayPolicy?
    public let notes: String?

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.canonicalKey = try container.decodeIfPresent(String.self, forKey: .canonicalKey)
        self.steamAppID = try container.decodeIfPresent(Int.self, forKey: .steamAppID)
        self.title = try container.decode(String.self, forKey: .title)
        self.preferredBuild = try container.decodeIfPresent(PreferredBuild.self, forKey: .preferredBuild)
        self.runnerID = try container.decodeIfPresent(RunnerID.self, forKey: .runnerID)
        self.launchTarget = try container.decodeIfPresent(String.self, forKey: .launchTarget)
        self.launchArgs = try container.decodeIfPresent([String].self, forKey: .launchArgs) ?? []
        self.envVars = try container.decodeIfPresent([String: String].self, forKey: .envVars) ?? [:]
        self.displayPolicy = try container.decodeIfPresent(DisplayPolicy.self, forKey: .displayPolicy)
        self.notes = try container.decodeIfPresent(String.self, forKey: .notes)
    }

    public init(
        id: String,
        canonicalKey: String? = nil,
        steamAppID: Int? = nil,
        title: String,
        preferredBuild: PreferredBuild? = nil,
        runnerID: RunnerID? = nil,
        launchTarget: String? = nil,
        launchArgs: [String] = [],
        envVars: [String: String] = [:],
        displayPolicy: DisplayPolicy? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.canonicalKey = canonicalKey
        self.steamAppID = steamAppID
        self.title = title
        self.preferredBuild = preferredBuild
        self.runnerID = runnerID
        self.launchTarget = launchTarget
        self.launchArgs = launchArgs
        self.envVars = envVars
        self.displayPolicy = displayPolicy
        self.notes = notes
    }
}

/// Strict exact-key environment allowlist (`docs/ARCHITECTURE.md` §3).
/// Broad wildcards (`WINE*`, `SDL_*`, etc.) are explicitly forbidden because keys like `WINELOADER`,
/// `WINESERVER`, `WINEDLLPATH`, `WINEPREFIX`, and `SDL_DYNAMIC_API` can execute arbitrary host binaries
/// or break prefix isolation.
public enum EnvironmentAllowlist: Sendable {
    public static let allowedKeys: Set<String> = [
        // Graphics / Metal tuning
        "MTLD3D_CONFIG",
        "MTL_HUD_ENABLED",
        "DXMT_CONFIG",
        "DXMT_LOG_LEVEL",
        "DXMT_METALFX_SPATIAL_SWAPCHAIN",
        "VKD3D_FEATURE_LEVEL",
        "VKD3D_SHADER_MODEL",
        "MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS",
        "MVK_CONFIG_SYNCHRONOUS_QUEUE_SUBMITS",
        "MVK_CONFIG_FULL_IMAGE_VIEW_SWIZZLE",
        // Wine / Proton tuning
        "WINEDEBUG",
        "WINEESYNC",
        "WINEMSYNC",
        "PROTON_NO_ESYNC",
        "PROTON_NO_FSYNC",
        "WINEDLLOVERRIDES",
        // Controller / SDL runtime env vars
        "SDL_GAMECONTROLLERCONFIG",
        "SDL_JOYSTICK_HIDAPI",
        "SDL_JOYSTICK_HIDAPI_PS5",
        "SDL_JOYSTICK_HIDAPI_SWITCH",
    ]

    /// Keys strictly owned by the runner and always applied LAST so profiles/overrides can never hijack them.
    public static let runnerOwnedKeys: Set<String> = [
        "WINEPREFIX",
        "WINELOADER",
        "WINESERVER",
        "WINEDLLPATH",
        "VK_ICD_FILENAMES",
        "SteamAppId",
        "SteamGameId",
        "STEAM_COMPAT_CLIENT_INSTALL_PATH",
        "LAR_SESSION_ID",
        "DYLD_INSERT_LIBRARIES",
        "DYLD_LIBRARY_PATH",
        "DYLD_FRAMEWORK_PATH",
        "SDL_DYNAMIC_API",
    ]

    /// Validates a single untrusted key-value pair from a compatibility profile or user override.
    public static func validate(key: String, value: String) throws {
        guard allowedKeys.contains(key) else {
            throw RunnerError.invalidEnvironmentOverride(
                key: key,
                reason: "Not in the exact-key environment allowlist."
            )
        }
        guard !value.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 10 || $0.value == 13 || ($0.value < 32 && $0.value != 9) }) else {
            throw RunnerError.invalidEnvironmentOverride(key: key, reason: "Contains disallowed control characters.")
        }

        if key == "WINEDLLOVERRIDES" {
            guard isValidWineDLLOverrides(value) else {
                throw RunnerError.invalidEnvironmentOverride(
                    key: key,
                    reason: "Must use semicolon-separated 'dll[,dll2]=[b|n|d][,...]' or 'dll=' syntax without paths or whitespace."
                )
            }
            return
        }

        if key == "SDL_GAMECONTROLLERCONFIG" {
            // GameController mapping strings may contain spaces/commas/colons, but never paths or traversal.
            guard !value.contains(".."), !value.contains("/"), !value.contains("\\") else {
                throw RunnerError.invalidEnvironmentOverride(key: key, reason: "Contains disallowed path characters.")
            }
            return
        }

        // All other allowlisted values are short tuning tokens/flags — reject file paths and traversal.
        guard !value.contains("/"), !value.contains("\\"), !value.contains("..") else {
            throw RunnerError.invalidEnvironmentOverride(key: key, reason: "File paths are not allowed in environment values.")
        }
    }

    /// Strict validator for `WINEDLLOVERRIDES`:
    /// Accepts semicolon-separated entries of `<dll>[,<dll2>]=[b|n|d|builtin|native|disabled][,...]`
    /// or empty disable `<dll>=`, rejecting `/`, `\`, `..`, whitespace, and control chars.
    public static func isValidWineDLLOverrides(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 2048 else { return false }
        guard !value.contains("/"), !value.contains("\\"), !value.contains("..") else { return false }
        guard !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || $0.value < 32 }) else {
            return false
        }

        let validModes: Set<String> = ["b", "n", "d", "builtin", "native", "disabled"]
        let dllNameAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_.-*"))

        let entries = value.split(separator: ";", omittingEmptySubsequences: false)
        guard !entries.isEmpty else { return false }
        for entry in entries {
            let parts = entry.split(separator: "=", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return false }
            let lhs = parts[0]
            let rhs = parts[1]
            guard !lhs.isEmpty else { return false }
            for dll in lhs.split(separator: ",", omittingEmptySubsequences: false) {
                guard !dll.isEmpty,
                      dll != ".",
                      dll.unicodeScalars.allSatisfy({ dllNameAllowed.contains($0) })
                else { return false }
            }
            if !rhs.isEmpty {
                for mode in rhs.split(separator: ",", omittingEmptySubsequences: false) {
                    guard validModes.contains(String(mode)) else { return false }
                }
            }
        }
        return true
    }

    /// Safe macOS user-session baseline variables inherited by spawned child processes.
    /// Dangerous loader, Wine, Steam, and SDL injection keys (`DYLD_*`, `LD_*`, `WINE*`, `SDL_DYNAMIC_API`, etc.)
    /// are strictly excluded.
    public static let safeHostBaselineKeys: Set<String> = [
        "HOME",
        "USER",
        "LOGNAME",
        "TMPDIR",
        "PATH",
        "LANG",
        "LC_ALL",
        "LC_CTYPE",
        "SHELL",
        "__CF_USER_TEXT_ENCODING",
        "XPC_FLAGS",
        "XPC_SERVICE_NAME",
        "DISPLAY",
    ]

    public static func sanitizedHostEnvironment(
        _ base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var result: [String: String] = [:]
        for key in safeHostBaselineKeys {
            if let value = base[key], !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    /// Deterministic environment merge:
    /// `Sanitized Host Baseline < Runner Defaults < Bundled Profile < User Profile < Per-Game Override` (strictly validated),
    /// with `runnerOwnedLast` ALWAYS applied last so isolation and runtime paths can never be overridden.
    public static func mergeEnvironment(
        hostEnvironment: [String: String]? = ProcessInfo.processInfo.environment,
        runnerDefaults: [String: String] = [:],
        bundledProfileEnv: [String: String] = [:],
        userProfileEnv: [String: String] = [:],
        overrideEnv: [String: String] = [:],
        runnerOwnedLast: [String: String] = [:],
        strictValidation: Bool = true
    ) throws -> [String: String] {
        var result = hostEnvironment.map(sanitizedHostEnvironment) ?? [:]
        for (key, value) in runnerDefaults {
            result[key] = value
        }

        for layer in [bundledProfileEnv, userProfileEnv, overrideEnv] {
            for key in layer.keys.sorted() {
                guard let value = layer[key] else { continue }
                if strictValidation {
                    try validate(key: key, value: value)
                    result[key] = value
                } else if (try? validate(key: key, value: value)) != nil {
                    result[key] = value
                }
            }
        }

        // Runner-owned isolation & Steam/Wine bridge variables are ALWAYS written last.
        for (key, value) in runnerOwnedLast {
            result[key] = value
        }
        return result
    }
}

/// Manages bundled curated compatibility profiles + optional local `compatibility-overrides.json`.
public struct CompatibilityProfileStore: Sendable {
    public let bundledProfiles: [CompatibilityProfile]
    public let userOverridesURL: URL

    public init(
        bundledProfiles: [CompatibilityProfile] = Self.defaultBundledProfiles,
        userOverridesURL: URL = LarGamesPaths.defaultLocal().compatibilityOverridesURL
    ) {
        self.bundledProfiles = bundledProfiles
        self.userOverridesURL = userOverridesURL
    }

    /// Curated starter compatibility profiles for popular native macOS and ARM64 Windows Steam titles.
    public static let defaultBundledProfiles: [CompatibilityProfile] = [
        CompatibilityProfile(
            id: "steam-1145360-hades",
            canonicalKey: "steam:1145360",
            steamAppID: 1145360,
            title: "Hades",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build runs with full Metal performance."
        ),
        CompatibilityProfile(
            id: "steam-367520-hollow-knight",
            canonicalKey: "steam:367520",
            steamAppID: 367520,
            title: "Hollow Knight",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS Steam build."
        ),
        CompatibilityProfile(
            id: "steam-413150-stardew-valley",
            canonicalKey: "steam:413150",
            steamAppID: 413150,
            title: "Stardew Valley",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build with controller support."
        ),
        CompatibilityProfile(
            id: "steam-2379780-balatro",
            canonicalKey: "steam:2379780",
            steamAppID: 2379780,
            title: "Balatro",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon build."
        ),
        CompatibilityProfile(
            id: "steam-504230-celeste",
            canonicalKey: "steam:504230",
            steamAppID: 504230,
            title: "Celeste",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build."
        ),
        CompatibilityProfile(
            id: "steam-1245620-elden-ring",
            canonicalKey: "steam:1245620",
            steamAppID: 1245620,
            title: "ELDEN RING",
            preferredBuild: .windows,
            runnerID: .windowsProton,
            envVars: [
                "WINEMSYNC": "1",
                "DXMT_METALFX_SPATIAL_SWAPCHAIN": "0",
            ],
            notes: "Windows ARM64 Proton/FEX + Metal runtime profile."
        ),
        CompatibilityProfile(
            id: "steam-1091500-cyberpunk-2077",
            canonicalKey: "steam:1091500",
            steamAppID: 1091500,
            title: "Cyberpunk 2077",
            preferredBuild: .windows,
            runnerID: .windowsProton,
            launchArgs: ["--launcher-skip"],
            envVars: [
                "WINEMSYNC": "1",
                "VKD3D_FEATURE_LEVEL": "12_1",
            ],
            notes: "Skips REDlauncher for faster controller-first startup."
        ),
        CompatibilityProfile(
            id: "steam-1687950-persona-5-royal",
            canonicalKey: "steam:1687950",
            steamAppID: 1687950,
            title: "Persona 5 Royal",
            preferredBuild: .windows,
            runnerID: .windowsProton,
            envVars: [
                "WINEMSYNC": "1",
                "SDL_JOYSTICK_HIDAPI": "1",
            ],
            notes: "Windows ARM64 Proton/FEX runtime with HIDAPI controller input."
        ),
        CompatibilityProfile(
            id: "steam-1086940-baldurs-gate-3",
            canonicalKey: "steam:1086940",
            steamAppID: 1086940,
            title: "Baldur's Gate 3",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon Metal build. Add --skip-launcher in Steam launch options to bypass the Larian launcher."
        ),
        CompatibilityProfile(
            id: "steam-1145350-hades-2",
            canonicalKey: "steam:1145350",
            steamAppID: 1145350,
            title: "Hades II",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon Metal build."
        ),
        CompatibilityProfile(
            id: "steam-588650-dead-cells",
            canonicalKey: "steam:588650",
            steamAppID: 588650,
            title: "Dead Cells",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build with full gamepad support."
        ),
        CompatibilityProfile(
            id: "steam-646570-slay-the-spire",
            canonicalKey: "steam:646570",
            steamAppID: 646570,
            title: "Slay the Spire",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build."
        ),
        CompatibilityProfile(
            id: "steam-427520-factorio",
            canonicalKey: "steam:427520",
            steamAppID: 427520,
            title: "Factorio",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon Metal build."
        ),
        CompatibilityProfile(
            id: "steam-632470-disco-elysium",
            canonicalKey: "steam:632470",
            steamAppID: 632470,
            title: "Disco Elysium",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon Unity Metal build."
        ),
        CompatibilityProfile(
            id: "steam-1868140-dave-the-diver",
            canonicalKey: "steam:1868140",
            steamAppID: 1868140,
            title: "DAVE THE DIVER",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build with controller support."
        ),
        CompatibilityProfile(
            id: "steam-553420-tunic",
            canonicalKey: "steam:553420",
            steamAppID: 553420,
            title: "TUNIC",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS build."
        ),
        CompatibilityProfile(
            id: "steam-264710-subnautica",
            canonicalKey: "steam:264710",
            steamAppID: 264710,
            title: "Subnautica",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native macOS Metal build."
        ),
        CompatibilityProfile(
            id: "steam-275850-no-mans-sky",
            canonicalKey: "steam:275850",
            steamAppID: 275850,
            title: "No Man's Sky",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon MetalFX build."
        ),
        CompatibilityProfile(
            id: "steam-1627720-lies-of-p",
            canonicalKey: "steam:1627720",
            steamAppID: 1627720,
            title: "Lies of P",
            preferredBuild: .macOS,
            runnerID: .nativeMacOS,
            notes: "Native Apple silicon Metal build."
        ),
        CompatibilityProfile(
            id: "steam-292030-witcher-3",
            canonicalKey: "steam:292030",
            steamAppID: 292030,
            title: "The Witcher 3: Wild Hunt",
            preferredBuild: .windows,
            runnerID: .windowsProton,
            launchArgs: ["--launcher-skip"],
            envVars: [
                "WINEMSYNC": "1",
            ],
            notes: "Windows ARM64 Proton/FEX runtime; skips REDlauncher."
        ),
        CompatibilityProfile(
            id: "steam-814380-sekiro",
            canonicalKey: "steam:814380",
            steamAppID: 814380,
            title: "Sekiro: Shadows Die Twice",
            preferredBuild: .windows,
            runnerID: .windowsProton,
            envVars: [
                "WINEMSYNC": "1",
                "SDL_JOYSTICK_HIDAPI": "1",
            ],
            notes: "Windows ARM64 Proton/FEX + DXMT runtime profile."
        ),
        CompatibilityProfile(
            id: "steam-1593500-god-of-war",
            canonicalKey: "steam:1593500",
            steamAppID: 1593500,
            title: "God of War",
            preferredBuild: .windows,
            runnerID: .windowsProton,
            envVars: [
                "WINEMSYNC": "1",
                "SDL_JOYSTICK_HIDAPI": "1",
            ],
            notes: "Windows ARM64 Proton/FEX + DXMT runtime profile."
        ),
    ]

    public func loadUserProfilesWithError() -> (profiles: [CompatibilityProfile], error: String?) {
        guard FileManager.default.fileExists(atPath: userOverridesURL.path) else {
            return ([], nil)
        }
        do {
            let data = try Data(contentsOf: userOverridesURL)
            let decoded = try JSONDecoder().decode([CompatibilityProfile].self, from: data)
            return (decoded, nil)
        } catch {
            return ([], "Could not parse compatibility-overrides.json: \(error.localizedDescription)")
        }
    }

    public func loadUserProfiles() -> [CompatibilityProfile] {
        loadUserProfilesWithError().profiles
    }

    /// Resolves raw bundled + user profile layers for a game (`Bundled < User`).
    public func resolveProfiles(for game: GameRecord) -> (bundled: CompatibilityProfile?, user: CompatibilityProfile?) {
        func matches(_ p: CompatibilityProfile) -> Bool {
            if let key = p.canonicalKey, key == game.canonicalKey { return true }
            if let appID = p.steamAppID, let gameAppID = game.steamAppID, appID == gameAppID { return true }
            return false
        }
        let bundled = bundledProfiles.first(where: matches)
        let user = loadUserProfiles().first(where: matches)
        return (bundled, user)
    }

    /// Merges `Bundled < User` compatibility profiles into a single effective `CompatibilityProfile`
    /// so every runner and UI surface applies identical precedence across all fields.
    public func mergedProfile(for game: GameRecord) -> CompatibilityProfile? {
        let (bundled, user) = resolveProfiles(for: game)
        switch (bundled, user) {
        case (nil, nil):
            return nil
        case let (b?, nil):
            return b
        case let (nil, u?):
            return u
        case let (b?, u?):
            var mergedEnv = b.envVars
            for (k, v) in u.envVars {
                mergedEnv[k] = v
            }
            return CompatibilityProfile(
                id: u.id,
                canonicalKey: u.canonicalKey ?? b.canonicalKey,
                steamAppID: u.steamAppID ?? b.steamAppID,
                title: u.title.isEmpty ? b.title : u.title,
                preferredBuild: u.preferredBuild ?? b.preferredBuild,
                runnerID: u.runnerID ?? b.runnerID,
                launchTarget: u.launchTarget ?? b.launchTarget,
                launchArgs: b.launchArgs + u.launchArgs,
                envVars: mergedEnv,
                displayPolicy: u.displayPolicy ?? b.displayPolicy,
                notes: u.notes ?? b.notes
            )
        }
    }
}

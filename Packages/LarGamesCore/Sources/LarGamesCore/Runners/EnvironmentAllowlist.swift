import Foundation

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

    /// Keys strictly owned by the runner and always applied LAST so user overrides can never hijack them.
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

    /// Validates a single untrusted key-value pair from a user override.
    public static func validate(key: String, value: String) throws {
        guard allowedKeys.contains(key) else {
            throw RunnerError.invalidEnvironmentOverride(
                key: key,
                reason: "Lar Games doesn't support this variable."
            )
        }
        guard !value.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 10 || $0.value == 13 || ($0.value < 32 && $0.value != 9) }) else {
            throw RunnerError.invalidEnvironmentOverride(key: key, reason: "Contains unsupported characters.")
        }

        if key == "WINEDLLOVERRIDES" {
            guard isValidWineDLLOverrides(value) else {
                throw RunnerError.invalidEnvironmentOverride(
                    key: key,
                    reason: "Use semicolon-separated 'dll=b,n' entries without spaces or file paths."
                )
            }
            return
        }

        if key == "SDL_GAMECONTROLLERCONFIG" {
            // GameController mapping strings may contain spaces/commas/colons, but never paths or traversal.
            guard !value.contains(".."), !value.contains("/"), !value.contains("\\") else {
                throw RunnerError.invalidEnvironmentOverride(key: key, reason: "File paths aren't allowed here.")
            }
            return
        }

        // All other allowlisted values are short tuning tokens/flags — reject file paths and traversal.
        guard !value.contains("/"), !value.contains("\\"), !value.contains("..") else {
            throw RunnerError.invalidEnvironmentOverride(key: key, reason: "File paths aren't allowed here.")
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
    /// `Sanitized Host Baseline < Runner Defaults < Per-Game Override` (strictly validated),
    /// with `runnerOwnedLast` ALWAYS applied last so isolation and runtime paths can never be overridden.
    public static func mergeEnvironment(
        hostEnvironment: [String: String]? = ProcessInfo.processInfo.environment,
        runnerDefaults: [String: String] = [:],
        overrideEnv: [String: String] = [:],
        runnerOwnedLast: [String: String] = [:],
        strictValidation: Bool = true
    ) throws -> [String: String] {
        var result = hostEnvironment.map(sanitizedHostEnvironment) ?? [:]
        for (key, value) in runnerDefaults {
            result[key] = value
        }

        for key in overrideEnv.keys.sorted() {
            guard let value = overrideEnv[key] else { continue }
            if strictValidation {
                try validate(key: key, value: value)
                result[key] = value
            } else if (try? validate(key: key, value: value)) != nil {
                result[key] = value
            }
        }

        // Runner-owned isolation & Steam/Wine bridge variables are ALWAYS written last.
        for (key, value) in runnerOwnedLast {
            result[key] = value
        }
        return result
    }
}

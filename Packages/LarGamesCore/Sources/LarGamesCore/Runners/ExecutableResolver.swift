import Foundation

enum CustomSavePathExpander: Sendable {
    static func expand(_ raw: String, homePath: String = FileManager.default.homeDirectoryForCurrentUser.path) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" {
            return homePath
        }
        if trimmed.hasPrefix("~/") {
            return URL(fileURLWithPath: homePath)
                .appendingPathComponent(String(trimmed.dropFirst(2)))
                .standardizedFileURL.path
        }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }
}

/// Ranked executable scanner for Windows and Lar-managed macOS installations.
public enum ExecutableResolver: Sendable {
    private static let excludedTokens: [String] = [
        "vcredist", "dxsetup", "dotnet", "ueprereq", "ue4prereq", "directx",
        "crashhandler", "crashreport", "crashpad", "unins", "uninstall",
        "redist", "setup", "updater", "helper", "vc_redist", "physx",
        "openal", "easyanticheat_setup", "battleye_install", "unitycrashhandler",
    ]

    /// Scans `installPath` (depth <= 4) for candidate `.exe` (Windows) or `.app` (macOS) binaries,
    /// filtering out redistributables, crash handlers, and uninstallers, ranked by title similarity and shallowness.
    public static func rankedCandidates(
        in installPath: String,
        variant: BuildVariant,
        gameTitle: String
    ) -> [String] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: installPath, isDirectory: true).standardizedFileURL
        guard fm.fileExists(atPath: rootURL.path) else { return [] }

        let targetExt = variant == .windows ? "exe" : "app"
        let normalizedTitle = gameTitle.lowercased().filter { $0.isLetter || $0.isNumber }

        var scored: [(path: String, score: Int)] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= 4 else { return }
            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in entries {
                let ext = item.pathExtension.lowercased()
                let stem = item.deletingPathExtension().lastPathComponent
                let stemLower = stem.lowercased()

                if ext == targetExt {
                    if excludedTokens.contains(where: { stemLower.contains($0) }) {
                        continue
                    }
                    let normalizedStem = stemLower.filter { $0.isLetter || $0.isNumber }
                    var score = 100 - depth * 15
                    if !normalizedTitle.isEmpty {
                        if normalizedStem == normalizedTitle {
                            score += 120
                        } else if normalizedStem.contains(normalizedTitle) || normalizedTitle.contains(normalizedStem) {
                            score += 60
                        }
                    }
                    if stemLower.contains("win64-shipping") {
                        score += 50
                    }
                    if stemLower.contains("launcher") {
                        score -= 10
                    }
                    scored.append((item.path, score))
                    // Do not recurse inside `.app` bundles.
                    continue
                }

                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    let dirLower = item.lastPathComponent.lowercased()
                    if dirLower == "_commonredist" || dirLower == "redist" || dirLower == "directx" || dirLower == "dotnet" {
                        continue
                    }
                    walk(item, depth: depth + 1)
                }
            }
        }

        walk(rootURL, depth: 0)
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.path < rhs.path
            }
            .map(\.path)
    }

    /// Resolves a relative compatibility-profile `launchTarget` strictly within `installPath`,
    /// rejecting absolute paths and `..` escapes.
    public static func resolveContainedProfileTarget(_ relativeTarget: String, inside installPath: String) throws -> String {
        guard !relativeTarget.hasPrefix("/") else {
            throw RunnerError.missingExecutable("Couldn't locate a valid executable for this game.")
        }
        let canonicalRoot = URL(fileURLWithPath: installPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let candidate = canonicalRoot.appendingPathComponent(relativeTarget).standardizedFileURL
        let resolvedCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path.hasPrefix(rootPrefix), resolvedCandidate.path.hasPrefix(rootPrefix) else {
            throw RunnerError.missingExecutable("Couldn't locate a valid executable for this game.")
        }
        return candidate.path
    }
}

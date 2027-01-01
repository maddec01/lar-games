import Foundation

/// Resolves optional user-supplied custom console icons and platform banners from a local folder
/// (never committed to the repo). Strictly confines resolved paths inside the configured folder,
/// falling back cleanly to built-in Lar vector hardware silhouettes when absent.
public enum ConsoleArtPackResolver: Sendable {
    private static let supportedExtensions = ["png", "webp", "jpg", "jpeg", "icns"]

    private static func orderedCandidateNames(for system: PlatformSystem) -> [String] {
        let raw = system.rawValue.lowercased()
        let badge = system.shortBadge.lowercased()
        return raw == badge ? [raw] : [raw, badge]
    }

    /// Resolves `<packRoot>/<system>.<ext>` or `<packRoot>/icons/<system>.<ext>`.
    public static func iconPath(for system: PlatformSystem, in packRootPath: String?) -> String? {
        guard let packRootPath, !packRootPath.isEmpty else { return nil }
        let rootURL = URL(fileURLWithPath: packRootPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return nil }

        let candidateNames = orderedCandidateNames(for: system)
        let subdirs = [rootURL, rootURL.appendingPathComponent("icons", isDirectory: true)]

        for dir in subdirs {
            for name in candidateNames {
                for ext in supportedExtensions {
                    let candidate = dir.appendingPathComponent("\(name).\(ext)")
                    let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
                    guard resolved.path.hasPrefix(rootPrefix), fm.fileExists(atPath: resolved.path) else {
                        continue
                    }
                    return resolved.path
                }
            }
        }
        return nil
    }

    /// Resolves `<packRoot>/banners/<system>.<ext>`.
    public static func bannerPath(for system: PlatformSystem, in packRootPath: String?) -> String? {
        guard let packRootPath, !packRootPath.isEmpty else { return nil }
        let rootURL = URL(fileURLWithPath: packRootPath, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        let bannersDir = rootURL.appendingPathComponent("banners", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: bannersDir.path) else { return nil }

        let candidateNames = orderedCandidateNames(for: system)
        for name in candidateNames {
            for ext in supportedExtensions {
                let candidate = bannersDir.appendingPathComponent("\(name).\(ext)")
                let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path.hasPrefix(rootPrefix), fm.fileExists(atPath: resolved.path) else {
                    continue
                }
                return resolved.path
            }
        }
        return nil
    }
}

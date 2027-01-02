import Foundation

/// Reads and writes one Boolean preference in another app's own preference domain.
public protocol AppPreferenceBackend: Sendable {
    /// The value stored in the app's own domain, ignoring the system-wide setting.
    func storedValue(forKey key: String, domain: String) -> Bool?
    /// The value the app would see, falling back to the system-wide setting.
    func effectiveValue(forKey key: String, domain: String) -> Bool
    func setValue(_ value: Bool?, forKey key: String, domain: String)
}

public struct CFAppPreferenceBackend: AppPreferenceBackend {
    public init() {}

    public func storedValue(forKey key: String, domain: String) -> Bool? {
        CFPreferencesCopyValue(
            key as CFString,
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? Bool
    }

    public func effectiveValue(forKey key: String, domain: String) -> Bool {
        CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Bool ?? false
    }

    public func setValue(_ value: Bool?, forKey key: String, domain: String) {
        CFPreferencesSetValue(
            key as CFString,
            value.map { $0 as CFBoolean },
            domain as CFString,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}

/// Chooses whether the menu bar stays visible while one game is in macOS fullscreen.
///
/// This is the per-app form of System Settings → Menu Bar → "Automatically hide and show the menu bar".
/// Only the game's own domain is touched, only when it would otherwise behave differently, and the earlier
/// value returns when the game's last session ends. The journal is written first, so a crash is undone on
/// the next start.
public final class FullscreenMenuBarPreference: @unchecked Sendable {
    public static let key = "AppleMenuBarVisibleInFullscreen"
    public static let journalKey = "works.lar.games.fullscreenMenuBarJournal"
    /// Info.plist identifier embedded in the Wine loader, which Windows games use for their preferences.
    public static let wineDomain = "org.winehq.wine"

    struct JournalEntry: Codable, Equatable {
        var originalValue: Bool?
        var sessionIDs: Set<String>
    }

    private let backend: any AppPreferenceBackend
    private let journalStore: UserDefaults
    private let lock = NSLock()

    public init(backend: any AppPreferenceBackend = CFAppPreferenceBackend(), journalStore: UserDefaults = .standard) {
        self.backend = backend
        self.journalStore = journalStore
    }

    /// The menu bar state a display mode asks for, or `nil` when the mode does not use fullscreen.
    public static func menuBarVisible(for policy: DisplayPolicy) -> Bool? {
        switch policy {
        case .desktopWindow: return nil
        case .fullscreenWithMenuBar: return true
        case .couchFullscreen, .entireScreen: return false
        }
    }

    /// The preference domain the launched game reads.
    public static func domain(for plan: LaunchPlan) -> String? {
        if plan.runnerID == .windowsProton { return wineDomain }
        if let bundleID = plan.trackedBundleID, !bundleID.isEmpty { return bundleID }
        switch plan.action {
        case let .spawnProcess(executableURL, _, _, _):
            return enclosingAppDomain(of: executableURL)
        case let .openApplication(bundleURL, _, _):
            return enclosingAppDomain(of: bundleURL)
        case .openURL:
            guard let path = plan.trackedExecutablePath, !path.isEmpty else { return nil }
            return enclosingAppDomain(of: URL(fileURLWithPath: path))
        }
    }

    /// Some games, such as Hades, have no bundle identifier. macOS files their preferences under the
    /// executable's name instead.
    static func enclosingAppDomain(of url: URL) -> String? {
        var current = url.standardizedFileURL
        while current.path != "/" {
            if current.pathExtension.lowercased() == "app" {
                let plistURL = current.appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: plistURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { return nil }
                return [plist["CFBundleIdentifier"], plist["CFBundleExecutable"]]
                    .compactMap { $0 as? String }
                    .first { !$0.isEmpty }
            }
            current = current.deletingLastPathComponent()
        }
        return nil
    }

    public func begin(sessionID: String, domain: String, menuBarVisible: Bool) {
        lock.withLock {
            var journal = loadJournal()
            guard journal[domain] != nil || backend.effectiveValue(forKey: Self.key, domain: domain) != menuBarVisible else {
                return
            }
            var entry = journal[domain] ?? JournalEntry(
                originalValue: backend.storedValue(forKey: Self.key, domain: domain),
                sessionIDs: []
            )
            entry.sessionIDs.insert(sessionID)
            journal[domain] = entry
            saveJournal(journal)
            backend.setValue(menuBarVisible, forKey: Self.key, domain: domain)
        }
    }

    public func end(sessionID: String) {
        lock.withLock {
            restoreEntries { $0.subtracting([sessionID]) }
        }
    }

    /// Undoes changes left behind by sessions that are no longer running.
    public func restoreAbandoned(liveSessionIDs: Set<String>) {
        lock.withLock {
            restoreEntries { $0.intersection(liveSessionIDs) }
        }
    }

    private func restoreEntries(keeping remaining: (Set<String>) -> Set<String>) {
        var journal = loadJournal()
        for (domain, entry) in journal {
            let sessions = remaining(entry.sessionIDs)
            if sessions.isEmpty {
                backend.setValue(entry.originalValue, forKey: Self.key, domain: domain)
                journal[domain] = nil
            } else {
                journal[domain]?.sessionIDs = sessions
            }
        }
        saveJournal(journal)
    }

    private func loadJournal() -> [String: JournalEntry] {
        guard let data = journalStore.data(forKey: Self.journalKey) else { return [:] }
        return (try? JSONDecoder().decode([String: JournalEntry].self, from: data)) ?? [:]
    }

    private func saveJournal(_ journal: [String: JournalEntry]) {
        if journal.isEmpty {
            journalStore.removeObject(forKey: Self.journalKey)
        } else if let data = try? JSONEncoder().encode(journal) {
            journalStore.set(data, forKey: Self.journalKey)
        }
    }
}

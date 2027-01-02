import Foundation
import Observation

/// How games and Couch Mode take over the screen. Saved per Mac.
@MainActor
@Observable
final class PresentationSettings {
    nonisolated static let seamlessLaunchKey = "works.lar.games.seamlessLaunch"
    private static let windowControlKey = "works.lar.games.windowControl"
    private static let couchFullScreenKey = "works.lar.games.couchFullScreen"
    private static let startInCouchModeKey = "works.lar.games.startInCouchMode"
    private static let askedForWindowControlKey = "works.lar.games.askedForWindowControl"

    /// Covers the desktop and Steam while a game starts, and returns to Lar Games when it ends.
    var seamlessLaunch: Bool { didSet { save(seamlessLaunch, Self.seamlessLaunchKey) } }
    /// Arranges game windows to match the display mode. Needs Accessibility permission.
    var windowControl: Bool { didSet { save(windowControl, Self.windowControlKey) } }
    var couchModeEntersFullScreen: Bool { didSet { save(couchModeEntersFullScreen, Self.couchFullScreenKey) } }
    var startsInCouchMode: Bool { didSet { save(startsInCouchMode, Self.startInCouchModeKey) } }
    var hasAskedForWindowControl: Bool { didSet { save(hasAskedForWindowControl, Self.askedForWindowControlKey) } }

    /// Live Accessibility state, refreshed when Lar Games becomes active.
    private(set) var isWindowControlGranted: Bool

    private let store: UserDefaults?

    /// Pass `nil` for previews, which must not touch saved settings.
    init(store: UserDefaults?) {
        self.store = store
        seamlessLaunch = Self.load(Self.seamlessLaunchKey, from: store, default: true)
        windowControl = Self.load(Self.windowControlKey, from: store, default: true)
        couchModeEntersFullScreen = Self.load(Self.couchFullScreenKey, from: store, default: false)
        startsInCouchMode = Self.load(Self.startInCouchModeKey, from: store, default: false)
        hasAskedForWindowControl = Self.load(Self.askedForWindowControlKey, from: store, default: false)
        isWindowControlGranted = store != nil && WindowControlPermission.isGranted
    }

    var canControlWindows: Bool { windowControl && isWindowControlGranted }

    func refreshPermission() {
        guard store != nil else { return }
        let granted = WindowControlPermission.isGranted
        if granted != isWindowControlGranted { isWindowControlGranted = granted }
    }

    /// Readable off the main actor by the workspace bridge.
    nonisolated static var isSeamlessLaunchEnabled: Bool {
        load(seamlessLaunchKey, from: .standard, default: true)
    }

    private nonisolated static func load(_ key: String, from store: UserDefaults?, default fallback: Bool) -> Bool {
        store?.object(forKey: key) as? Bool ?? fallback
    }

    private func save(_ value: Bool, _ key: String) {
        store?.set(value, forKey: key)
    }
}

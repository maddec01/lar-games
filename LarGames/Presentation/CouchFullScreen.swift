import AppKit
import LarGamesCore

/// Takes the library window in and out of macOS fullscreen together with Couch Mode.
@MainActor
final class CouchFullScreen {
    private var enteredForCouchMode = false

    init() {
        // Left behind only if Lar Games quit while Couch Mode was fullscreen.
        UserDefaults.standard.removeObject(forKey: FullscreenMenuBarPreference.key)
    }

    func couchModeChanged(isActive: Bool, entersFullScreen: Bool, window: NSWindow?) {
        guard let window else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if isActive {
            guard entersFullScreen, !isFullScreen else { return }
            enteredForCouchMode = true
            // Couch Mode has no menu bar, even when the Mac keeps it visible in fullscreen.
            UserDefaults.standard.set(false, forKey: FullscreenMenuBarPreference.key)
            window.collectionBehavior.insert(.fullScreenPrimary)
            window.toggleFullScreen(nil)
        } else if enteredForCouchMode {
            enteredForCouchMode = false
            UserDefaults.standard.removeObject(forKey: FullscreenMenuBarPreference.key)
            if isFullScreen { window.toggleFullScreen(nil) }
        }
    }
}

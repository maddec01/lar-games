import AppKit
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var updaterController: SPUStandardUpdaterController?
    private let autoUpdatesDefaultsKey = "works.lar.games.automaticallyChecksForUpdates"

    var hasConfiguredUpdaterKey: Bool {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else {
            return false
        }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var automaticallyChecksForUpdates: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoUpdatesDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: autoUpdatesDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoUpdatesDefaultsKey)
            guard hasConfiguredUpdaterKey else { return }
            updaterController?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureUpdater()
    }

    private func configureUpdater() {
        let shouldStart = hasConfiguredUpdaterKey
        let updater = SPUStandardUpdaterController(
            startingUpdater: shouldStart,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        if shouldStart {
            updater.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
        updaterController = updater
    }

    @objc func checkForUpdates(_ sender: Any? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        guard hasConfiguredUpdaterKey, let updaterController else {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Updates Unavailable in Unsigned Builds"
            alert.informativeText = "Automatic updates are enabled in signed Lar Games releases."
            alert.runModal()
            return
        }
        updaterController.checkForUpdates(sender)
    }
}

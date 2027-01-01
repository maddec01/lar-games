import AppKit
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var updaterController: SPUStandardUpdaterController?
    var onBeforeTerminate: (() async -> Void)?

    var hasConfiguredUpdaterKey: Bool {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else {
            return false
        }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Directly backed by Sparkle's own `SUEnableAutomaticChecks` preference so there is
    /// a single source of truth without desyncing across restarts.
    var automaticallyChecksForUpdates: Bool {
        get {
            guard hasConfiguredUpdaterKey else { return false }
            return updaterController?.updater.automaticallyChecksForUpdates ?? false
        }
        set {
            guard hasConfiguredUpdaterKey else { return }
            updaterController?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureUpdater()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let onBeforeTerminate else { return .terminateNow }
        Task { @MainActor in
            await onBeforeTerminate()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func configureUpdater() {
        let updater = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        updaterController = updater
        if hasConfiguredUpdaterKey {
            updater.startUpdater()
        }
    }

    @objc func checkForUpdates(_ sender: Any? = nil) {
        NSApp.activate()
        guard hasConfiguredUpdaterKey, let updaterController else {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "Updates Unavailable"
            alert.informativeText = "This is a development build. Download an official release to get automatic updates."
            alert.runModal()
            return
        }
        updaterController.checkForUpdates(sender)
    }
}

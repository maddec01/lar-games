import AppKit
import Foundation
import LarGamesCore

/// Real AppKit `NSWorkspace` bridge for `ProcessSessionMonitor` (strictly event-driven, zero polling).
final class WorkspaceSessionBridgeImpl: WorkspaceSessionBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [NSObjectProtocol] = []
    private var volumeMountToken: NSObjectProtocol?

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        lock.withLock {
            for token in tokens {
                center.removeObserver(token)
            }
            tokens.removeAll()
            if let volumeMountToken {
                center.removeObserver(volumeMountToken)
                self.volumeMountToken = nil
            }
        }
    }

    func openURL(_ url: URL) async -> Bool {
        if url.scheme == "steam", url.host() == "rungameid", PresentationSettings.isSeamlessLaunchEnabled,
           await openQuietly(url) {
            return true
        }
        return await MainActor.run {
            NSWorkspace.shared.open(url)
        }
    }

    /// Hands a game to Steam without bringing Steam forward. `-silent` is Steam's own option for starting
    /// without its window, and has no effect when Steam is already running.
    private func openQuietly(_ url: URL) async -> Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: url) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.arguments = ["-silent"]
        return (try? await NSWorkspace.shared.open([url], withApplicationAt: handler, configuration: config)) != nil
    }

    func openApplication(
        bundleURL: URL,
        arguments: [String],
        environment: [String: String]
    ) async throws -> Int32? {
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = arguments
        config.environment = environment
        config.activates = true
        let running = try await NSWorkspace.shared.openApplication(at: bundleURL, configuration: config)
        return running.processIdentifier
    }

    func runningApplicationPID(bundleIdentifier: String) async -> Int32? {
        await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                .first(where: { !$0.isTerminated })?
                .processIdentifier
        }
    }

    func installObservers(
        onAppLaunched: @escaping @Sendable (_ bundleID: String?, _ pid: Int32) -> Void,
        onAppTerminated: @escaping @Sendable (_ bundleID: String?, _ pid: Int32) -> Void,
        onSystemWillSleep: @escaping @Sendable (_ at: Date) -> Void,
        onSystemDidWake: @escaping @Sendable (_ at: Date) -> Void
    ) async {
        await MainActor.run {
            let center = NSWorkspace.shared.notificationCenter
            let launchToken = center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: nil
            ) { notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                onAppLaunched(app.bundleIdentifier, app.processIdentifier)
            }

            let termToken = center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: nil
            ) { notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                onAppTerminated(app.bundleIdentifier, app.processIdentifier)
            }

            let sleepToken = center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: nil
            ) { _ in
                onSystemWillSleep(Date())
            }

            let wakeToken = center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: nil
            ) { _ in
                onSystemDidWake(Date())
            }

            lock.withLock {
                for existing in tokens {
                    center.removeObserver(existing)
                }
                tokens = [launchToken, termToken, sleepToken, wakeToken]
            }
        }
    }

    func installVolumeMountObserver(onVolumeMounted: @escaping @Sendable () -> Void) async {
        await MainActor.run {
            let center = NSWorkspace.shared.notificationCenter
            let mountToken = center.addObserver(
                forName: NSWorkspace.didMountNotification,
                object: nil,
                queue: nil
            ) { _ in
                onVolumeMounted()
            }
            lock.withLock {
                if let existing = volumeMountToken {
                    center.removeObserver(existing)
                }
                volumeMountToken = mountToken
            }
        }
    }

    /// Reads the current main screen dimensions and exact menu bar height (never subtracting the Dock).
    @MainActor
    static func currentMainScreenMetrics() -> DisplayScreenMetrics {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return .defaultMacDisplay
        }
        let frame = screen.frame
        let visible = screen.visibleFrame
        let menuBarHeight = max(24, Int(round(frame.maxY - visible.maxY)))
        return DisplayScreenMetrics(
            width: Int(round(frame.width)),
            height: Int(round(frame.height)),
            originX: Int(round(frame.origin.x)),
            originY: Int(round(frame.origin.y)),
            menuBarHeight: menuBarHeight
        )
    }
}

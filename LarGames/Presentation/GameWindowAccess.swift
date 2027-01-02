import AppKit
import ApplicationServices
import LarGamesCore

/// Accessibility permission for arranging game windows. macOS remembers the answer across updates.
@MainActor
enum WindowControlPermission {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the macOS prompt, which links to the matching page in System Settings.
    static func request() {
        // The literal is the documented value of `kAXTrustedCheckOptionPrompt`, a non-Sendable C global.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// A game window as listed by the window server. Needs no permission.
struct OnScreenWindow: Sendable, Equatable {
    let number: Int
    let pid: Int32
    let frame: CGRect

    /// Large enough to be a game. Anything smaller is a message box or a splash.
    var isGameSized: Bool { frame.width >= 320 && frame.height >= 200 }

    /// Small enough that it may only stand in for the real window.
    var isPlaceholderSized: Bool { frame.width * frame.height < 640 * 480 }

    /// Visible windows, front to back. Skips overlays and specks too small to read.
    static func current() -> [OnScreenWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let number = info[kCGWindowNumber as String] as? Int,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let layer = info[kCGWindowLayer as String] as? Int, (0...30).contains(layer),
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0.01,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.width >= 80, frame.height >= 40
            else { return nil }
            return OnScreenWindow(number: number, pid: pid, frame: frame)
        }
    }
}

/// Reads and arranges another app's windows through the public Accessibility API.
/// Calls can block while a game loads, so they always run off the main actor with a short timeout.
enum GameWindowAccess {
    private static let timeout: Float = 1.0

    /// Returns the game's main window, or `nil` when it has none yet or is not responding.
    nonisolated static func snapshot(pid: Int32) async -> GameWindowSnapshot? {
        await offMain {
            guard let window = mainWindow(pid: pid), let frame = frame(of: window) else { return nil }
            return GameWindowSnapshot(
                frame: frame,
                isFullScreen: (value("AXFullScreen", of: window) as? Bool) ?? false,
                hasTitleBar: value(kAXCloseButtonAttribute, of: window) != nil,
                canMove: isSettable(kAXPositionAttribute, of: window),
                canResize: isSettable(kAXSizeAttribute, of: window),
                canFullScreen: isSettable("AXFullScreen", of: window)
            )
        }
    }

    nonisolated static func perform(_ action: GameWindowAction, pid: Int32) async {
        await offMain {
            guard let window = mainWindow(pid: pid) else { return }
            switch action {
            case .leaveAlone:
                break
            case .enterFullScreen:
                AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanTrue)
            case .exitFullScreen:
                AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            case let .setFrame(frame):
                setPosition(frame.origin, of: window)
                setSize(frame.size, of: window)
                setPosition(frame.origin, of: window)
            case let .moveTo(origin):
                setPosition(origin, of: window)
            }
        }
    }

    nonisolated static func bringToFront(pid: Int32) async {
        await offMain {
            let app = application(pid)
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
    }

    // MARK: Accessibility helpers

    private nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    private nonisolated static func application(_ pid: Int32) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    private nonisolated static func mainWindow(pid: Int32) -> AXUIElement? {
        let app = application(pid)
        for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            if let window = element(value(attribute, of: app)) { return window }
        }
        let windows = (value(kAXWindowsAttribute, of: app) as? [AXUIElement]) ?? []
        return windows.max { lhs, rhs in
            let left = frame(of: lhs) ?? .zero, right = frame(of: rhs) ?? .zero
            return left.width * left.height < right.width * right.height
        }
    }

    private nonisolated static func value(_ attribute: String, of element: AXUIElement) -> AnyObject? {
        var result: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private nonisolated static func element(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private nonisolated static func isSettable(_ attribute: String, of element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    private nonisolated static func frame(of window: AXUIElement) -> CGRect? {
        guard let position = value(kAXPositionAttribute, of: window), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(kAXSizeAttribute, of: window), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
        else { return nil }
        return frame
    }

    private nonisolated static func setPosition(_ origin: CGPoint, of window: AXUIElement) {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private nonisolated static func setSize(_ size: CGSize, of window: AXUIElement) {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
}

/// Reports new windows in a running game (for example a launcher opening the real game) without polling.
@MainActor
final class GameWindowObserver {
    private let observer: AXObserver
    private let onChange: @MainActor () -> Void

    init?(pid: Int32, onChange: @escaping @MainActor () -> Void) {
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let owner = Unmanaged<GameWindowObserver>.fromOpaque(context).takeUnretainedValue()
            // The observer's source is on the main run loop.
            MainActor.assumeIsolated { owner.onChange() }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return nil }
        self.observer = created
        self.onChange = onChange
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for notification in [kAXWindowCreatedNotification, kAXMainWindowChangedNotification] {
            AXObserverAddNotification(created, app, notification as CFString, context)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
    }

    /// Must be called before releasing the observer.
    func invalidate() {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }
}

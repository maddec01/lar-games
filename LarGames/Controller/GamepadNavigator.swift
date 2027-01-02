import AppKit
import Foundation
import GameController
import Observation

enum GamepadCommand: Sendable {
    case moveUp
    case moveDown
    case moveLeft
    case moveRight
    case confirm
    case back
    case previousSection
    case nextSection
    case toggleCouchMode
    /// Plays the game in focus at once: X on an Xbox controller, Square on a DualSense.
    case play
    /// Adds the game in focus to favorites: Y on an Xbox controller, Triangle on a DualSense.
    case favorite

    /// Whether holding its key or direction goes on doing it. Anything that acts on a game takes a press of its own.
    var repeats: Bool {
        switch self {
        case .moveUp, .moveDown, .moveLeft, .moveRight: true
        default: false
        }
    }
}

/// The symbols of the connected controller's own buttons, for on-screen hints.
struct GamepadSymbols: Equatable {
    var confirm = "a.circle"
    var back = "b.circle"
    var play = "x.circle"
    var favorite = "y.circle"
    var previousSection = "lb.button.roundedbottom.horizontal"
    var nextSection = "rb.button.roundedbottom.horizontal"
}

/// Event-driven Apple GameController listener supporting DualSense, Xbox, and Nintendo controllers.
/// Uses zero polling timers — subscribes strictly to connection notifications and input callbacks,
/// filters analog deadzone before hopping to `@MainActor`, and routes events exclusively when
/// the main library window is key with no modal sheet attached.
@MainActor
@Observable
final class GamepadNavigator {
    private(set) var connectedControllerNames: [String] = []
    /// Nil without a controller, when hints name keys instead.
    private(set) var symbols: GamepadSymbols?
    var onCommand: ((GamepadCommand) -> Void)?
    /// True while a sheet that the controller itself answers (such as launch preparation) is up.
    var allowsAttachedSheet: (@MainActor () -> Bool)?
    weak var mainWindow: NSWindow?

    /// Repeats a held direction; it exists only while one is held.
    private var repeatTask: Task<Void, Never>?
    private var heldDirection: GamepadCommand?
    /// The direction each stick or pad points in, while it does.
    private var steering: [ObjectIdentifier: GamepadCommand] = [:]
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        let connectObs = center.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshControllers()
            }
        }
        let disconnectObs = center.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // The one that left may be the one holding a direction.
                self?.letGo()
                self?.refreshControllers()
            }
        }
        // In the background the release of a held direction may never arrive.
        let resignObs = center.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.letGo() }
        }
        observers = [connectObs, disconnectObs, resignObs]
        refreshControllers()
    }

    func stop() {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
        hold(nil)
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            pad.dpad.valueChangedHandler = nil
            pad.leftThumbstick.valueChangedHandler = nil
            pad.buttonA.pressedChangedHandler = nil
            pad.buttonB.pressedChangedHandler = nil
            pad.buttonX.pressedChangedHandler = nil
            pad.buttonY.pressedChangedHandler = nil
            pad.leftShoulder.pressedChangedHandler = nil
            pad.rightShoulder.pressedChangedHandler = nil
            pad.buttonMenu.pressedChangedHandler = nil
            pad.buttonHome?.pressedChangedHandler = nil
        }
    }

    private func refreshControllers() {
        let controllers = GCController.controllers()
        connectedControllerNames = controllers.map { $0.vendorName ?? "Game Controller" }
        for controller in controllers {
            bind(controller)
        }
        symbols = (GCController.current ?? controllers.first)?.extendedGamepad.map { pad in
            let fallback = GamepadSymbols()
            return GamepadSymbols(
                confirm: pad.buttonA.sfSymbolsName ?? fallback.confirm,
                back: pad.buttonB.sfSymbolsName ?? fallback.back,
                play: pad.buttonX.sfSymbolsName ?? fallback.play,
                favorite: pad.buttonY.sfSymbolsName ?? fallback.favorite,
                previousSection: pad.leftShoulder.sfSymbolsName ?? fallback.previousSection,
                nextSection: pad.rightShoulder.sfSymbolsName ?? fallback.nextSection
            )
        }
    }

    /// A stick resting off its center goes on reporting, which mustn't let go of a direction held on the other.
    private func steer(_ stick: ObjectIdentifier, _ direction: GamepadCommand?) {
        steering[stick] = direction
        hold(direction ?? steering.values.first)
    }

    private func letGo() {
        steering = [:]
        hold(nil)
    }

    /// Moves once, then again and again after a pause for as long as the direction is held.
    private func hold(_ direction: GamepadCommand?) {
        guard direction != heldDirection else { return }
        heldDirection = direction
        repeatTask?.cancel()
        repeatTask = nil
        guard let direction else { return }
        emit(direction)
        repeatTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            while !Task.isCancelled {
                self?.emit(direction)
                try? await Task.sleep(for: .milliseconds(110))
            }
        }
    }

    private func bind(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }

        for stick in [pad.dpad, pad.leftThumbstick] {
            let id = ObjectIdentifier(stick)
            stick.valueChangedHandler = { [weak self] _, x, y in
                let direction = Self.direction(x: x, y: y)
                Task { @MainActor in self?.steer(id, direction) }
            }
        }

        pad.buttonA.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.confirm) }
        }
        pad.buttonB.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.back) }
        }
        pad.buttonX.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.play) }
        }
        pad.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.favorite) }
        }
        pad.leftShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.previousSection) }
        }
        pad.rightShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.nextSection) }
        }
        pad.buttonMenu.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.toggleCouchMode) }
        }
        pad.buttonHome?.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.toggleCouchMode) }
        }
    }

    private nonisolated static func direction(x: Float, y: Float) -> GamepadCommand? {
        guard max(abs(x), abs(y)) > 0.6 else { return nil }
        if abs(x) >= abs(y) { return x < 0 ? .moveLeft : .moveRight }
        return y > 0 ? .moveUp : .moveDown
    }

    private func emit(_ command: GamepadCommand) {
        // While a game starts from a fullscreen library, the launch screen is a window of its own.
        if NSApp.isActive, let stage = NSApp.keyWindow as? GameStageWindow {
            if command == .back { stage.onCancel() }
            return
        }
        // Accept gamepad input ONLY when the app is active, the main library window is key
        // (never Settings, whose title follows the active tab), and either no sheet is attached
        // or the attached sheet explicitly handles controller commands.
        guard NSApp.isActive, let keyWindow = NSApp.keyWindow else { return }
        let targetWindow = keyWindow.sheetParent ?? keyWindow
        if keyWindow.sheetParent != nil || targetWindow.attachedSheet != nil {
            guard allowsAttachedSheet?() == true else { return }
        }

        if let mainWindow {
            guard targetWindow === mainWindow else { return }
        } else {
            let identifier = targetWindow.identifier?.rawValue ?? ""
            guard identifier == "main" || identifier.hasPrefix("main-") else { return }
        }
        onCommand?(command)
    }
}

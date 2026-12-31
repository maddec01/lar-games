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
}

/// Event-driven Apple GameController listener supporting DualSense, Xbox, and Nintendo controllers.
/// Uses zero polling timers — subscribes strictly to connection notifications and input callbacks,
/// filters analog deadzone before hopping to `@MainActor`, and routes events exclusively when
/// the main library window is key with no modal sheet attached.
@MainActor
@Observable
final class GamepadNavigator {
    private(set) var connectedControllerNames: [String] = []
    var onCommand: ((GamepadCommand) -> Void)?
    weak var mainWindow: NSWindow?

    private var lastStickEventTime: TimeInterval = 0
    private let stickDebounceInterval: TimeInterval = 0.22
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
                self?.refreshControllers()
            }
        }
        observers = [connectObs, disconnectObs]
        refreshControllers()
    }

    func stop() {
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
        for controller in GCController.controllers() {
            guard let pad = controller.extendedGamepad else { continue }
            pad.dpad.up.pressedChangedHandler = nil
            pad.dpad.down.pressedChangedHandler = nil
            pad.dpad.left.pressedChangedHandler = nil
            pad.dpad.right.pressedChangedHandler = nil
            pad.leftThumbstick.valueChangedHandler = nil
            pad.buttonA.pressedChangedHandler = nil
            pad.buttonB.pressedChangedHandler = nil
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
    }

    private func bind(_ controller: GCController) {
        guard let pad = controller.extendedGamepad else { return }

        pad.dpad.left.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.moveLeft) }
        }
        pad.dpad.right.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.moveRight) }
        }
        pad.dpad.up.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.moveUp) }
        }
        pad.dpad.down.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor in self?.emit(.moveDown) }
        }

        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            guard abs(x) > 0.7 || abs(y) > 0.7 else { return }
            let command: GamepadCommand
            if abs(x) >= abs(y) {
                command = x < 0 ? .moveLeft : .moveRight
            } else {
                command = y > 0 ? .moveUp : .moveDown
            }
            Task { @MainActor in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.lastStickEventTime >= self.stickDebounceInterval else { return }
                self.lastStickEventTime = now
                self.emit(command)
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

    private func emit(_ command: GamepadCommand) {
        // Accept gamepad input ONLY when the app is active, the main library window is key
        // (never Settings, whose title follows the active tab), and no modal sheet is attached.
        guard NSApp.isActive,
              let keyWindow = NSApp.keyWindow,
              keyWindow.attachedSheet == nil
        else { return }

        if let mainWindow {
            guard keyWindow === mainWindow else { return }
        } else {
            let identifier = keyWindow.identifier?.rawValue ?? ""
            guard identifier == "main" || identifier.hasPrefix("main-") else { return }
        }
        onCommand?(command)
    }
}

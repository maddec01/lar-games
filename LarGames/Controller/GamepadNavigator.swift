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
/// Uses zero polling timers — subscribes strictly to connection notifications and input callbacks.
@MainActor
@Observable
final class GamepadNavigator {
    private(set) var connectedControllerNames: [String] = []
    var onCommand: ((GamepadCommand) -> Void)?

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
            controller.extendedGamepad?.dpad.valueChangedHandler = nil
            controller.extendedGamepad?.leftThumbstick.valueChangedHandler = nil
            controller.extendedGamepad?.buttonA.pressedChangedHandler = nil
            controller.extendedGamepad?.buttonB.pressedChangedHandler = nil
            controller.extendedGamepad?.leftShoulder.pressedChangedHandler = nil
            controller.extendedGamepad?.rightShoulder.pressedChangedHandler = nil
            controller.extendedGamepad?.buttonMenu.pressedChangedHandler = nil
            controller.extendedGamepad?.buttonHome?.pressedChangedHandler = nil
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

        pad.dpad.valueChangedHandler = { [weak self] _, x, y in
            Task { @MainActor in
                if x < -0.5 { self?.emit(.moveLeft) }
                else if x > 0.5 { self?.emit(.moveRight) }
                else if y > 0.5 { self?.emit(.moveUp) }
                else if y < -0.5 { self?.emit(.moveDown) }
            }
        }

        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            Task { @MainActor in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.lastStickEventTime >= self.stickDebounceInterval else { return }
                if x < -0.7 {
                    self.lastStickEventTime = now
                    self.emit(.moveLeft)
                } else if x > 0.7 {
                    self.lastStickEventTime = now
                    self.emit(.moveRight)
                } else if y > 0.7 {
                    self.lastStickEventTime = now
                    self.emit(.moveUp)
                } else if y < -0.7 {
                    self.lastStickEventTime = now
                    self.emit(.moveDown)
                }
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
        onCommand?(command)
    }
}

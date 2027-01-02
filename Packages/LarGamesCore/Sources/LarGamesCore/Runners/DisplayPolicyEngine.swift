import Foundation

/// Pure screen geometry value passed from AppKit (`NSScreen.main`) into `DisplayPolicyEngine`
/// so display sizing stays unit-testable without requiring a live display server.
public struct DisplayScreenMetrics: Sendable, Equatable {
    public let width: Int
    public let height: Int
    public let originX: Int
    public let originY: Int
    public let menuBarHeight: Int

    public init(width: Int, height: Int, originX: Int = 0, originY: Int = 0, menuBarHeight: Int = 37) {
        self.width = max(640, width)
        self.height = max(480, height)
        self.originX = originX
        self.originY = originY
        self.menuBarHeight = max(0, min(menuBarHeight, height / 4))
    }

    /// Frame filling the display directly below the macOS menu bar (`screen.frame` minus menu bar height,
    /// distinct from `visibleFrame` which also excludes the Dock).
    public var belowMenuBarFrame: (x: Int, y: Int, width: Int, height: Int) {
        (originX, originY + menuBarHeight, width, max(400, height - menuBarHeight))
    }

    public static let defaultMacDisplay = DisplayScreenMetrics(width: 1512, height: 982, originX: 0, originY: 0, menuBarHeight: 37)
}

public struct ResolvedDisplayPolicy: Sendable, Equatable {
    public let requested: DisplayPolicy
    public let effective: DisplayPolicy
    public let support: DisplayPolicySupport
    public let note: String?

    public init(
        requested: DisplayPolicy,
        effective: DisplayPolicy,
        support: DisplayPolicySupport,
        note: String?
    ) {
        self.requested = requested
        self.effective = effective
        self.support = support
        self.note = note
    }
}

/// Honest Runner × DisplayPolicy capability matrix (`docs/ARCHITECTURE.md` §4).
/// Never over-promises borderless menu-bar fullscreen when an upstream emulator or native app enters
/// its own macOS fullscreen Space or exposes only windowed vs fullscreen flags.
public enum DisplayPolicyEngine: Sendable {
    public static func support(for policy: DisplayPolicy, runnerID: RunnerID) -> DisplayPolicySupport {
        switch (runnerID, policy) {
        // macOS keeps its own fullscreen below the camera, so covering it is up to each game.
        // PPSSPP does it through SDL; the other runners fall back to fullscreen below the camera.
        case (.ppsspp, .entireScreen):
            return .supported
        case (_, .entireScreen):
            return .approximate

        case (.retroArch, .desktopWindow), (.retroArch, .fullscreenWithMenuBar), (.retroArch, .couchFullscreen):
            return .supported

        case (.dolphin, .desktopWindow), (.dolphin, .couchFullscreen):
            return .supported
        case (.dolphin, .fullscreenWithMenuBar):
            return .approximate

        case (.ppsspp, .desktopWindow), (.ppsspp, .couchFullscreen):
            return .supported
        case (.ppsspp, .fullscreenWithMenuBar):
            return .approximate

        case (.windowsProton, .desktopWindow), (.windowsProton, .fullscreenWithMenuBar), (.windowsProton, .couchFullscreen):
            return .approximate

        case (.nativeMacOS, .desktopWindow), (.nativeMacOS, .fullscreenWithMenuBar), (.nativeMacOS, .couchFullscreen):
            return .approximate

        case (_, .couchFullscreen):
            if let spec = EmulatorSuggestionCatalog.suggestion(for: runnerID)?.launchSpec,
               spec.fullscreenFlag != nil {
                return .supported
            }
            return .approximate

        case (_, .desktopWindow), (_, .fullscreenWithMenuBar):
            return .approximate
        }
    }

    /// - Parameter windowControl: `true` when Lar Games may arrange game windows through Accessibility.
    public static func resolve(
        requested: DisplayPolicy,
        runnerID: RunnerID,
        windowControl: Bool = false
    ) -> ResolvedDisplayPolicy {
        let supportLevel = support(for: requested, runnerID: runnerID)
        let note: String?
        let effective: DisplayPolicy

        switch (runnerID, requested) {
        case (.ppsspp, .entireScreen):
            effective = .entireScreen
            note = nil
        case (.windowsProton, .entireScreen):
            effective = .entireScreen
            note = "Choose Borderless or Fullscreen in the game's own settings to cover the area beside the camera. Otherwise the picture sits below it."
        case (.nativeMacOS, .entireScreen):
            effective = .entireScreen
            note = "Some Mac games can't draw beside the camera. Those open in fullscreen just below it."
        case (_, .entireScreen):
            effective = .couchFullscreen
            note = "This emulator can't draw beside the camera, so the picture sits below it."
        case (.retroArch, .fullscreenWithMenuBar):
            effective = .fullscreenWithMenuBar
            note = nil
        case (.dolphin, .fullscreenWithMenuBar), (.ppsspp, .fullscreenWithMenuBar):
            effective = .fullscreenWithMenuBar
            note = windowControl
                ? "Opens in fullscreen with the macOS menu bar kept visible."
                : "Opens a desktop window sized to fill the screen below the macOS menu bar."
        case (.windowsProton, .fullscreenWithMenuBar):
            effective = requested
            note = windowControl
                ? "Choose Windowed in the game's own settings. Lar Games then fills the screen below the menu bar."
                : "Windows games manage their own display mode. Adjust windowed or fullscreen settings in-game if needed."
        case (.windowsProton, _):
            effective = requested
            note = windowControl
                ? "Lar Games arranges the game's window. A few games still choose their own size."
                : "Windows games manage their own display mode. Adjust windowed or fullscreen settings in-game if needed."
        case (.nativeMacOS, _):
            effective = requested
            note = windowControl
                ? "Lar Games arranges the game's window. A few games still choose their own size."
                : "Native macOS games manage their own display mode. Adjust window or fullscreen settings in-game if needed."
        case (.retroArch, _), (.dolphin, _), (.ppsspp, _):
            effective = requested
            note = nil
        default:
            switch requested {
            case .desktopWindow:
                effective = .desktopWindow
                note = "Opens in \(runnerID.displayName)'s windowed mode."
            case .fullscreenWithMenuBar:
                effective = windowControl ? .fullscreenWithMenuBar : .desktopWindow
                note = windowControl
                    ? "Opens in fullscreen with the macOS menu bar kept visible."
                    : "\(runnerID.displayName) manages its own window bounds; launching windowed so the macOS menu bar stays reachable."
            case .couchFullscreen, .entireScreen:
                effective = .couchFullscreen
                note = supportLevel == .supported || windowControl
                    ? nil
                    : "\(runnerID.displayName) manages fullscreen inside its own settings."
            }
        }

        return ResolvedDisplayPolicy(
            requested: requested,
            effective: effective,
            support: supportLevel,
            note: note
        )
    }
}

extension DisplayPolicy {
    /// `true` for modes that ask an emulator to start in its own fullscreen.
    var startsFullscreen: Bool {
        self == .couchFullscreen || self == .entireScreen
    }

    /// How an emulator should start. With window control it opens in a window and Lar Games takes it
    /// fullscreen: entering fullscreen during startup, before the app is active, can leave the menu bar and
    /// title bar stuck open.
    func startPolicy(windowControl: Bool) -> DisplayPolicy {
        windowControl && startsFullscreen ? .desktopWindow : self
    }

    /// SDL's documented switch from a fullscreen Space, which stays below the camera, to a window that
    /// covers the whole display.
    var sdlEnvironment: [String: String] {
        self == .entireScreen ? ["SDL_VIDEO_MAC_FULLSCREEN_SPACES": "0"] : [:]
    }
}

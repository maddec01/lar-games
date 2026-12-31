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
        case (.retroArch, .desktopWindow), (.retroArch, .couchFullscreen):
            return .supported
        case (.retroArch, .fullscreenWithMenuBar):
            return .approximate

        case (.dolphin, .desktopWindow), (.dolphin, .couchFullscreen):
            return .supported
        case (.dolphin, .fullscreenWithMenuBar):
            return .approximate

        case (.ppsspp, .desktopWindow), (.ppsspp, .couchFullscreen):
            return .supported
        case (.ppsspp, .fullscreenWithMenuBar):
            return .approximate

        case (.windowsProton, .desktopWindow), (.windowsProton, .couchFullscreen):
            return .supported
        case (.windowsProton, .fullscreenWithMenuBar):
            return .approximate

        case (.nativeMacOS, .desktopWindow):
            return .supported
        case (.nativeMacOS, .fullscreenWithMenuBar), (.nativeMacOS, .couchFullscreen):
            return .approximate

        case (.switchMetal, .desktopWindow), (.switchMetal, .couchFullscreen):
            return .supported
        case (.switchMetal, .fullscreenWithMenuBar):
            return .approximate
        }
    }

    public static func resolve(requested: DisplayPolicy, runnerID: RunnerID) -> ResolvedDisplayPolicy {
        let supportLevel = support(for: requested, runnerID: runnerID)
        let note: String?
        let effective: DisplayPolicy

        switch (runnerID, requested) {
        case (.retroArch, .fullscreenWithMenuBar):
            effective = .fullscreenWithMenuBar
            note = "Approximate: opens maximized in a desktop window below the macOS menu bar (RetroArch native fullscreen enters a separate macOS Space)."
        case (.dolphin, .fullscreenWithMenuBar):
            effective = .fullscreenWithMenuBar
            note = "Approximate: opens in a sized desktop window below the macOS menu bar (Qt fullscreen enters a separate macOS Space)."
        case (.ppsspp, .fullscreenWithMenuBar):
            effective = .desktopWindow
            note = "Approximate: PPSSPP CLI supports windowed or edge-to-edge fullscreen; opening windowed so the menu bar stays reachable."
        case (.windowsProton, .fullscreenWithMenuBar):
            effective = .fullscreenWithMenuBar
            note = "Approximate: sizes a borderless/windowed frame below the macOS menu bar via the ARM64 Wine runtime."
        case (.nativeMacOS, .fullscreenWithMenuBar):
            effective = .fullscreenWithMenuBar
            note = "Approximate: macOS games control their own windowing; Lar Games requests windowed presentation below the menu bar."
        case (.nativeMacOS, .couchFullscreen):
            effective = .couchFullscreen
            note = "Approximate: macOS games control their own fullscreen mode; toggle in-game if needed."
        case (.switchMetal, .fullscreenWithMenuBar):
            effective = .desktopWindow
            note = "Approximate: Switch emulators support windowed or fullscreen; opening windowed so the menu bar stays reachable."
        default:
            effective = requested
            note = nil
        }

        return ResolvedDisplayPolicy(
            requested: requested,
            effective: effective,
            support: supportLevel,
            note: note
        )
    }
}

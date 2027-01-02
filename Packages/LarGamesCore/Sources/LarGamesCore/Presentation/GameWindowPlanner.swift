import CoreGraphics
import Foundation

/// Display geometry in the top-left-origin global space shared by Accessibility and `CGWindowList`.
public struct GameDisplayGeometry: Sendable, Equatable {
    /// The whole panel, including the strip beside a camera notch.
    public let fullFrame: CGRect
    /// The area below the menu bar. Deliberately ignores the Dock.
    public let belowMenuBarFrame: CGRect

    public init(fullFrame: CGRect, menuBarHeight: CGFloat) {
        self.fullFrame = fullFrame
        let inset = min(max(0, menuBarHeight), fullFrame.height / 4)
        self.belowMenuBarFrame = CGRect(
            x: fullFrame.minX,
            y: fullFrame.minY + inset,
            width: fullFrame.width,
            height: fullFrame.height - inset
        )
    }
}

/// What macOS reports about a game's window and which of its attributes may be changed.
public struct GameWindowSnapshot: Sendable, Equatable {
    public let frame: CGRect
    public let isFullScreen: Bool
    public let hasTitleBar: Bool
    public let canMove: Bool
    public let canResize: Bool
    public let canFullScreen: Bool

    public init(
        frame: CGRect,
        isFullScreen: Bool,
        hasTitleBar: Bool,
        canMove: Bool,
        canResize: Bool,
        canFullScreen: Bool
    ) {
        self.frame = frame
        self.isFullScreen = isFullScreen
        self.hasTitleBar = hasTitleBar
        self.canMove = canMove
        self.canResize = canResize
        self.canFullScreen = canFullScreen
    }
}

public enum GameWindowAction: Sendable, Equatable {
    /// Already presented as requested, or the game owns its presentation and must be left alone.
    case leaveAlone
    case enterFullScreen
    case exitFullScreen
    case setFrame(CGRect)
    case moveTo(CGPoint)
}

/// Decides how to bring a game's window to the chosen display mode using only public window attributes.
///
/// The three fullscreen modes all use macOS's own fullscreen whenever the game supports it, because that
/// is the only public way to remove another app's title bar. Whether the menu bar stays visible there is
/// decided by `FullscreenMenuBarPreference`, not by geometry: macOS never lets a titled window sit
/// underneath the menu bar.
///
/// The window is never resized on the way into fullscreen. Wine keeps the earlier client size and would
/// leave a black band the height of the title bar.
public enum GameWindowPlanner: Sendable {
    static let tolerance: CGFloat = 2

    public static func action(
        for policy: DisplayPolicy,
        window: GameWindowSnapshot,
        display: GameDisplayGeometry
    ) -> GameWindowAction {
        if policy == .desktopWindow {
            if window.isFullScreen { return window.canFullScreen ? .exitFullScreen : .leaveAlone }
            return bringOntoScreen(window, display: display)
        }
        if window.isFullScreen || matches(window.frame, display.fullFrame) {
            return .leaveAlone
        }
        if !window.hasTitleBar, matches(window.frame, display.belowMenuBarFrame) {
            return .leaveAlone
        }
        if window.canFullScreen {
            return .enterFullScreen
        }
        let area = display.belowMenuBarFrame
        if window.canResize && window.canMove {
            return matches(window.frame, area) ? .leaveAlone : .setFrame(area)
        }
        if window.canMove {
            let origin = centeredOrigin(for: window.frame.size, in: area)
            let isCentered = abs(window.frame.minX - origin.x) <= tolerance
                && abs(window.frame.minY - origin.y) <= tolerance
            return isCentered ? .leaveAlone : .moveTo(origin)
        }
        return .leaveAlone
    }

    /// `true` when desktop would show around the game, so a black backdrop belongs behind it.
    public static func needsBackdrop(
        for policy: DisplayPolicy,
        window: GameWindowSnapshot,
        display: GameDisplayGeometry
    ) -> Bool {
        guard policy != .desktopWindow, !window.isFullScreen else { return false }
        return !matches(window.frame, display.fullFrame)
    }

    /// Some games open a desktop window that hangs off the display, with no way to see or resize the rest.
    private static func bringOntoScreen(
        _ window: GameWindowSnapshot,
        display: GameDisplayGeometry
    ) -> GameWindowAction {
        let area = display.belowMenuBarFrame
        let frame = window.frame
        // Borderless windows are placed by the game, and windows on another display are left there.
        guard window.hasTitleBar, window.canMove,
              display.fullFrame.contains(frame.origin),
              !area.insetBy(dx: -tolerance, dy: -tolerance).contains(frame)
        else { return .leaveAlone }
        let fits = frame.width <= area.width + tolerance && frame.height <= area.height + tolerance
        if !fits, window.canResize {
            let size = CGSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
            return .setFrame(CGRect(origin: centeredOrigin(for: size, in: area), size: size))
        }
        let origin = centeredOrigin(for: frame.size, in: area)
        let isThere = abs(frame.minX - origin.x) <= tolerance && abs(frame.minY - origin.y) <= tolerance
        return isThere ? .leaveAlone : .moveTo(origin)
    }

    static func centeredOrigin(for size: CGSize, in area: CGRect) -> CGPoint {
        CGPoint(
            x: (area.minX + max(0, (area.width - size.width) / 2)).rounded(),
            y: (area.minY + max(0, (area.height - size.height) / 2)).rounded()
        )
    }

    static func matches(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}

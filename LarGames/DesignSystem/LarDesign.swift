import AppKit
import SwiftUI

/// The spacing scale shared with lar-apple's `LarDesignSystem`. Views take every padding and gap from here.
enum LarSpacing {
    static let hairline: CGFloat = 2
    static let compact: CGFloat = 4
    static let related: CGFloat = 8
    static let standard: CGFloat = 12
    static let control: CGFloat = 16
    static let spacious: CGFloat = 24
    static let page: CGFloat = 32
}

/// Sizes and corner radii shared with lar-apple's `LarDesignSystem`.
enum LarMetrics {
    static let cardCornerRadius: CGFloat = 16
    static let controlCornerRadius: CGFloat = 12
    static let smallCornerRadius: CGFloat = 8

    static let sidebarMinimumWidth: CGFloat = 210
    static let sidebarIdealWidth: CGFloat = 250
    static let sidebarMaximumWidth: CGFloat = 320
    static let paneInset: CGFloat = 8
    static let paneCornerRadius: CGFloat = 18

    /// How tall a page's main action and the round buttons beside it stand.
    static let actionHeight: CGFloat = 36
    /// The widest a page of text and rows grows; shelves and grids use the whole window.
    static let readableWidth: CGFloat = 1120
    static let shelfCoverHeight: CGFloat = 212
    static let shelfSpacing: CGFloat = 18

    /// A cover's corner follows its size, so a small thumbnail isn't a pill and a large one isn't square.
    static func artworkCornerRadius(side: CGFloat) -> CGFloat {
        side < 40 ? max(side * 0.18, 3) : min(max(side * 0.06, 8), 16)
    }
}

/// Semantic colors that follow light and dark by themselves, so a view never picks a shade by color scheme.
enum LarColor {
    static let accent = dynamic(light: (0x35, 0x52, 0x92), dark: (0x6F, 0x93, 0xE8))
    static let success = dynamic(light: (0x0F, 0x70, 0x2E), dark: (0x6B, 0xE0, 0x8F))
    static let warning = dynamic(light: (0xA3, 0x4A, 0x00), dark: (0xFF, 0xA9, 0x40))
    static let critical = dynamic(light: (0xC0, 0x1F, 0x1F), dark: (0xFF, 0x6B, 0x6B))
    /// Hardcore achievements and favorites.
    static let gold = dynamic(light: (0x99, 0x5E, 0x00), dark: (0xFA, 0xC7, 0x47))

    static let background = Color(nsColor: .windowBackgroundColor)
    static let surface = dynamicAlpha(light: (0, 0.035), dark: (1, 0.055))
    static let surfaceHovered = dynamicAlpha(light: (0, 0.06), dark: (1, 0.09))
    static let separator = Color.primary.opacity(0.10)
    static let paneFill = Color.primary.opacity(0.05)
    static let track = Color.primary.opacity(0.12)

    private static func dynamic(light: (Int, Int, Int), dark: (Int, Int, Int)) -> Color {
        func make(_ c: (Int, Int, Int)) -> NSColor {
            NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
        }
        return adaptive(light: make(light), dark: make(dark))
    }

    private static func dynamicAlpha(light: (CGFloat, CGFloat), dark: (CGFloat, CGFloat)) -> Color {
        adaptive(light: NSColor(white: light.0, alpha: light.1), dark: NSColor(white: dark.0, alpha: dark.1))
    }

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

enum LarMotion {
    /// Presses, hovers and selections.
    static let quick = Animation.smooth(duration: 0.16)
    /// Content that appears in place.
    static let reveal = Animation.smooth(duration: 0.22)
    /// A page or mode that replaces another.
    static let panel = Animation.smooth(duration: 0.35)
}

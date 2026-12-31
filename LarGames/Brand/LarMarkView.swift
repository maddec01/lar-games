import LarGamesCore
import SwiftUI

/// Renders the exact Lar mark geometry from `lar-brand/brand/SPEC.md` and `lar-brand/tools/build.mjs`.
struct LarMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 100.0
        let ox = rect.minX + (rect.width - 100.0 * scale) / 2.0
        let oy = rect.minY + (rect.height - 100.0 * scale) / 2.0
        let t = LarBrandGeometry.markBarWidth * scale
        let c = LarBrandGeometry.cornerRatio * t
        let size = 100.0 * scale

        var path = Path()
        path.move(to: CGPoint(x: ox, y: oy))
        path.addLine(to: CGPoint(x: ox + t, y: oy))
        path.addLine(to: CGPoint(x: ox + t, y: oy + size - t))
        path.addLine(to: CGPoint(x: ox + size, y: oy + size - t))
        path.addLine(to: CGPoint(x: ox + size, y: oy + size))
        path.addLine(to: CGPoint(x: ox + c, y: oy + size))
        path.addArc(
            center: CGPoint(x: ox + c, y: oy + size - c),
            radius: c,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

struct LarMarkView: View {
    @Environment(\.colorScheme) private var colorScheme
    var size: CGFloat = 20

    private var lColor: Color {
        colorScheme == .dark
            ? Color(red: 0xF4 / 255.0, green: 0xF4 / 255.0, blue: 0xF5 / 255.0)
            : Color(red: 0x0B / 255.0, green: 0x0B / 255.0, blue: 0x0C / 255.0)
    }

    private var blockColor: Color {
        Color(
            red: LarBrandGeometry.accentSRGB.r,
            green: LarBrandGeometry.accentSRGB.g,
            blue: LarBrandGeometry.accentSRGB.b
        )
    }

    var body: some View {
        let scale = size / 100.0
        ZStack(alignment: .topLeading) {
            LarMarkShape()
                .fill(lColor)
            RoundedRectangle(cornerRadius: LarBrandGeometry.markBlockCornerRadius * scale, style: .continuous)
                .fill(blockColor)
                .frame(
                    width: LarBrandGeometry.markBlockSize * scale,
                    height: LarBrandGeometry.markBlockSize * scale
                )
                .offset(x: LarBrandGeometry.markBlockOriginX * scale, y: 0)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Adaptive Lar brand theme helpers preserving the exact Lar cobalt hue (OKLCH 264°).
enum LarTheme {
    /// Exact Lar family accent (#355292) for the mark block, solid buttons, and Light mode highlights.
    static let brandFill = Color(
        red: LarBrandGeometry.accentSRGB.r,
        green: LarBrandGeometry.accentSRGB.g,
        blue: LarBrandGeometry.accentSRGB.b
    )

    /// High-contrast interactive tint on the same cobalt hue (darker in Light mode, luminous in Dark mode).
    static func accent(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0x6F / 255.0, green: 0x93 / 255.0, blue: 0xE8 / 255.0)
            : brandFill
    }
}

/// Lockup: [mark]ar Games, flush with cap height per `lar-brand/brand/SPEC.md`.
struct LarLockupView: View {
    var fontSize: CGFloat = 18

    var body: some View {
        let capHeight = fontSize * 0.705
        HStack(alignment: .firstTextBaseline, spacing: fontSize * LarBrandGeometry.lockupGapEm) {
            LarMarkView(size: capHeight)
                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
            HStack(spacing: fontSize * 0.26) {
                Text("ar")
                    .font(.system(size: fontSize, weight: .bold))
                    .tracking(-0.03 * fontSize)
                Text("Games")
                    .font(.system(size: fontSize, weight: .medium))
                    .tracking(-0.03 * fontSize)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lar Games")
    }
}

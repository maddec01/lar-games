import SwiftUI

extension View {
    /// Punches a minimal 6 pt progress slot out of the bottom of a game cover thumbnail so the real page
    /// background shows through behind a crisp inset progress bar — matching `lar-apple`'s `LarProgress.swift`
    /// (`larArtworkProgress`) with zero offscreen `.compositingGroup()` or `GeometryReader`.
    @ViewBuilder
    func larArtworkProgress(_ progress: Double?, isHovered: Bool = false) -> some View {
        if let progress, progress > 0 {
            self.modifier(LarArtworkPunchedProgressModifier(progress: min(max(progress, 0), 1), isHovered: isHovered))
        } else {
            self
        }
    }
}

private struct LarArtworkPunchedProgressModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    let progress: Double
    let isHovered: Bool

    private let slotInset: CGFloat = 10.5
    private let slotHeight: CGFloat = 6

    private var barInset: CGFloat {
        isHovered ? 1.0 : 1.5
    }

    private var isDarkSurface: Bool {
        colorScheme == .dark
    }

    func body(content: Content) -> some View {
        content
            .clipShape(
                LarArtworkSlotCutoutShape(slotHeight: slotHeight, inset: slotInset),
                style: FillStyle(eoFill: true)
            )
            .overlay(alignment: .bottom) {
                LarArtworkPunchedSlotOverlay(
                    progress: progress,
                    slotHeight: slotHeight,
                    barInset: barInset,
                    inset: slotInset,
                    isDarkSurface: isDarkSurface,
                    isRightToLeft: layoutDirection == .rightToLeft
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: isHovered)
    }
}

/// Vector even-odd clip path that punches a capsule slot out of the bottom of artwork.
private struct LarArtworkSlotCutoutShape: Shape {
    let slotHeight: CGFloat
    let inset: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let slotWidth = rect.width - inset * 2
        guard slotWidth > slotHeight else { return path }
        let slotRect = CGRect(
            x: inset,
            y: rect.height - inset - slotHeight,
            width: slotWidth,
            height: slotHeight
        )
        let radius = slotHeight / 2
        path.addRoundedRect(in: slotRect, cornerSize: CGSize(width: radius, height: radius))
        return path
    }
}

/// Draws the directional wall of the punched slot and the inset progress capsule inside it.
/// On macOS hover only the bar grows (`3 → 4 pt`) while the cut stays still.
private struct LarArtworkPunchedSlotOverlay: View, @MainActor Animatable {
    let progress: Double
    let slotHeight: CGFloat
    var barInset: CGFloat
    let inset: CGFloat
    let isDarkSurface: Bool
    let isRightToLeft: Bool

    var animatableData: CGFloat {
        get { barInset }
        set { barInset = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let slotWidth = size.width - inset * 2
            guard slotWidth > slotHeight else { return }
            let slotRect = CGRect(
                x: inset,
                y: size.height - inset - slotHeight,
                width: slotWidth,
                height: slotHeight
            )
            let slotRadius = slotHeight / 2
            let slotPath = Path(roundedRect: slotRect, cornerRadius: slotRadius)

            var clipped = context
            clipped.clip(to: slotPath)

            if isDarkSurface {
                clipped.stroke(slotPath, with: .color(.white.opacity(0.08)), lineWidth: 1)
                clipped.stroke(
                    Path(roundedRect: slotRect.offsetBy(dx: 0, dy: -0.25), cornerRadius: slotRadius),
                    with: .color(.white.opacity(0.10)),
                    lineWidth: 0.5
                )
            } else {
                clipped.stroke(slotPath, with: .color(.black.opacity(0.08)), lineWidth: 1)
                clipped.stroke(
                    Path(roundedRect: slotRect.offsetBy(dx: 0, dy: 0.25), cornerRadius: slotRadius),
                    with: .color(.black.opacity(0.12)),
                    lineWidth: 0.5
                )
            }

            let fillHeight = max(1, slotHeight - barInset * 2)
            let trackWidth = max(0, slotWidth - barInset * 2)
            guard trackWidth > 0 else { return }
            let fillWidth = min(trackWidth, fillHeight + max(0, trackWidth - fillHeight) * progress)
            let fillX = isRightToLeft ? slotRect.maxX - barInset - fillWidth : slotRect.minX + barInset
            let fillRect = CGRect(x: fillX, y: slotRect.minY + barInset, width: fillWidth, height: fillHeight)
            let fillColor: Color = isDarkSurface ? .white : Color(white: 0.11)
            context.fill(
                Path(roundedRect: fillRect, cornerRadius: fillHeight / 2),
                with: .color(fillColor)
            )
        }
        .frame(height: inset + slotHeight + 2)
    }
}

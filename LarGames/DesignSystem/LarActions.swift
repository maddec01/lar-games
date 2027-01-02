import SwiftUI

/// A page's main action, such as Play: a capsule in the brand's color, the same in a window in front or behind.
struct LarPrimaryActionStyle: ButtonStyle {
    var tint: Color = LarTheme.brandFill
    var height: CGFloat = LarMetrics.actionHeight
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, LarSpacing.spacious)
            .frame(minWidth: 128, minHeight: height)
            .background(tint, in: .capsule)
            .contentShape(.capsule)
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.75 : 1)
    }
}

/// A page's other actions, as tall as the main one: round glass showing only the symbol. Give each a tooltip.
struct LarGlassCircleStyle: ButtonStyle {
    var diameter: CGFloat = LarMetrics.actionHeight
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.headline)
            .frame(width: diameter, height: diameter)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(isEnabled), in: .circle)
            .opacity(!isEnabled ? 0.5 : configuration.isPressed ? 0.7 : 1)
    }
}

/// A card that lifts its fill under the pointer, for cards that open something.
struct LarCardButtonStyle: ButtonStyle {
    var padding: CGFloat = LarSpacing.standard

    func makeBody(configuration: Configuration) -> some View {
        LarCardButton(configuration: configuration, padding: padding)
    }

    private struct LarCardButton: View {
        let configuration: ButtonStyleConfiguration
        let padding: CGFloat
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .padding(padding)
                .background {
                    RoundedRectangle(cornerRadius: LarMetrics.cardCornerRadius, style: .continuous)
                        .fill(isHovered ? LarColor.surfaceHovered : LarColor.surface)
                        .strokeBorder(LarColor.separator, lineWidth: 0.5)
                }
                .contentShape(.rect(cornerRadius: LarMetrics.cardCornerRadius))
                .opacity(configuration.isPressed ? 0.75 : 1)
                .onHover { isHovered = $0 }
                .animation(LarMotion.quick, value: isHovered)
        }
    }
}

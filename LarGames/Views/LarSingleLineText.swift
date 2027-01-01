import SwiftUI
import os

/// Keeps single-line text crisp using a trailing edge-fade when it overflows rather than an ugly mid-word `...`,
/// matching `lar-apple`'s `LarSingleLine` craft.
extension View {
    func larSingleLine() -> some View {
        modifier(LarSingleLineFadeModifier())
    }
}

nonisolated private final class IdealWidthBox: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: CGFloat(0))
    var value: CGFloat {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

private struct LarSingleLineFadeModifier: ViewModifier {
    private static let fadeWidth: CGFloat = 22
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var idealWidth = IdealWidthBox()
    @State private var overflows = false

    func body(content: Content) -> some View {
        let box = idealWidth
        SingleLineClampLayout(layoutDirection: layoutDirection, idealWidth: box) {
            content.lineLimit(1)
        }
        .clipped()
        .onGeometryChange(for: Bool.self) { proxy in
            let available = proxy.size.width
            return available > 0 && box.value > available + 0.5
        } action: { next in
            if next != overflows { overflows = next }
        }
        .mask {
            if overflows {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: Self.fadeWidth)
                }
                .flipsForRightToLeftLayoutDirection(true)
            } else {
                Color.black
            }
        }
    }
}

private struct SingleLineClampLayout: Layout {
    struct Cache {
        var idealSize: CGSize?
    }

    let layoutDirection: LayoutDirection
    let idealWidth: IdealWidthBox

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.idealSize = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = cache.idealSize ?? subview.sizeThatFits(.unspecified)
        cache.idealSize = ideal
        idealWidth.value = ideal.width
        let width = proposal.width.map { min(ideal.width, $0) } ?? ideal.width
        return CGSize(width: width, height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard let subview = subviews.first else { return }
        let ideal = cache.idealSize ?? subview.sizeThatFits(.unspecified)
        cache.idealSize = ideal
        idealWidth.value = ideal.width
        let isRTL = layoutDirection == .rightToLeft
        let point = CGPoint(x: isRTL ? bounds.maxX : bounds.minX, y: bounds.midY)
        subview.place(at: point, anchor: isRTL ? .trailing : .leading, proposal: ProposedViewSize(width: nil, height: bounds.height))
    }
}

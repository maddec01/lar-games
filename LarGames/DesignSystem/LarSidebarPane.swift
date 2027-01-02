import AppKit
import SwiftUI

// The floating glass sidebar of Lar Music and Lar Video, from lar-apple's `LarFloatingPane`.

extension View {
    /// A navigation sidebar's column as a floating, rounded glass pane: the system still lays out, resizes and collapses
    /// the column and keeps the toolbar's items beside it. Beside a page that is dark in every appearance the pane is
    /// dark too, as light glass over its colors is a murk no text reads on.
    func larSidebarPane(isCollapsed: Bool = false, isDark: Bool = false) -> some View {
        background(FloatingPaneConfigurator(isCollapsed: isCollapsed, isDark: isDark))
            .background {
                // Over a plain page the glass alone is the page's own color, so a thin fill lifts the pane off it.
                RoundedRectangle(cornerRadius: LarMetrics.paneCornerRadius, style: .continuous)
                    .fill(LarColor.paneFill)
                    .strokeBorder(LarColor.separator, lineWidth: 0.5)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
    }

    /// A sidebar's list, whose rows draw their own quiet selection and fade out at the pane's foot.
    func larSidebarList() -> some View {
        listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .modifier(SidebarBottomFade())
    }

    /// A section's title in `larSidebarList()`, which stays readable over a page's colors.
    func larSidebarHeader() -> some View {
        foregroundStyle(Color.primary.opacity(0.58))
    }

    /// A row of `larSidebarList()`: its symbol in the accent and its title in the text's color, over a quiet fill while
    /// selected, whether or not the list has the keyboard.
    func larSidebarRow(isSelected: Bool) -> some View {
        labelStyle(LarSidebarLabelStyle(isSelected: isSelected))
            .environment(\.backgroundProminence, .standard)
            .listRowBackground(
                RoundedRectangle(cornerRadius: LarMetrics.smallCornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(isSelected ? 0.11 : 0))
                    .padding(.horizontal, LarSpacing.related)
            )
    }
}

private struct LarSidebarLabelStyle: LabelStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Label {
            configuration.title
                // Set either way: the list leaves a row it deselects in the selected one's weight.
                .fontWeight(isSelected ? .semibold : .regular)
                .foregroundStyle(Color.primary)
                .larSingleLine()
        } icon: {
            configuration.icon.foregroundStyle(LarColor.accent)
        }
    }
}

/// Fades the list's last rows out while more of it is below.
private struct SidebarBottomFade: ViewModifier {
    @State private var fades = true

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY < geometry.contentSize.height - 0.5
            } action: { _, newValue in
                withAnimation(LarMotion.quick) { fades = newValue }
            }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(
                        colors: [.black, .black.opacity(fades ? 0 : 1)], startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 18)
                }
            }
    }
}

/// Shows or hides the sidebar: a bare symbol on the sidebar's own glass.
struct LarSidebarToggle: View {
    @Binding var visibility: NavigationSplitViewVisibility

    var body: some View {
        Button("Hide Sidebar", systemImage: "sidebar.leading") {
            withAnimation { visibility = .detailOnly }
        }
        .tint(.primary)
        .help("Hide Sidebar")
    }
}

private struct FloatingPaneConfigurator: NSViewRepresentable {
    let isCollapsed: Bool
    let isDark: Bool

    func makeNSView(context: Context) -> FloatingPaneView {
        let view = FloatingPaneView(isCollapsed: isCollapsed)
        view.isDark = isDark
        return view
    }

    func updateNSView(_ view: FloatingPaneView, context: Context) {
        view.isDark = isDark
        view.updateCollapsed(isCollapsed)
    }
}

/// Insets and rounds the glass of the split view column it is in. A column without one, as on a system that draws
/// columns otherwise, is left as it is.
private final class FloatingPaneView: NSView {
    var isDark = false { didSet { if isDark != oldValue { float() } } }
    private var isCollapsed: Bool
    private weak var observedColumn: NSView?
    private weak var table: NSTableView?
    private var savedColumnWidth: CGFloat?
    private var needsWidthRestore = false
    private var isRestoringWidth = false

    init(isCollapsed: Bool) {
        self.isCollapsed = isCollapsed
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Only a shape: it never takes a click from the pane's own controls.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        float()
        // The column joins its split view after its content joins the window.
        DispatchQueue.main.async { [weak self] in self?.float() }
    }

    override func layout() {
        super.layout()
        float()
    }

    private func float() {
        guard
            let glass = sequence(first: superview, next: { $0?.superview }).lazy
                .compactMap({ $0 as? NSGlassEffectView }).first,
            let column = glass.superview
        else { return }
        observe(column)

        for constraint in column.constraints {
            let glassLeads = constraint.firstItem === glass && constraint.secondItem === column
            let columnLeads = constraint.firstItem === column && constraint.secondItem === glass
            guard glassLeads || columnLeads,
                let offset = offset(of: constraint.firstAttribute)
            else { continue }
            let constant = glassLeads ? offset : -offset
            if constraint.constant != constant { constraint.constant = constant }
        }
        let appearance: NSAppearance.Name? = isDark ? .darkAqua : nil
        if glass.appearance?.name != appearance { glass.appearance = appearance.flatMap(NSAppearance.init(named:)) }
        if glass.cornerRadius != LarMetrics.paneCornerRadius { glass.cornerRadius = LarMetrics.paneCornerRadius }

        syncSidebarWidth(column)

        // The rows draw their own selection: the system's turns into a solid accent with the keyboard in the list.
        if table == nil { table = Self.table(in: glass) }
        if let table, table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }

        // A flush column's edge: the hairline and the shadow the split view draws along it.
        for edge in column.superview?.subviews ?? []
        where edge !== column && edge.frame.width <= Self.maximumEdgeWidth && edge.alphaValue != 0 {
            edge.alphaValue = 0
        }
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { table(in: $0) }.first
    }

    /// A column that closes or opens drops some of its glass's constraints while it slides and adds them anew after it,
    /// without moving anything, so they are looked at again as the window updates and once the slide has settled.
    private func observe(_ column: NSView) {
        guard observedColumn !== column, let window else { return }
        NotificationCenter.default.removeObserver(self)
        observedColumn = column
        column.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(columnFrameDidChange), name: NSView.frameDidChangeNotification, object: column)
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowDidUpdate), name: NSWindow.didUpdateNotification, object: window)
    }

    @objc private func columnFrameDidChange() {
        float()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(windowDidUpdate), object: nil)
        for delay in Self.settlingDelays {
            perform(#selector(windowDidUpdate), with: nil, afterDelay: delay, inModes: [.common])
        }
    }

    func updateCollapsed(_ collapsed: Bool) {
        guard collapsed != isCollapsed else { return }
        isCollapsed = collapsed
        if collapsed {
            if let column = observedColumn, let width = splitSidebarWidth(from: column),
                width >= LarMetrics.sidebarMinimumWidth
            {
                savedColumnWidth = width
            }
            needsWidthRestore = true
            NSObject.cancelPreviousPerformRequests(
                withTarget: self, selector: #selector(finishWidthRestore), object: nil)
        } else if needsWidthRestore {
            scheduleWidthRestore()
        }
    }

    @objc private func windowDidUpdate() { float() }

    private func scheduleWidthRestore() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(attemptWidthRestore), object: nil)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(finishWidthRestore), object: nil)
        for delay in Self.restoreDelays {
            perform(#selector(attemptWidthRestore), with: nil, afterDelay: delay, inModes: [.common])
        }
        perform(#selector(finishWidthRestore), with: nil, afterDelay: 0.75, inModes: [.common])
    }

    @objc private func attemptWidthRestore() {
        guard let column = observedColumn else { return }
        syncSidebarWidth(column)
    }

    @objc private func finishWidthRestore() {
        needsWidthRestore = false
    }

    private func splitViewAndSidebar(from column: NSView) -> (NSSplitView, NSView)? {
        var current: NSView? = column
        while let view = current {
            if let splitView = view.superview as? NSSplitView {
                return (splitView, view)
            }
            current = view.superview
        }
        return nil
    }

    private func splitSidebarWidth(from column: NSView) -> CGFloat? {
        guard let (_, sidebarSubview) = splitViewAndSidebar(from: column) else { return column.frame.width }
        return sidebarSubview.frame.width
    }

    /// AppKit's split view restores a collapsed floating sidebar from its inset glass width (losing `paneInset` on
    /// every hide/show cycle). Preserve the split view's open sidebar column width across collapse/expand.
    private func syncSidebarWidth(_ column: NSView) {
        guard !isCollapsed, !isRestoringWidth else { return }
        guard let (splitView, sidebarSubview) = splitViewAndSidebar(from: column) else { return }
        guard !splitView.isSubviewCollapsed(sidebarSubview), !sidebarSubview.isHidden else { return }
        let width = sidebarSubview.frame.width
        if needsWidthRestore, let targetWidth = savedColumnWidth {
            if width >= LarMetrics.sidebarMinimumWidth, abs(width - targetWidth) > 0.5 {
                isRestoringWidth = true
                splitView.setPosition(targetWidth, ofDividerAt: 0)
                isRestoringWidth = false
            }
            return
        }
        if width >= LarMetrics.sidebarMinimumWidth {
            savedColumnWidth = width
        }
    }

    private static let restoreDelays: [TimeInterval] = [0, 0.05, 0.15, 0.35, 0.55]

    private static let settlingDelays: [TimeInterval] = [0, 0.1, 0.3, 0.6]
    private static let maximumEdgeWidth: CGFloat = 12

    /// How far the glass moves from the column's own edge, along the side it faces; the page beside it already keeps
    /// clear of its inner edge.
    private func offset(of attribute: NSLayoutConstraint.Attribute) -> CGFloat? {
        let inset = LarMetrics.paneInset
        switch attribute {
        case .leading, .left: return inset
        case .trailing, .right: return 0
        case .top: return inset
        case .bottom: return -inset
        case .width: return -inset
        default: return nil
        }
    }
}

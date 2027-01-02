import AppKit
import SwiftUI

extension View {
    /// The clear title bar of a Lar window, which its page and its floating sidebar run under. What scrolls beneath it
    /// softens, so the title reads, unless the bar is clear: under art that runs to the window's edge, or with nothing to
    /// scroll, where it would only draw a line.
    func larTransparentTitleBar(isClear: Bool = false) -> some View {
        background(TransparentTitleBar())
            .toolbarBackgroundVisibility(isClear ? .hidden : .automatic, for: .windowToolbar)
    }

    /// A Settings window as Lar Music and Lar Video have it: grouped forms beside the floating sidebar.
    func larSettingsWindow() -> some View {
        formStyle(.grouped)
            .larTransparentTitleBar()
            .toolbarVisibility(.visible, for: .windowToolbar)
            .frame(minWidth: 680, minHeight: 440)
    }
}

private struct TransparentTitleBar: NSViewRepresentable {
    final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.toolbarStyle = .unified
        }
    }

    func makeNSView(context: Context) -> WindowView { WindowView() }
    func updateNSView(_ view: WindowView, context: Context) {}
}

/// A search field that stands in a pane, where SwiftUI's own goes to the window's toolbar.
struct LarPaneSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.controlSize = .large
        field.placeholderString = prompt
        field.delegate = context.coordinator
        // Its clear button sends the action without saying that the text changed.
        field.target = context.coordinator
        field.action = #selector(Coordinator.sync)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        @objc func sync(_ field: NSSearchField) {
            if text.wrappedValue != field.stringValue { text.wrappedValue = field.stringValue }
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { sync(field) }
        }
    }
}

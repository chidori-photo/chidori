import AppKit
import SwiftUI

/// Makes the title and the status in the window's toolbar readable.
///
/// macOS draws both. It gives the status its secondary gray, whose contrast of 4.0 in
/// light mode is too low, and `navigationSubtitle` ignores a color. A text of our own in
/// the toolbar would have to imitate everything else that macOS does with a title, and a
/// long one would push the buttons out: SwiftUI's toolbar items don't shrink.
struct ReadableTitle: NSViewRepresentable {
    func makeNSView(context: Context) -> ReadableTitleView {
        ReadableTitleView()
    }

    func updateNSView(_ view: ReadableTitleView, context: Context) {}
}

/// An empty view, which only knows its window.
final class ReadableTitleView: NSView {
    /// Ends by itself when it is released.
    private var observation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // macOS makes the text field for the status with the first one, and keeps it and
        // its color from then on. `.initial` also calls this now.
        observation = window?.observe(\.subtitle, options: .initial) { [weak self] _, _ in
            // Later, because a new window has no text fields yet when it gets its title.
            Task { @MainActor in self?.updateTexts() }
        }
    }

    /// There is no public way to these text fields, so they are found by what they say. If
    /// macOS changes how it draws them, the status is gray again and nothing else happens.
    private func updateTexts() {
        guard let window, let content = window.contentView else {
            return
        }
        // In full screen, macOS moves the title and the buttons into a window of their own.
        let button = window.toolbar?.items.lazy.compactMap(\.view).first { $0.window != nil }
        for field in Self.textFields(in: Self.root(of: button ?? content), except: content) {
            if field.stringValue == window.subtitle {
                field.textColor = .labelColor
            }
            if [window.title, window.subtitle].contains(field.stringValue) {
                // macOS shortens a long text. Its tooltip then has all of it.
                field.allowsExpansionToolTips = true
            }
        }
    }

    private static func root(of view: NSView) -> NSView {
        view.superview.map(root) ?? view
    }

    /// Leaves out the content, whose photos and folders have many views.
    private static func textFields(in view: NSView, except content: NSView) -> [NSTextField] {
        guard view !== content else {
            return []
        }
        return (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { textFields(in: $0, except: content) }
    }
}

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
    /// They end by themselves when they are released.
    private var observations: [NSKeyValueObservation] = []
    private var toolbarObservation: NSKeyValueObservation?

    /// macOS makes the texts anew, with its own gray, when the toolbar comes back after it
    /// was hidden, and maybe on the way into full screen and back. The status also has none
    /// while it is empty. So this follows everything that can bring new ones.
    ///
    /// It can't go round in circles: `updateTexts` changes nothing that is observed here.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observations = []
        toolbarObservation = nil
        guard let window else {
            return
        }
        observations = [
            window.observe(\.subtitle) { [weak self] _, _ in
                // AppKit changes it on the main thread, which the compiler can't know.
                MainActor.assumeIsolated { self?.updateTextsSoon() }
            },
            // `.initial` also calls it now.
            window.observe(\.toolbar, options: .initial) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.followToolbar() }
            },
        ]
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updateTextsSoon), name: name, object: window)
        }
    }

    private func followToolbar() {
        toolbarObservation = window?.toolbar?.observe(\.isVisible, options: .initial) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateTextsSoon() }
        }
    }

    /// Later, because macOS makes the texts only after it has said what changed.
    @objc private func updateTextsSoon() {
        Task { updateTexts() }
    }

    /// There is no public way to these text fields, so they are found by what they say. If
    /// macOS changes how it draws them, the status is gray again and nothing else happens.
    private func updateTexts() {
        guard let window, let content = window.contentView else {
            return
        }
        // In full screen, macOS moves the title and the buttons into a window of their own.
        let button = window.toolbar?.items.lazy.compactMap(\.view).first { $0.window != nil }
        // Without a status, an empty field, such as one for searching, isn't meant.
        for field in Self.textFields(in: Self.root(of: button ?? content), except: content)
        where !field.stringValue.isEmpty {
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

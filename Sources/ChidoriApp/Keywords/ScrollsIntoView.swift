import AppKit
import SwiftUI

extension View {
    /// Scrolls the list around this view as far as it takes to show all of it, each time that this
    /// becomes true. Not when the view appears.
    ///
    /// SwiftUI's `ScrollViewReader` only finds whole rows of a list, and not what is in one of them.
    func scrollsIntoView(_ isWanted: Bool) -> some View {
        background(ScrollsIntoView(isWanted: isWanted))
    }
}

/// An empty view of AppKit's behind another one, because each of those can ask the list it is in to
/// show it.
private struct ScrollsIntoView: NSViewRepresentable {
    let isWanted: Bool

    func makeCoordinator() -> Coordinator { Coordinator(isWanted) }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let isNew = isWanted && !context.coordinator.wasWanted
        context.coordinator.wasWanted = isWanted
        if isNew {
            // A moment later, once everything has its new place.
            Task { view.scrollToVisible(view.bounds) }
        }
    }

    @MainActor
    final class Coordinator {
        var wasWanted: Bool

        init(_ wasWanted: Bool) { self.wasWanted = wasWanted }
    }
}

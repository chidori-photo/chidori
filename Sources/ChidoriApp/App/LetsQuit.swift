import AppKit
import SwiftUI

extension View {
    /// Lets macOS ask chidori to quit while the sheet with this view is open. Otherwise it refuses, for
    /// `⌘Q` as well as for logging out and shutting down, and neither chidori nor the user learns why.
    ///
    /// macOS then closes the sheet first, before it asks chidori. So whoever shows the sheet decides
    /// what happens to what is in it, in the binding of `sheet(item:)`.
    ///
    /// Not for a question before deleting (`confirmationDialog`): in one of two trials macOS closed it
    /// by choosing its first button, which is the one that deletes.
    func letsQuit() -> some View {
        background { SheetThatLetsQuit() }
    }
}

private struct SheetThatLetsQuit: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SheetView() }
    func updateNSView(_ view: NSView, context: Context) {}

    /// An empty view, which only knows its window.
    private final class SheetView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }
}

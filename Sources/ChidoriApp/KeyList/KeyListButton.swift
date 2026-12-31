import SwiftUI

/// Opens the window with all keys, or brings it to the front.
struct KeyListButton: View {
    nonisolated static let title = "Keyboard Shortcuts"
    /// As in Lightroom Classic. With ⌘, it also works while text is typed, and it isn't the key for
    /// Deselect Active Photo.
    nonisolated static let key = KeyboardShortcut("/")

    /// SwiftUI's way to a window of the app. Only a view can read it.
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(Self.title) { openWindow(id: KeyListView.windowID) }
            .keyboardShortcut(Self.key)
    }
}

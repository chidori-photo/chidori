import SwiftUI

/// Opens another window of the app, such as the event log, or brings it to the front.
struct OpenWindowButton: View {
    /// SwiftUI's way to a window of the app. Only a view can read it.
    @Environment(\.openWindow) private var openWindow
    private let title: String
    private let windowID: String
    private let onOpen: () -> Void

    init(_ title: String, windowID: String, onOpen: @escaping () -> Void = {}) {
        self.title = title
        self.windowID = windowID
        self.onOpen = onOpen
    }

    var body: some View {
        Button(title) {
            onOpen()
            openWindow(id: windowID)
        }
    }
}

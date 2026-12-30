import SwiftUI

/// Opens the window of the event log, or brings it to the front.
struct EventLogButton: View {
    /// SwiftUI's way to a window of the app. Only a view can read it.
    @Environment(\.openWindow) private var openWindow
    private let title: String
    private let onOpen: () -> Void

    init(_ title: String, onOpen: @escaping () -> Void = {}) {
        self.title = title
        self.onOpen = onOpen
    }

    var body: some View {
        Button(title) {
            onOpen()
            openWindow(id: EventLogView.windowID)
        }
    }
}

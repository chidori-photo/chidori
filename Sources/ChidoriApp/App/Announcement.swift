import AppKit

/// Something that VoiceOver says although it isn't about the focused control.
@MainActor
enum Announcement {
    #if DEBUG
    /// Gets each message too, for tests. macOS doesn't tell what it was asked to say.
    static var onPost: ((String) -> Void)?
    #endif

    static func post(_ message: String) {
        #if DEBUG
        onPost?(message)
        #endif
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }
}

import AppKit

/// Something that VoiceOver says although it isn't about the focused control.
@MainActor
enum Announcement {
    #if DEBUG
    /// Gets each message too, for tests. macOS doesn't tell what it was asked to say.
    static var onPost: ((String) -> Void)?
    #endif

    /// How long an announcement waits for others.
    static var delay = Duration.zero

    /// Says what is waiting now.
    static func flush() {}

    static func post(_ message: String, isLast: Bool = false) {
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

/// Something that VoiceOver says once. Its number makes the same text news again.
struct SpokenText: Equatable {
    let number: Int
    let text: String
}

extension AppModel {
    /// Lets VoiceOver say what the user's action did. The window says it (`AppShellView`).
    func say(_ text: String) {
        spokenText = SpokenText(number: (spokenText?.number ?? 0) + 1, text: text)
    }
}

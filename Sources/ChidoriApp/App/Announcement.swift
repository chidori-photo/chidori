import AppKit

/// Something that VoiceOver says although it isn't about the focused control.
///
/// VoiceOver breaks off what it is saying for the next announcement. One action can cause
/// several: a label can hide the photo in a filter, which selects another one. So
/// announcements that come close together are said as one.
@MainActor
enum Announcement {
    #if DEBUG
    /// Gets each message too, for tests. macOS doesn't tell what it was asked to say.
    static var onPost: ((String) -> Void)?
    #endif

    /// How long an announcement waits for others. Long enough to read a photo's details
    /// from the catalog, and too short to notice.
    static var delay = Duration.milliseconds(200)

    /// What is said together, and where in the code each part comes from.
    private static var waiting: [(source: String, text: String, place: Place)] = []
    private static var wait: Task<Void, Never>?

    /// Where something is said among what comes at the same time.
    enum Place: CaseIterable {
        /// A danger.
        case first
        case middle
        /// What the user did led to it.
        case last
    }

    /// - Parameters:
    ///   - file: Swift fills in where the call is. A newer message from the same place
    ///     replaces one that still waits, as while an arrow key is held down.
    static func post(_ message: String, _ place: Place = .middle, file: String = #fileID, line: Int = #line) {
        let source = "\(file):\(line)"
        waiting.removeAll { $0.source == source }
        waiting.append((source, message, place))
        if wait == nil {
            wait = Task {
                try? await Task.sleep(for: delay)
                if !Task.isCancelled {
                    flush()
                }
            }
        }
    }

    /// Says what is waiting now.
    static func flush() {
        wait?.cancel()
        wait = nil
        var texts: [String] = []
        for place in Place.allCases {
            // Two windows can have the same news.
            for next in waiting where next.place == place && !texts.contains(next.text) {
                texts.append(next.text)
            }
        }
        waiting = []
        guard let first = texts.first else {
            return
        }
        let message = texts.count == 1
            ? first : texts.map { $0.hasSuffix(".") ? $0 : "\($0)." }.joined(separator: " ")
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

/// What a problem is about that `sayProblem` says. Of several about the same, the newest counts.
enum ProblemTopic {
    case ratings, keywords, collections, labelNames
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

    /// The same for something that didn't work, or only partly. Whatever is said right after it
    /// doesn't take its place, unless that is a problem about the same.
    func sayProblem(_ text: String, about topic: ProblemTopic) {
        say(MessageKind.problem.spoken(text))
        spokenProblems[topic] = spokenText
    }
}

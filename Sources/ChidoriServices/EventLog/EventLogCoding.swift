import Foundation

/// Events as JSON, and back.
extension LoggedEvent {
    var kind: EventKind {
        switch self {
        case .opened: .opened
        case .notQuit: .notQuit
        case .quit: .quit
        case .entriesMissing: .entriesMissing
        case .labels: .labels
        case .ratings: .ratings
        case .keywords: .keywords
        case .undo: .undo
        case .redo: .redo
        }
    }

    func json() throws -> String { "{}" }
}

extension EventLogEntry.Contents {
    /// Never fails: what can't be understood is kept as it is.
    init(kind: String, json: String) { self = .unknown(kind: kind, json: json) }
}

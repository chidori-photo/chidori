/// What the window and VoiceOver say about photos that take longer than a moment.
enum OrderProgress: Equatable {
    case shuffling, sorting
    /// A folder is read that needs neither.
    case opening

    var text: String {
        switch self {
        case .shuffling: "Shuffling photos…"
        case .sorting: "Sorting photos…"
        case .opening: "Opening folder…"
        }
    }

    /// Also true if the user canceled.
    var ended: String {
        switch self {
        case .shuffling: "Shuffling has ended."
        case .sorting: "Sorting has ended."
        case .opening: "Opening has ended."
        }
    }

    /// The name of the button that gives it up.
    var cancel: String {
        switch self {
        case .shuffling: "Cancel Shuffling"
        case .sorting: "Cancel Sorting"
        case .opening: "Cancel Opening"
        }
    }

    var cancelHelp: String {
        switch self {
        case .shuffling: "Stop shuffling (Esc)"
        case .sorting: "Stop sorting (Esc)"
        case .opening: "Stop opening the folder (Esc)"
        }
    }
}

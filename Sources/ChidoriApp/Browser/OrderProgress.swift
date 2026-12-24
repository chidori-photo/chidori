/// What the window and VoiceOver say about an order that takes longer than a moment.
enum OrderProgress: Equatable {
    case shuffling, sorting

    var text: String {
        switch self {
        case .shuffling: "Shuffling photos…"
        case .sorting: "Sorting photos…"
        }
    }

    /// Also true if the user canceled.
    var ended: String {
        switch self {
        case .shuffling: "Shuffling has ended."
        case .sorting: "Sorting has ended."
        }
    }

    /// The name of the button that gives the order up.
    var cancel: String {
        switch self {
        case .shuffling: "Cancel Shuffling"
        case .sorting: "Cancel Sorting"
        }
    }

    var cancelHelp: String {
        switch self {
        case .shuffling: "Stop shuffling (Esc)"
        case .sorting: "Stop sorting (Esc)"
        }
    }
}

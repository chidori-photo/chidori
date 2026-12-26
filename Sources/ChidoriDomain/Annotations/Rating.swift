/// The user's rating of a photo or video (decision 0025, domain invariant D9).
///
/// Rejected means "to be deleted later". It is a case of its own and not a number, so that no
/// comparison such as "at most 2 stars" can include it by mistake. For the same reason, ratings
/// can't be compared, but `Stars` can.
public enum Rating: Hashable, Sendable {
    case unrated
    case rejected
    case stars(Stars)

    /// One to five. `Stars(rawValue:)` returns nil for any other number.
    public enum Stars: Int, CaseIterable, Comparable, Sendable {
        case one = 1, two, three, four, five

        public static func < (lhs: Stars, rhs: Stars) -> Bool { lhs.rawValue < rhs.rawValue }
    }
}

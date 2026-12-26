/// Which items of the open view stay visible. A filter only hides items: it never
/// changes their order (decision 0021, section 9).
///
/// An item has to fit the keywords and the labels.
public struct MediaFilter: Hashable, Sendable {
    /// An item needs all of them. One that is nested in a keyword counts as that
    /// keyword too.
    public var keywordIDs: Set<Int64>
    /// An item needs any one of them. Nil stands for "no label", as everywhere else.
    /// So a set with nil in it finds items without a label, and an empty set means
    /// that labels don't matter.
    public var labels: Set<Label?>
    /// Nothing asks for it yet.
    public var rating: RatingFilter?

    public init(keywordIDs: Set<Int64> = [], labels: Set<Label?> = [], rating: RatingFilter? = nil) {
        self.keywordIDs = keywordIDs
        self.labels = labels
        self.rating = rating
    }

    /// Whether the filter hides nothing.
    public var isEmpty: Bool {
        keywordIDs.isEmpty && labels.isEmpty
    }
}

/// Which ratings an item may have to fit a filter.
public enum RatingFilter: Hashable, Sendable {
    case atLeast(Rating.Stars)
    case unrated
    case rejected
    case notRejected

    /// The rule of a smart collection that finds the same items.
    public var rule: CollectionRule { .rejected }
}

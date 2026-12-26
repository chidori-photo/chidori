/// Which items of the open view stay visible. A filter only hides items: it never
/// changes their order (decision 0021, section 9).
///
/// An item has to fit the keywords, the labels and the rating.
public struct MediaFilter: Hashable, Sendable {
    /// An item needs all of them. One that is nested in a keyword counts as that
    /// keyword too.
    public var keywordIDs: Set<Int64>
    /// An item needs any one of them. Nil stands for "no label", as everywhere else.
    /// So a set with nil in it finds items without a label, and an empty set means
    /// that labels don't matter.
    public var labels: Set<Label?>
    /// Nil means that ratings don't matter.
    public var rating: RatingFilter?

    public init(keywordIDs: Set<Int64> = [], labels: Set<Label?> = [], rating: RatingFilter? = nil) {
        self.keywordIDs = keywordIDs
        self.labels = labels
        self.rating = rating
    }

    /// Whether the filter hides nothing.
    public var isEmpty: Bool {
        keywordIDs.isEmpty && labels.isEmpty && rating == nil
    }
}

/// Which ratings an item may have to fit a filter. Rejected isn't fewer than one star, so only the
/// two last cases are about it (decision 0025).
public enum RatingFilter: Hashable, Sendable {
    /// So many stars or more.
    case atLeast(Rating.Stars)
    /// Neither stars nor rejected.
    case unrated
    case rejected
    /// With or without stars.
    case notRejected

    /// The rule of a smart collection that finds the same items.
    public var rule: CollectionRule {
        switch self {
        case .atLeast(let stars): .stars(atLeast: stars)
        case .unrated: .not(.any([.stars(atLeast: .one), .rejected]))
        case .rejected: .rejected
        case .notRejected: .not(.rejected)
        }
    }
}

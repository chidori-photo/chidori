/// What matches brought to photos since chidori was started (decision 0021, section 4).
///
/// When chidori recognizes a moved photo, the missing item takes over the label, the
/// rating and the keywords of the new one. From then on nobody can see that they were given twice, or to
/// two items. Undoing a change to the missing item would take away what the user gave to
/// the new one. So undo asks here first.
///
/// It is only in memory, like the undo history: the steps before a restart are gone, and
/// with them every use for this.
public struct MatchHistory: Sendable {
    /// How many matches brought something. A change keeps this number, so that later ones
    /// can be told from earlier ones: a change made after a match knew what that brought.
    public private(set) var count = 0
    /// The number of the last match that brought a label, by item ID.
    private var labels: [Int64: Int] = [:]
    /// The same for ratings.
    private var ratings: [Int64: Int] = [:]
    /// The same for each keyword, by item ID and keyword ID.
    private var keywords: [Int64: [Int64: Int]] = [:]

    public init() {}

    /// Remembers what an item got, also if it had the same already.
    public mutating func add(toItem itemID: Int64, label: Label?, rating: Rating, keywordIDs: [Int64]) {
        guard label != nil || rating != .unrated || !keywordIDs.isEmpty else { return }
        count += 1
        if label != nil { labels[itemID] = count }
        if rating != .unrated { ratings[itemID] = count }
        for id in keywordIDs { keywords[itemID, default: [:]][id] = count }
    }

    /// Whether a match brought a label to the item after `matchCount` others.
    public func broughtLabel(toItem itemID: Int64, after matchCount: Int) -> Bool {
        labels[itemID].map { $0 > matchCount } ?? false
    }

    public func broughtRating(toItem itemID: Int64, after matchCount: Int) -> Bool {
        ratings[itemID].map { $0 > matchCount } ?? false
    }

    public func broughtKeyword(_ keywordID: Int64, toItem itemID: Int64, after matchCount: Int) -> Bool {
        keywords[itemID]?[keywordID].map { $0 > matchCount } ?? false
    }
}

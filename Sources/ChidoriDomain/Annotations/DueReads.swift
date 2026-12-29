/// The items whose files have to be read once more, because the user gave them their first label,
/// rating or keyword (decision 0017, section 8; issue #513).
///
/// Photos with the same size and time can change places unnoticed. So the file that the user saw
/// may be another photo than the item had. If it is, the item takes that photo, but only while
/// nothing is on it that it got before. This remembers what it got since then, because undo can
/// bring back older things.
///
/// It is only in memory, and an item leaves it once its file was read, or can't be. From then on,
/// everything on the item belongs to the photo that the catalog knows.
public struct DueReads: Sendable {
    private struct Given {
        var labels: Set<Label> = []
        var ratings: Set<Rating> = []
        var keywordIDs: Set<Int64> = []
    }

    private var given: [Int64: Given] = [:]

    public init() {}

    /// The user gave an item something. `item` is how it was before that.
    public mutating func give(_ item: MediaItem, label: Label? = nil, rating: Rating = .unrated, keywordIDs: [Int64] = []) {
        guard !item.isMissing else {
            // Its file has left. What it gets now is for the photo that it had.
            given[item.id] = nil
            return
        }
        guard !item.isAnnotated || given[item.id] != nil else { return }
        if let label { given[item.id, default: Given()].labels.insert(label) }
        if rating != .unrated { given[item.id, default: Given()].ratings.insert(rating) }
        if !keywordIDs.isEmpty { given[item.id, default: Given()].keywordIDs.formUnion(keywordIDs) }
    }

    public func isDue(_ itemID: Int64) -> Bool { given[itemID] != nil }

    /// All items that may have to be read once more.
    public var itemIDs: [Int64] { Array(given.keys) }

    /// Whether a read is due, and the item has nothing but what it got since. It can also have
    /// nothing, if the user took that away again.
    public func isDue(_ itemID: Int64, having label: Label?, rating: Rating, keywordIDs: Set<Int64>) -> Bool {
        guard let given = given[itemID] else { return false }
        return label.map(given.labels.contains) ?? true
            && (rating == .unrated || given.ratings.contains(rating))
            && keywordIDs.isSubset(of: given.keywordIDs)
    }

    public mutating func end(_ itemIDs: some Sequence<Int64>) {
        for id in itemIDs { given[id] = nil }
    }
}

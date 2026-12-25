/// What happened to photos since chidori was started that undo has to know (decision 0021,
/// section 4).
///
/// When chidori recognizes a moved photo, the missing item takes over the label and the
/// keywords of the new one. From then on nobody can see that they were given twice, or to
/// two items. Undoing a change to the missing item would take away what the user gave to
/// the new one. So undo asks here first.
///
/// It also knows which items turned out to stand for another photo than the one that the user
/// saw (decision 0017, section 8). Undo leaves out the changes that were for the other one.
///
/// It is only in memory, like the undo history: the steps before a restart are gone, and
/// with them every use for this.
public struct MatchHistory: Sendable {
    /// How many things happened. A change keeps this number, so that later ones can be told
    /// from earlier ones: a change made after a match knew what that brought.
    public private(set) var count = 0
    /// The number of the last match that brought a label, by item ID.
    private var labels: [Int64: Int] = [:]
    /// The same for each keyword, by item ID and keyword ID.
    private var keywords: [Int64: [Int64: Int]] = [:]
    /// The count when the user gave an item something and its file had to be read again. All
    /// changes since then have at least this number.
    private var firstUnread: [Int64: Int] = [:]
    /// The changes that were for another photo than the one an item stands for now.
    private var forOtherPhotos: [Int64: [Range<Int>]] = [:]

    public init() {}

    /// Remembers what an item got, also if it had the same already.
    public mutating func add(toItem itemID: Int64, label: Label?, keywordIDs: [Int64]) {
        guard label != nil || !keywordIDs.isEmpty else { return }
        count += 1
        if label != nil { labels[itemID] = count }
        for id in keywordIDs { keywords[itemID, default: [:]][id] = count }
    }

    /// Whether a match brought a label to the item after `matchCount` others.
    public func broughtLabel(toItem itemID: Int64, after matchCount: Int) -> Bool {
        labels[itemID].map { $0 > matchCount } ?? false
    }

    /// Remembers that the files of these items have to be read again from now on. Call it
    /// before the change gets its number.
    public mutating func startUnread(_ itemIDs: [Int64]) {
        guard !itemIDs.isEmpty else { return }
        count += 1
        for id in itemIDs { firstUnread[id] = count }
    }

    /// The file was read, and the item still has its photo.
    public mutating func endUnread(_ itemID: Int64) { firstUnread[itemID] = nil }

    /// The file was read, and another photo is there. If the item keeps its first photo, what
    /// the user did since the last read was for the other one. Otherwise everything before
    /// that was.
    public mutating func foundOtherPhoto(inPlaceOf itemID: Int64, keepsFirstPhoto: Bool) {
        // What was given before a restart has no number, and is older than all others.
        let first = firstUnread.removeValue(forKey: itemID) ?? 0
        count += 1
        forOtherPhotos[itemID, default: []].append(keepsFirstPhoto ? first..<count : 0..<first)
    }

    /// Whether the change that the user made at `count` was for another photo than the item has now.
    public func wasForOtherPhoto(_ itemID: Int64, madeAt count: Int) -> Bool {
        forOtherPhotos[itemID]?.contains { $0.contains(count) } ?? false
    }

    /// Whether the user made the change at `count` after the item's file was last read.
    public func isUnread(_ itemID: Int64, since count: Int) -> Bool {
        firstUnread[itemID].map { $0 <= count } ?? false
    }

    public func broughtKeyword(_ keywordID: Int64, toItem itemID: Int64, after matchCount: Int) -> Bool {
        keywords[itemID]?[keywordID].map { $0 > matchCount } ?? false
    }
}

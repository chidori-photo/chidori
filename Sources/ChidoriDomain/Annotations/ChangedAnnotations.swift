/// Which labels, ratings and keywords photos got or lost, without saying which photos. That is
/// enough to know which smart collections may find others now (`CollectionCountBasis`), and takes no
/// room for the photos of a large selection.
public struct ChangedAnnotations: Equatable, Sendable {
    /// Those that a photo had before or has now. A nil inside means no label.
    public private(set) var labels: Set<Label?> = []
    /// The same for ratings.
    public private(set) var ratings: Set<Rating> = []
    public private(set) var keywordIDs: Set<Int64> = []
    /// Whether keywords were created, deleted or moved, so that other ones may be inside a keyword.
    public private(set) var changesKeywordTree = false

    public init() {}

    public init(_ change: UndoableChange) { add(change) }

    public var isEmpty: Bool { self == ChangedAnnotations() }

    public mutating func add(_ change: UndoableChange) {
        switch change {
        case .colorLabels(let change):
            for photo in change.photos {
                labels.insert(photo.before)
                labels.insert(photo.after)
            }
        case .ratings(let change):
            for photo in change.photos {
                ratings.insert(photo.before)
                ratings.insert(photo.after)
            }
        case .keywords(let change):
            for photo in change.photos { keywordIDs.formUnion(photo.keywordIDs) }
            if !change.newKeywords.isEmpty || !change.deletedKeywords.isEmpty || !change.moves.isEmpty {
                changesKeywordTree = true
            }
        // Rules name keywords by their ID, and know nothing of the labels of folders. And a smart
        // collection is no annotation.
        case .rename, .folderLabels, .collections: break
        }
    }
}

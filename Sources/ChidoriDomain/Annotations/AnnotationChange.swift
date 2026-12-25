/// A photo as a change left it. Undoing compares the file, and leaves the photo out if
/// it is another one by now (decision 0021, section 4).
///
/// Its place isn't here, because it doesn't matter: a photo that was moved or is
/// missing gets back what it had.
public protocol ChangedPhoto: Sendable {
    var itemID: Int64 { get }
    var fileSize: Int64 { get }
    var modifiedAt: Int64 { get }
}

public extension ChangedPhoto {
    /// Whether the item still has the file that it had when it was changed.
    func hasSameFile(size: Int64, modifiedAt: Int64) -> Bool {
        fileSize == size && KnownFile.isSameTime(self.modifiedAt, modifiedAt)
    }
}

/// What setting or removing color labels really changed.
public struct ColorLabelChange: Equatable, Sendable {
    public struct Photo: ChangedPhoto, Hashable {
        public let itemID: Int64
        public let fileSize: Int64
        public let modifiedAt: Int64
        public let before: Label?
        public let after: Label?

        public init(itemID: Int64, fileSize: Int64, modifiedAt: Int64, before: Label?, after: Label?) {
            self.itemID = itemID
            self.fileSize = fileSize
            self.modifiedAt = modifiedAt
            self.before = before
            self.after = after
        }
    }

    /// Photos that already had the label aren't here.
    public let photos: [Photo]
    /// `MatchHistory.count` when it was made.
    public let matchCount: Int
    /// `matchCount` of the change that the user made, if this undid or redid it. It says which
    /// photo that was for (`MatchHistory.wasForOtherPhoto`).
    public let madeAt: Int
    /// Whether this took back what the user did, so that undoing it means doing that again.
    public let isUndo: Bool

    public init(photos: [Photo], matchCount: Int = 0, madeAt: Int? = nil, isUndo: Bool = false) {
        self.photos = photos
        self.matchCount = matchCount
        self.madeAt = madeAt ?? matchCount
        self.isUndo = isUndo
    }
}

/// One change to labels or keywords, with everything that undoing it needs.
public enum AnnotationChange: Equatable, Sendable {
    case colorLabels(ColorLabelChange)
    case keywords(KeywordChange)
    case rename(KeywordRename)

    /// Whether nothing was changed, so there is nothing to undo.
    public var isEmpty: Bool {
        switch self {
        case .colorLabels(let change): change.photos.isEmpty
        case .keywords(let change):
            change.photos.isEmpty && change.newKeywords.isEmpty && change.deletedKeywords.isEmpty
                && change.moves.isEmpty
        case .rename(let rename): rename.before == rename.after
        }
    }

    public var photoCount: Int {
        switch self {
        case .colorLabels(let change): change.photos.count
        case .keywords(let change): change.photos.count
        case .rename: 0
        }
    }

    /// How many of them are files that can't get keywords, after a change to keywords.
    public var otherCount: Int {
        if case .keywords(let change) = self { change.otherCount } else { 0 }
    }

    /// The items that have other labels or keywords now.
    public var itemIDs: [Int64] {
        switch self {
        case .colorLabels(let change): change.photos.map(\.itemID)
        case .keywords(let change): change.photos.map(\.itemID)
        case .rename: []
        }
    }

    /// Those of them that got a label or keyword. They need a fingerprint now, so that
    /// it follows them when they are moved.
    public var itemIDsWithNewAnnotation: [Int64] {
        switch self {
        case .colorLabels(let change): change.photos.filter { $0.after != nil }.map(\.itemID)
        case .keywords(let change): change.kind == .added ? change.photos.map(\.itemID) : []
        case .rename: []
        }
    }
}

/// What undoing a change did.
public struct UndoneChange: Equatable, Sendable {
    /// Undoing is a change too, so taking it back is undoing this one.
    public let change: AnnotationChange
    /// How many photos kept something that the change gave them, or didn't get back what
    /// it took: their file is another one by now, they or the keyword are gone from the
    /// catalog, or a match brought them the same or another label or keyword.
    public let leftOutCount: Int
    /// How many of those can't get keywords by now, after a change to keywords. One that is gone
    /// from the catalog isn't among them, because nobody knows what it was.
    public let leftOutOtherCount: Int
    /// The old name of a keyword that keeps its new one, because another keyword in the
    /// same place has the old name by now.
    public let takenName: KeywordName?
    /// Deleted keywords that came back under another name, because another keyword in the
    /// same place has theirs by now.
    public let newNames: [KeywordRename]
    /// Moved keywords that stay where they are. By now another keyword has their name in the
    /// place they came from, or that place is gone or inside them.
    public let notMoved: [KeywordName]

    public init(
        change: AnnotationChange, leftOutCount: Int, leftOutOtherCount: Int = 0, takenName: KeywordName? = nil,
        newNames: [KeywordRename] = [], notMoved: [KeywordName] = []
    ) {
        self.change = change
        self.leftOutCount = leftOutCount
        self.leftOutOtherCount = leftOutOtherCount
        self.takenName = takenName
        self.newNames = newNames
        self.notMoved = notMoved
    }
}

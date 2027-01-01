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

/// What changed about something of which a photo has only one: its color label or its rating.
///
/// `Value` is a placeholder for the type of that, which the two names below fill in.
public struct ValueChange<Value: Hashable & Sendable>: Equatable, Sendable {
    public struct Photo: ChangedPhoto, Hashable {
        public let itemID: Int64
        public let fileSize: Int64
        public let modifiedAt: Int64
        public let before: Value
        public let after: Value

        public init(itemID: Int64, fileSize: Int64, modifiedAt: Int64, before: Value, after: Value) {
            self.itemID = itemID
            self.fileSize = fileSize
            self.modifiedAt = modifiedAt
            self.before = before
            self.after = after
        }
    }

    /// Photos that already had it aren't here.
    public let photos: [Photo]
    /// `MatchHistory.count` when it was made.
    public let matchCount: Int
    /// How many of the items got nothing because they can't get a rating
    /// (`MediaItem.canGetRating`). Any item can get a label.
    public let leftOutCount: Int
    /// How many of `photos` can't get a rating and only had one from before.
    public let otherCount: Int

    public init(photos: [Photo], matchCount: Int, leftOutCount: Int = 0, otherCount: Int = 0) {
        self.photos = photos
        self.matchCount = matchCount
        self.leftOutCount = leftOutCount
        self.otherCount = otherCount
    }
}

/// What setting or removing color labels really changed.
public typealias ColorLabelChange = ValueChange<Label?>
/// What rating photos, rejecting them or removing their ratings really changed.
public typealias RatingChange = ValueChange<Rating>

/// One change to labels, ratings, keywords or smart collections, with everything that undoing it needs.
public enum UndoableChange: Equatable, Sendable {
    case colorLabels(ColorLabelChange)
    case ratings(RatingChange)
    case keywords(KeywordChange)
    case rename(KeywordRename)
    /// It is about no photo.
    case folderLabels(FolderLabelChange)
    /// Also of their folders. It is about no photo.
    case collections(CollectionChange)

    /// Whether nothing was changed, so there is nothing to undo.
    public var isEmpty: Bool {
        switch self {
        case .colorLabels(let change): change.photos.isEmpty
        case .ratings(let change): change.photos.isEmpty
        case .keywords(let change): change.isEmpty
        case .rename(let rename): rename.before == rename.after
        case .folderLabels(let change): change.folders.isEmpty
        case .collections(let change): change.isEmpty
        }
    }

    public var photoCount: Int {
        switch self {
        case .colorLabels(let change): change.photos.count
        case .ratings(let change): change.photos.count
        case .keywords(let change): change.photos.count
        case .rename, .folderLabels, .collections: 0
        }
    }

    /// How much this is for `CatalogWork`: its photos or folders, or one if it is about none.
    public var workCount: Int {
        if case .folderLabels(let change) = self { return change.folders.count }
        return isEmpty ? 0 : max(1, photoCount)
    }

    /// How many of them are files that can't get keywords or ratings, after a change to those.
    public var otherCount: Int {
        switch self {
        case .keywords(let change): change.otherCount
        case .ratings(let change): change.otherCount
        case .colorLabels, .rename, .folderLabels, .collections: 0
        }
    }

    /// The items that have other labels, ratings or keywords now.
    public var itemIDs: [Int64] {
        switch self {
        case .colorLabels(let change): change.photos.map(\.itemID)
        case .ratings(let change): change.photos.map(\.itemID)
        case .keywords(let change): change.photos.map(\.itemID)
        case .rename, .folderLabels, .collections: []
        }
    }

    /// Those of them that got a label, rating or keyword. They need a fingerprint now, so that
    /// it follows them when they are moved.
    public var itemIDsWithNewAnnotation: [Int64] {
        switch self {
        case .colorLabels(let change): change.photos.filter { $0.after != nil }.map(\.itemID)
        case .ratings(let change): change.photos.filter { $0.after != .unrated }.map(\.itemID)
        case .keywords(let change): change.kind == .added ? change.photos.map(\.itemID) : []
        case .rename, .folderLabels, .collections: []
        }
    }
}

/// What undoing a change did.
public struct UndoneChange: Equatable, Sendable {
    /// Undoing is a change too, so taking it back is undoing this one.
    public let change: UndoableChange
    /// How many photos kept something that the change gave them, or didn't get back what
    /// it took: their file is another one by now, they or the keyword are gone from the
    /// catalog, or a match brought them the same or another label, rating or keyword.
    /// For the labels of folders: how many are gone from the catalog or have another label by now.
    public let leftOutCount: Int
    /// How many of those can't get keywords or ratings by now, after a change to those. One that is gone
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
    /// Why nothing was undone of a change to smart collections or their folders
    /// (`CollectionTree.checkUndo`). Those are undone completely or not at all.
    public let refusal: CatalogError?

    public init(
        change: UndoableChange, leftOutCount: Int, leftOutOtherCount: Int = 0, takenName: KeywordName? = nil,
        newNames: [KeywordRename] = [], notMoved: [KeywordName] = [], refusal: CatalogError? = nil
    ) {
        self.change = change
        self.leftOutCount = leftOutCount
        self.leftOutOtherCount = leftOutOtherCount
        self.takenName = takenName
        self.newNames = newNames
        self.notMoved = notMoved
        self.refusal = refusal
    }
}

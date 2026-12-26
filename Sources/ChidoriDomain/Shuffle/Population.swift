/// Which items a view can show: those the catalog has in a folder, those in the folder and
/// everything below it, or those that a smart collection finds.
public enum Population: Hashable, Sendable {
    case folder(Int64, includesSubfolders: Bool)
    case collection(Int64)

    public init(folderID: Int64, includesSubfolders: Bool = false) {
        self = .folder(folderID, includesSubfolders: includesSubfolders)
    }

    public var source: PhotoSource {
        switch self {
        case .folder(let id, _): .folder(id)
        case .collection(let id): .collection(id)
        }
    }

    /// Whether these are the items of a folder and of everything below it.
    public var includesSubfolders: Bool {
        if case .folder(_, includesSubfolders: true) = self { true } else { false }
    }

    /// Whether the items can be in more than one folder.
    public var spansFolders: Bool { includesSubfolders || source.collectionID != nil }

    /// Whether an item just read from the catalog belongs to this population.
    ///
    /// An ID snapshot is older than the details that are read for it page by
    /// page. Meanwhile an item may have moved to another folder, and then it must
    /// not show up in the view of the first one.
    ///
    /// The photos of a smart collection stay in view when they no longer fit its rules. So
    /// every item that the catalog still has belongs to it.
    ///
    /// - Parameter opened: The folder or smart collection of this population. Paths are
    ///   compared without regard to spelling, so it doesn't matter if the folder or one
    ///   below it got a new spelling since it was read.
    public func includes(_ item: MediaItem, in opened: OpenedSource) -> Bool {
        switch (self, opened) {
        case (.folder(let id, let includesSubfolders), .folder(let folder)):
            folder.id == id
                && item.volumeID == folder.volumeID
                && item.path.isInside(folder.path)
                && (includesSubfolders || item.folderID == id)
        case (.collection(let id), .collection(let collection)): collection.id == id
        case (.folder, .collection), (.collection, .folder): false
        }
    }
}

/// A population as the catalog had it at one moment, ready to be shuffled.
public struct PopulationInput: Sendable {
    public let input: ShuffleInput
    /// The highest ID of any item in the whole catalog at that moment, or 0. IDs
    /// only go up, so whatever is added later has a higher one.
    public let lastItemID: Int64

    public init(input: ShuffleInput, lastItemID: Int64) {
        self.input = input
        self.lastItemID = lastItemID
    }
}

/// The IDs of a population, or of its newer items, at one moment. They are in the
/// order that was asked for, or else in no particular one.
public struct PopulationItemIDs: Equatable, Sendable {
    public let itemIDs: [Int64]
    /// As in `PopulationInput`.
    public let lastItemID: Int64

    public init(itemIDs: [Int64], lastItemID: Int64) {
        self.itemIDs = itemIDs
        self.lastItemID = lastItemID
    }
}

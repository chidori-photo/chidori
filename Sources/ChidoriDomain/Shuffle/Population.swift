/// Which items a view can show: those the catalog has in a folder, or in the
/// folder and everything below it.
public struct Population: Hashable, Sendable {
    public let folderID: Int64
    public let includesSubfolders: Bool

    public init(folderID: Int64, includesSubfolders: Bool = false) {
        self.folderID = folderID
        self.includesSubfolders = includesSubfolders
    }

    /// Those that a smart collection finds.
    public static func collection(_ id: Int64) -> Population {
        // Not yet.
        Population(folderID: id)
    }

    /// Whether an item just read from the catalog belongs to this population.
    ///
    /// An ID snapshot is older than the details that are read for it page by
    /// page. Meanwhile an item may have moved to another folder, and then it must
    /// not show up in this view.
    ///
    /// - Parameter folder: The folder of this population. Paths are compared
    ///   without regard to spelling, so it doesn't matter if the folder or one
    ///   below it got a new spelling since it was read.
    public func includes(_ item: MediaItem, openFolder folder: Folder) -> Bool {
        folder.id == folderID
            && item.volumeID == folder.volumeID
            && item.path.isInside(folder.path)
            && (includesSubfolders || item.folderID == folderID)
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

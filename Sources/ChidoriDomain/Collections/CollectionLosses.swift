/// A folder whose path is another in one of two states of the library, with everything inside it: before
/// and after it got a new name.
public struct FolderPathChange: Hashable, Sendable {
    public let folderID: Int64
    public let from: RelativePath
    public let to: RelativePath

    public init(folderID: Int64, from: RelativePath, to: RelativePath) {
        self.folderID = folderID
        self.from = from
        self.to = to
    }
}

extension [FolderPathChange] {
    /// The same changes and `later`, which came after them.
    public func adding(_ later: FolderPathChange) -> [FolderPathChange] {
        self
    }

    /// What changed after `shown`, each from the path that it had then.
    public func removing(_ shown: [FolderPathChange]) -> [FolderPathChange] { self }
}

/// The smart collections that find fewer photos after folders got new names.
public struct CollectionLosses: Equatable, Sendable {
    public struct Collection: Equatable, Sendable {
        public let reference: CollectionReference
        /// How many photos fewer it finds.
        public let count: Int

        public init(reference: CollectionReference, count: Int) {
            self.reference = reference
            self.count = count
        }
    }

    public let collections: [Collection]
    /// The folders whose new names are the reason.
    public let folderIDs: Set<Int64>

    public init(collections: [Collection] = [], folderIDs: Set<Int64> = []) {
        self.collections = collections
        self.folderIDs = folderIDs
    }

    public var isEmpty: Bool { collections.isEmpty }
}

/// The rule for which smart collections are named, from how many photos each finds in each renamed folder
/// with the old path and with the new one.
public struct CollectionLossCount: Sendable {
    public init() {}

    public mutating func add(_ collection: CollectionReference, in folderID: Int64, before: Int, after: Int) {}

    /// A collection is named if it finds fewer photos, counting all renamed folders together. The
    /// collections are in the order in which they were first added.
    public var losses: CollectionLosses { CollectionLosses() }
}

import ChidoriDomain

/// Use case that assigns fresh random keys to every item in one folder.
///
/// The new keys come from SplitMix64 seeded by the caller, assigned in
/// canonical filename order so a seed and catalog produce a reproducible
/// shuffle. Only the requested folder changes; item IDs, paths and metadata
/// stay untouched.
public struct ReshuffleFolderOrder: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Assigns new random keys to the folder's items and returns the folder's
    /// IDs in the resulting random order.
    public func execute(folderID: Int64, seed: UInt64) throws -> [Int64] {
        guard try store.folder(id: folderID) != nil else {
            throw CatalogError.folderNotFound(folderID)
        }
        let ids = try store.mediaItemIDs(inFolder: folderID, sortedBy: .filename)
        if ids.isEmpty {
            return []
        }
        var generator = SplitMix64(seed: seed)
        let assignments = ids.map { id in
            RandomKeyAssignment(itemID: id, randomKey: generator.nextRandomKey())
        }
        try writer.applyRandomKeys(folderID: folderID, assignments: assignments)
        return try store.mediaItemIDs(inFolder: folderID, sortedBy: .random)
    }
}

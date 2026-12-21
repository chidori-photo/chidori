import ChidoriDomain

/// Use case: add the catalog's single root folder on a volume.
///
/// The domain check gives a clear typed error before any write; the
/// `CatalogWriter` adapter re-checks atomically inside its transaction so a
/// race cannot create a second root. The newly added root is `notIndexed`
/// until an explicit index scope queues it (decision 0015).
public struct AddRootFolder: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Adds the root folder described by `command`.
    /// - Throws: `CatalogError.rootFolderAlreadyExists` when the catalog already
    ///   has a root folder; storage details stay behind typed `CatalogError`.
    public func execute(_ command: AddRootFolderCommand) throws -> RootFolder {
        if try store.rootFolder() != nil {
            throw CatalogError.rootFolderAlreadyExists
        }
        return try writer.addRootFolder(command)
    }
}

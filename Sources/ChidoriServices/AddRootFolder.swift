// Stub entry point for the AddRootFolder use case; implementation follows tests.

import ChidoriDomain

public struct AddRootFolder: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Fails until the use case is implemented.
    public func execute(_ command: AddRootFolderCommand) throws -> RootFolder {
        throw CatalogError.storageFailure
    }
}

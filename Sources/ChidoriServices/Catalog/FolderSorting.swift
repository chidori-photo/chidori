import ChidoriDomain

/// Use case that assigns fresh random keys to every item in one folder.
public struct ReshuffleFolderOrder: Sendable {
    private let store: any CatalogStore
    private let writer: any CatalogWriter

    public init(store: any CatalogStore, writer: any CatalogWriter) {
        self.store = store
        self.writer = writer
    }

    /// Stub: reshuffles the folder deterministically from `seed`.
    public func execute(folderID: Int64, seed: UInt64) throws -> [Int64] {
        throw CatalogError.storageFailure
    }
}

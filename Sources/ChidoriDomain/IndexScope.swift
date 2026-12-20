// Stub entry point for explicit index scope; implementation follows tests.

/// The part of the root folder the user chose to index (decision 0015).
public struct IndexScope: Hashable, Sendable {
    private init() {}

    /// Index the whole root and every known descendant.
    public static let everything = IndexScope()

    /// Index one or more selected folders and their known descendants.
    public static func folders(_ folderIDs: [Int64]) throws -> IndexScope {
        throw CatalogError.storageFailure
    }

    public var isEverything: Bool {
        false
    }

    public var selectedFolderIDs: Set<Int64> {
        []
    }

    /// Resolves this scope against known folders into state transitions.
    public func plan(rootID: Int64, folders: [Folder]) throws -> IndexScopePlan {
        throw CatalogError.storageFailure
    }
}

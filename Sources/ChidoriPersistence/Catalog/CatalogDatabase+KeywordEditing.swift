import ChidoriDomain
import ChidoriServices

/// Renaming and deleting keywords (decision 0021, sections 5 and 6).
extension CatalogDatabase {
    public func keywordDeletionSize(of keywordID: Int64) throws -> KeywordDeletionSize {
        throw CatalogError.storageFailure
    }

    public func renameKeyword(_ keywordID: Int64, to name: KeywordName) throws -> KeywordRename {
        throw CatalogError.storageFailure
    }

    public func deleteKeyword(_ keywordID: Int64) throws -> KeywordChange {
        throw CatalogError.storageFailure
    }
}

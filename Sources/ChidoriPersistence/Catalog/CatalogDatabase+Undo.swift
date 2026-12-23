import ChidoriDomain
import ChidoriServices

/// Undoing changes to labels and keywords (decision 0021, section 4).
extension CatalogDatabase {
    public func undo(_ change: AnnotationChange) throws -> UndoneChange {
        throw CatalogError.storageFailure
    }
}

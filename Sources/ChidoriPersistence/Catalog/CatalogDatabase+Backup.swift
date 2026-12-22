import GRDB
import ChidoriServices

/// Copies the open catalog for a backup. Not implemented yet.
extension CatalogDatabase: CatalogCopier {
    public func copyCatalog(toFileAtPath path: String) throws -> Int {
        try copyCatalog(toFileAtPath: path, preparingCopy: { _ in })
    }

    @discardableResult
    func copyCatalog(
        toFileAtPath path: String,
        preparingCopy: @escaping @Sendable (Database) throws -> Void
    ) throws -> Int {
        throw CatalogBackupError.tookTooLong
    }
}

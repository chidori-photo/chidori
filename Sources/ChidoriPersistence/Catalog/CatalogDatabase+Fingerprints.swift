import ChidoriDomain
import ChidoriServices

/// Fingerprints of labeled items for `CatalogDatabase`.
extension CatalogDatabase {
    static let labeledItemsWithoutFingerprintSQL = "SELECT id FROM media_items WHERE ? IS NULL"

    public func labeledItemIDsWithoutFingerprint(inFolders folderIDs: [Int64]) throws -> [Int64] {
        []
    }

    public func saveFingerprint(_ fingerprint: ContentFingerprint, of item: MediaItem) throws -> Bool {
        false
    }
}

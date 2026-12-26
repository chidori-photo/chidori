import GRDB
import ChidoriDomain
import ChidoriServices

/// Counting the photos and videos of all folders at once.
extension CatalogDatabase: PhotoCountCatalog {
    public func photoCounts() async throws -> [PhotoCount] {
        do {
            // As for a filter, the asynchronous `read` interrupts SQLite when the task is
            // canceled.
            return try await dbQueue.read { db in
                var counts: [PhotoCount] = []
                // Reuses one row, which a list of all rows would copy.
                let rows = try Row.fetchCursor(db, sql: Self.photoCountsSQL)
                while let row = try rows.next() {
                    guard let state = IndexState(rawValue: row["index_state"]) else {
                        throw CatalogError.invalidStoredData
                    }
                    counts.append(PhotoCount(
                        folderID: row["id"], parentID: row["parent_id"], indexState: state,
                        itemCount: row["item_count"]
                    ))
                }
                return counts
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// Reads only the index of the shuffles, which has the folder, whether the file is missing
    /// and the kind of each item. Grouping all items first takes longer
    /// (docs/benchmarks/photo-counts.md).
    ///
    /// A folder gets its ID after the one it is in and never moves to another, so this order
    /// has every folder after its parent.
    static let photoCountsSQL = """
        SELECT id, parent_id, index_state,
            (SELECT COUNT(*) FROM media_items
             WHERE folder_id = folders.id AND is_missing = 0 AND kind <> 'unsupported') AS item_count
        FROM folders ORDER BY id
        """

    public func photoCountsOfKeywords() async throws -> [Int64: Int] { [:] }

    static let uncountedItemsSQL = "SELECT 1"
    static let keywordsByItemSQL = "SELECT 1"
}

import GRDB
import ChidoriDomain
import ChidoriServices

/// Counting the photos and videos of all folders at once, of all keywords, and of those shown of a smart
/// collection. `CatalogDatabase+SmartCollectionItems.swift` counts what the rules of one find.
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

    public func photoCountsOfKeywords() async throws -> [Int64: Int] {
        do {
            return try await dbQueue.read { db in
                var keywords: [(id: Int64, parentID: Int64?)] = []
                let rows = try Row.fetchCursor(db, sql: "SELECT id, parent_id FROM keywords")
                while let row = try rows.next() {
                    keywords.append((row[0], row[1]))
                }
                guard !keywords.isEmpty else {
                    return [:]
                }
                var count = KeywordPhotoCount(keywords: keywords)
                let uncounted = try Int64.fetchSet(db, sql: Self.uncountedItemsSQL)
                var itemID: Int64?
                var keywordIDs: [Int64] = []
                func addItem() {
                    if let itemID, !uncounted.contains(itemID) {
                        count.addItem(with: keywordIDs)
                    }
                    // Keeps its memory, which a new array for each item would ask for again.
                    keywordIDs.removeAll(keepingCapacity: true)
                }
                let links = try Row.fetchCursor(db, sql: Self.keywordsByItemSQL)
                while let link = try links.next() {
                    let next: Int64 = link[0]
                    if next != itemID {
                        addItem()
                        itemID = next
                    }
                    keywordIDs.append(link[1])
                }
                addItem()
                return count.totals
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    public func photoCount(ofItems itemIDs: [Int64]) async throws -> Int {
        do {
            let uncounted = try await dbQueue.read { try Int64.fetchSet($0, sql: Self.uncountedItemsSQL) }
            // After the read, so that others get its connection.
            return itemIDs.count { !uncounted.contains($0) }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// The items that don't count: missing ones and unsupported files. They are few, and
    /// finding them in the index of the shuffles takes much less time than looking up each item
    /// that has a keyword (docs/benchmarks/photo-counts.md).
    static let uncountedItemsSQL = "SELECT id FROM media_items WHERE is_missing = 1 OR kind = 'unsupported'"

    /// All keywords of an item before those of the next one. That is the order of the primary
    /// key, so SQLite sorts nothing.
    static let keywordsByItemSQL = "SELECT item_id, keyword_id FROM media_item_keywords ORDER BY item_id"
}

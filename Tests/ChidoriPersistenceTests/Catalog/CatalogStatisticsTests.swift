import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// With millions of photos, reading their rows or sorting them would take most of the time. An
/// index has the folders, sizes and keywords in the order in which they are counted.
@Test func statisticsReadOnlyIndexesAndSortNothing() throws {
    let database = try makeDatabase()
    func plan(_ sql: String) throws -> [String] { try database.read { try queryPlan($0, sql) } }
    #expect(try plan(CatalogDatabase.folderPhotoCountsSQL) == [
        "SCAN media_items USING COVERING INDEX idx_media_items_shuffle",
        "CORRELATED SCALAR SUBQUERY 1",
        "SEARCH media_item_keywords USING PRIMARY KEY (item_id=?)",
    ])
    let uncounted = ["LIST SUBQUERY 1", "SCAN media_items USING COVERING INDEX idx_media_items_shuffle", "CREATE BLOOM FILTER"]
    for sizes in [CatalogDatabase.photoSizeCountsSQL, CatalogDatabase.videoSizeCountsSQL] {
        #expect(try plan(sizes) == ["SCAN media_items USING COVERING INDEX idx_media_items_file_size"] + uncounted)
    }
    #expect(try plan(CatalogDatabase.itemsWithKeywordCountSQL) == ["SCAN media_item_keywords"] + uncounted)
    #expect(try plan(CatalogDatabase.keywordOwnPhotoCountsSQL)
        == ["SCAN media_item_keywords USING COVERING INDEX idx_media_item_keywords_keyword"] + uncounted)
}

/// Closing the statistics window cancels its read before it ends.
@Test func aCanceledStatisticsReadStops() async throws {
    let database = try makeDatabase()
    try await database.dbQueue.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        db.trace { event in
            guard "\(event)".contains("media_items") else { return }
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    let read = Task { try await database.statistics() }
    await #expect(throws: CancellationError.self) { _ = try await read.value }
}

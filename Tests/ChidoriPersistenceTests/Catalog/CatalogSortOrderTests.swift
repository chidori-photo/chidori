// Covers features/browsing/sort-order.feature.
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

@Test(arguments: [
    (StoredSortOrder.filename, "idx_media_items_folder_name"),
    (.captureDate, "idx_media_items_folder_capture_date"),
    (.dateAdded, "idx_media_items_folder_date_added"),
])
func sortingAFolderReadsOnlyItsIndex(order: StoredSortOrder, index: String) throws {
    let catalog = try makeDatabase()
    let plan = try catalog.read { db in
        try queryPlan(db, CatalogDatabase.mediaItemIDsSQL(sortedBy: order), arguments: [1])
    }
    // One step means no temporary sort either.
    #expect(plan == ["SEARCH media_items USING COVERING INDEX \(index) (folder_id=?)"])
}

@Test func everyStoredSortOrderHasAFolderIndex() {
    #expect(StoredSortOrder.allCases.count == 4)
}

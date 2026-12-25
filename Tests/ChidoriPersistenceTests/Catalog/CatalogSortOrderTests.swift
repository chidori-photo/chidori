// Covers features/browsing/sort-order.feature.
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

@Test func everyStoredSortOrderUsesItsCoveringFolderIndex() throws {
    let catalog = try makeDatabase()
    let indexes: [StoredSortOrder: String] = [
        .filename: "idx_media_items_folder_name",
        .captureDate: "idx_media_items_folder_capture_date",
        .dateModified: "idx_media_items_folder_modified_at",
        .dateAdded: "idx_media_items_folder_date_added",
    ]
    #expect(Set(indexes.keys) == Set(StoredSortOrder.allCases))
    for order in StoredSortOrder.allCases {
        let index = try #require(indexes[order], "\(order) has no index")
        let plan = try catalog.read { db in
            try queryPlan(db, CatalogDatabase.mediaItemIDsSQL(sortedBy: order), arguments: [1])
        }
        // One step means no temporary sort either.
        #expect(
            plan == ["SEARCH media_items USING COVERING INDEX \(index) (folder_id=?)"],
            "\(order)")
    }
}

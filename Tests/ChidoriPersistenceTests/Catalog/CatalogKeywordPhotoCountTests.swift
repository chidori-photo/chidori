// Covers "Counting never holds me up" in features/labeling/keyword-counts.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// With a million photos that have keywords, looking up each of them would take many times as
/// long (docs/benchmarks/photo-counts.md).
@Test func countingTheKeywordsReadsOnlyIndexes() throws {
    let database = try makeDatabase()
    let others = try database.read { try queryPlan($0, CatalogDatabase.uncountedItemsSQL) }
    #expect(others == ["SCAN media_items USING COVERING INDEX idx_media_items_shuffle"])
    // Photo by photo without sorting, because the primary key begins with the photo.
    let links = try database.read { try queryPlan($0, CatalogDatabase.keywordsByItemSQL) }
    #expect(links == ["SCAN media_item_keywords"])
}

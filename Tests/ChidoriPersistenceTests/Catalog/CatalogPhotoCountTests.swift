// Covers "Counting never holds me up" in features/browsing/photo-counts.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// With 3,500,000 photos, reading their rows would take many times as long as reading an index
/// that has everything it needs (docs/benchmarks/photo-counts.md).
@Test func countingReadsOnlyAnIndexOfThePhotos() throws {
    let plan = try makeDatabase().read { try queryPlan($0, CatalogDatabase.photoCountsSQL) }
    let photos = plan.filter { $0.contains("media_items") }
    #expect(photos == ["SEARCH media_items USING COVERING INDEX idx_media_items_shuffle (folder_id=? AND is_missing=?)"])
    // The folders come in the order of their IDs without being sorted.
    #expect(!plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
}

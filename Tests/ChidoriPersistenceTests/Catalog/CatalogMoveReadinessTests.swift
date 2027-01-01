// Covers "Finding out never holds me up" in features/labeling/move-a-folder.feature.
import GRDB
import Testing
@testable import ChidoriPersistence

/// With 3,500,000 photos, going through the rows of all would take many times as long.
@Test func theAnswerAboutAMoveIsFoundWithIndexes() throws {
    let database = try makeDatabase()
    func photos(_ sql: String, _ arguments: StatementArguments = ["[]"]) throws -> [String] {
        try database.read { try queryPlan($0, sql, arguments: arguments) }.filter { $0.contains("media_items") || $0.contains("other") }
    }
    #expect(try photos(CatalogDatabase.labeledPhotosSQL).filter { !$0.contains("media_item_keywords") } == [
        "SEARCH media_items USING INDEX idx_media_items_shuffle (folder_id=? AND is_missing=?)",
        "SEARCH other USING COVERING INDEX idx_media_items_file_size (file_size=?)",
    ])
    #expect(try photos(CatalogDatabase.photosOfSizesSQL, ["[]", "[]"]).filter { !$0.contains("media_item_keywords") }
        == ["SEARCH media_items USING INDEX idx_media_items_file_size (file_size=?)"])
    #expect(try photos(CatalogDatabase.filesInTwoSpellingsSQL)
        == ["SEARCH media_items USING INDEX idx_media_items_other_name (folder_id=?)"])
    // Newer versions of SQLite add "EXISTS" to the same plan.
    #expect(try photos(CatalogDatabase.foldersWithContentSQL).map { $0.replacing(" EXISTS", with: "") }
        == ["SEARCH media_items USING INDEX idx_media_items_shuffle (folder_id=? AND is_missing=?)"])
}

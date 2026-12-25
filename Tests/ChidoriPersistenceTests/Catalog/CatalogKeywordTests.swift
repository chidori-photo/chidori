// Covers features/labeling/keywords.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// A catalog with a photo for each of the IDs 1 to 3, in the root folder.
private func makeCatalog(path: String = ":memory:") throws -> CatalogDatabase {
    let catalog = try CatalogDatabase(path: path)
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        for number in 1...3 {
            try insertMediaItem(db, displayName: "\(number).jpg", canonicalName: "\(number).jpg")
        }
    }
    return catalog
}

private func add(_ typed: String, to catalog: CatalogDatabase, items: [Int64] = [1]) throws -> KeywordChange {
    let choices = try #require(try catalog.keywordTree().read(KeywordPath.list(in: typed)).choices)
    return try catalog.addKeywords(choices, to: catalog.mediaItems(ids: items))
}

private func linkCount(_ catalog: CatalogDatabase) throws -> Int? {
    try catalog.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM media_item_keywords") }
}

@Test func keywordsSurviveReopeningTheCatalog() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-keywords-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    let catalog = try makeCatalog(path: path)
    #expect(try catalog.keywordTree().keywords.isEmpty)
    let new = try add("Italy > Rome, Café", to: catalog).newKeywords.map(\.id)
    try #require(new.count == 3)

    let reopened = try CatalogDatabase(path: path)
    #expect(try reopened.keywordTree() == catalog.keywordTree())
    #expect(try reopened.keywordTree().path(of: new[1]).map(\.name.text) == ["Italy", "Rome"])
    #expect(try reopened.keywordCounts(ofItems: [1, 2]).onAll == [new[1]: 1, new[2]: 1])
    #expect(try reopened.mediaItems(inFolder: 1).map(\.hasKeywords) == [true, false, false])
}

/// A name that came back differently would make the whole tree unreadable.
@Test func pastedNamesAreStoredWithoutInvisibleCharacters() throws {
    let catalog = try makeCatalog()
    let flag = "🏴\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
    let new = try add("Ro\0me\u{200B}, ❤\u{FE0F}, \(flag), \u{200D}", to: catalog).newKeywords
    #expect(new.map { Array($0.name.text.utf8) } == ["Rome", "❤\u{FE0F}", flag].map { Array($0.utf8) })
    #expect(try catalog.keywordTree().keywords.sorted { $0.id < $1.id } == new)
    #expect(try add("\u{FEFF}rome, ❤", to: catalog, items: [2]).newKeywords.isEmpty)
}

/// The domain checks all of this first. SQLite does it again, in case of a mistake.
@Test(arguments: [
    // One name twice under the same parent, and at the top.
    "INSERT INTO keywords (parent_id, name, canonical_name) VALUES (1, 'ROME', 'rome')",
    "INSERT INTO keywords (parent_id, name, canonical_name) VALUES (NULL, 'ITALY', 'italy')",
    "INSERT INTO keywords (parent_id, name, canonical_name) VALUES (NULL, '', '')",
    "INSERT INTO keywords (parent_id, name, canonical_name) VALUES (99, 'Lost', 'lost')",
    // Inside itself: directly, and through the one inside it.
    "UPDATE keywords SET parent_id = 1 WHERE id = 1",
    "UPDATE keywords SET parent_id = 3 WHERE id = 1",
    // Still in use.
    "DELETE FROM keywords WHERE id = 3",
    "DELETE FROM keywords WHERE id = 1",
    "DELETE FROM media_items WHERE id = 1",
    "INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 3)",
])
func theCatalogRefusesWhatWouldDamageKeywords(sql: String) throws {
    let catalog = try makeCatalog()
    #expect(try add("Italy > Rome > Forum", to: catalog).newKeywords.map(\.id) == [1, 2, 3])
    let before = try catalog.keywordTree()
    let error = #expect(throws: DatabaseError.self) { try catalog.write { try $0.execute(sql: sql) } }
    #expect(error?.resultCode == .SQLITE_CONSTRAINT)
    #expect(try catalog.keywordTree() == before)
    #expect(try linkCount(catalog) == 1)
}

/// As if a match forgot them. Nothing of the transaction may be left.
@Test func aMatchThatForgetsTheKeywordsFailsAsAWhole() throws {
    let catalog = try makeCatalog()
    _ = try add("Rome", to: catalog)
    let error = #expect(throws: DatabaseError.self) {
        try catalog.write { db in
            try db.execute(sql: "UPDATE media_items SET display_name = 'x' WHERE id = 2")
            try db.execute(sql: "DELETE FROM media_items WHERE id = 1")
        }
    }
    #expect(error?.resultCode == .SQLITE_CONSTRAINT)
    #expect(try catalog.mediaItems(inFolder: 1).map(\.displayName) == ["1.jpg", "2.jpg", "3.jpg"])
    #expect(try linkCount(catalog) == 1)
}

/// SQLite never gives an ID out again, so undo can bring a deleted keyword back.
@Test func theIDOfADeletedKeywordIsNeverUsedAgain() throws {
    let catalog = try makeCatalog()
    _ = try add("Rome", to: catalog)
    try catalog.write { try $0.execute(sql: "DELETE FROM media_item_keywords; DELETE FROM keywords") }
    #expect(try add("Paris", to: catalog).newKeywords.map(\.id) == [2])
}

@Test(arguments: [
    "UPDATE keywords SET name = 'a,b', canonical_name = 'a,b'",
    "UPDATE keywords SET name = ' Rome'",
    "UPDATE keywords SET name = 'Rome' || char(8203)",
    "UPDATE keywords SET canonical_name = 'paris'",
])
func aDamagedKeywordIsReported(sql: String) throws {
    let catalog = try makeCatalog()
    _ = try add("Rome", to: catalog)
    try catalog.write { try $0.execute(sql: sql) }
    #expect(throws: CatalogError.invalidStoredData) { try catalog.keywordTree() }
}

@Test func theKeywordsOfASelectionAreFoundThroughAnIndex() throws {
    let catalog = try makeCatalog()
    let plan = try catalog.read { try queryPlan($0, CatalogDatabase.keywordCountsSQL, arguments: ["[1]"]) }
    #expect(plan == [
        "SCAN selected VIRTUAL TABLE INDEX 1:",
        "SEARCH links USING PRIMARY KEY (item_id=?)",
        "SEARCH items USING INTEGER PRIMARY KEY (rowid=?)",
        "USE TEMP B-TREE FOR GROUP BY",
    ])
    let itemPlan = try catalog.read { try queryPlan($0, CatalogDatabase.itemCountsSQL, arguments: ["[1]"]) }
    #expect(itemPlan == [
        "SCAN selected VIRTUAL TABLE INDEX 1:",
        "SEARCH items USING INTEGER PRIMARY KEY (rowid=?)",
        "USE TEMP B-TREE FOR GROUP BY",
    ])
}

/// Every folder that is opened or checked asks this for each of its items.
@Test func itemsFindOutWhetherTheyHaveKeywordsThroughAnIndex() throws {
    let catalog = try makeCatalog()
    for sql in [
        "SELECT \(CatalogDatabase.mediaItemColumns) FROM media_items WHERE folder_id = 1",
        CatalogDatabase.itemsByNameSQL(nameCount: 1),
    ] {
        let plan = try catalog.read { db in
            try queryPlan(db, sql, arguments: sql.contains("?") ? [1, "a"] : [])
        }
        let links = plan.filter { $0.contains("media_item_keywords") }
        #expect(!links.isEmpty)
        #expect(links.allSatisfy { $0 == "SEARCH media_item_keywords USING PRIMARY KEY (item_id=?)" }, "\(plan)")
        #expect(!plan.contains { $0.hasPrefix("SCAN") && !$0.contains("CONSTANT ROW") }, "\(plan)")
    }
}

/// A step of the undo history stays in memory, and an array for each photo would take
/// more of it than the photos (features/labeling/undo.feature).
@Test func photosWithTheSameKeywordsShareOneListInMemory() throws {
    let catalog = try makeCatalog()
    func lists(_ change: KeywordChange) -> Set<UnsafePointer<Int64>?> {
        Set(change.photos.map { $0.keywordIDs.withUnsafeBufferPointer(\.baseAddress) })
    }
    let added = try add("Rome, Family", to: catalog, items: [1, 2, 3])
    #expect(added.photos.count == 3)
    #expect(lists(added).count == 1)
    guard case .keywords(let removed) = try catalog.undo(.keywords(added)).change else {
        Issue.record("Undoing keywords changed something else")
        return
    }
    #expect(removed.photos.count == 3)
    #expect(lists(removed).count == 1)
    #expect(MemoryLayout<KeywordChange.Photo>.stride == 32)
    #expect(MemoryLayout<ColorLabelChange.Photo>.stride == 32)
}

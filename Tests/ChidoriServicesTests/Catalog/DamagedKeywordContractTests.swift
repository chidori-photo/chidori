// Covers features/labeling/edit-keywords.feature.
//
// Something other than chidori changed the catalog, so that its keywords are no tree anymore
// (D10). The window can't show them then, but a change to a keyword that has nothing to do
// with the damage must still work, above all undo.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private extension UndoTest {
    func ids(_ typed: String, _ names: String...) async throws -> [Int64] {
        let new = try await add(typed, to: 1).newKeywords
        return try names.map { name in try #require(new.first { $0.name.text == name }, "\(name)").id }
    }

    /// Reads one keyword, because all of them together are refused.
    func keyword(_ id: Int64) throws -> Keyword? {
        if let fake = catalog as? FakeCatalog { return fake.storedKeywords[id] }
        return try #require(catalog as? CatalogDatabase).read { try CatalogDatabase.findKeyword($0, id: id) }
    }

    /// Puts two keywords into the catalog that are inside each other.
    func addLoop(_ first: Int64, _ second: Int64) throws {
        if let fake = catalog as? FakeCatalog {
            fake.storedKeywords[first] = Keyword(id: first, parentID: second, name: try KeywordName("Loop"))
            fake.storedKeywords[second] = Keyword(id: second, parentID: first, name: try KeywordName("Knot"))
        } else {
            // The trigger against loops only looks at moves.
            try change("""
                PRAGMA defer_foreign_keys = ON;
                INSERT INTO keywords (id, parent_id, name, canonical_name)
                VALUES (\(first), \(second), 'Loop', 'loop'), (\(second), \(first), 'Knot', 'knot');
                """)
        }
    }

    func change(_ sql: String) throws {
        try #require(catalog as? CatalogDatabase).write { try $0.execute(sql: sql) }
    }

    func move(_ id: Int64, into parentID: Int64) async throws {
        _ = try await changes.addKeywords(
            [.existing(id)], moving: [KeywordMove(id, into: .existing(parentID))], to: items(2))
    }
}

@Test(arguments: CatalogKind.allCases)
func aLoopLeavesTheOtherKeywordsAsTheyWere(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let ids = try await test.ids("Italy > Rome, Italy > Pisa, Travel", "Italy", "Rome", "Pisa", "Travel")
    let (italy, rome, pisa, travel) = (ids[0], ids[1], ids[2], ids[3])
    let (loop, knot) = (Int64(101), Int64(102))
    try test.addLoop(loop, knot)
    #expect(throws: CatalogError.self) { try test.keywords.all() }

    await #expect(throws: CatalogError.keywordNameTaken(by: rome)) {
        try await test.changes.renameKeyword(pisa, to: "ROME")
    }
    await #expect(throws: CatalogError.keywordNameTaken(by: knot)) {
        // Inside Loop, next to Knot.
        try await test.changes.renameKeyword(travel, to: "Knot")
        try await test.move(travel, into: loop)
    }
    _ = try await test.changes.undo()
    await #expect(throws: CatalogError.invalidKeywordTree) { try await test.move(italy, into: rome) }

    _ = try await test.changes.renameKeyword(pisa, to: "Siena")
    _ = try await test.changes.renameKeyword(loop, to: "Ring")
    try await test.move(italy, into: travel)
    try await test.move(travel, into: loop)
    #expect(try test.keyword(pisa)?.name.text == "Siena" && test.keyword(loop)?.name.text == "Ring")
    #expect(try test.keyword(italy)?.parentID == travel && test.keyword(travel)?.parentID == loop)
    for _ in 1...4 {
        let undone = try #require(try await test.changes.undo()).undone
        #expect(undone.notMoved.isEmpty && undone.takenName == nil)
    }
    #expect(try test.keyword(pisa)?.name.text == "Pisa" && test.keyword(loop)?.name.text == "Loop")
    #expect(try test.keyword(italy)?.parentID == nil && test.keyword(travel)?.parentID == nil)
    // Taking one of the two out ends the loop.
    try await test.move(loop, into: travel)
    #expect(try test.keywords.all().path(of: knot).map(\.name.text) == ["Travel", "Loop", "Knot"])
}

/// Only in SQLite, because a `KeywordName` can't be damaged. The keyword still has its place, and
/// takes the name that it is compared with.
@Test func aNameThatCannotBeReadLeavesTheOtherKeywordsAsTheyWere() async throws {
    let test = try UndoTest(.grdb)
    let ids = try await test.ids(
        "Italy > Rome > Forum, Italy > Pisa, Japan, Café, Bar", "Italy", "Rome", "Forum", "Pisa", "Japan", "Café", "Bar")
    let (italy, rome, forum, pisa, japan, cafe, bar) = (ids[0], ids[1], ids[2], ids[3], ids[4], ids[5], ids[6])
    try test.change("""
        UPDATE keywords SET name = ' Rome' WHERE id = \(rome);
        UPDATE keywords SET canonical_name = 'cafe' || char(769) WHERE id = \(bar);
        """)
    #expect(throws: CatalogError.invalidStoredData) { try test.keywords.all() }

    await #expect(throws: CatalogError.invalidStoredData) { try await test.changes.renameKeyword(rome, to: "Roma") }
    await #expect(throws: CatalogError.keywordNameTaken(by: rome)) {
        try await test.changes.renameKeyword(pisa, to: "rome")
    }
    for target in [rome, forum] {
        await #expect(throws: CatalogError.invalidKeywordTree) { try await test.move(italy, into: target) }
    }
    _ = try await test.changes.renameKeyword(japan, to: "Nippon")
    // SQLite compares bytes, so the other spelling of "café" isn't in the way.
    _ = try await test.changes.renameKeyword(cafe, to: "CAFÉ")
    try await test.move(japan, into: rome)
    #expect(try test.keyword(japan) == Keyword(id: japan, parentID: rome, name: try KeywordName("Nippon")))
    #expect(try test.keyword(cafe)?.name.text == "CAFÉ")
    for _ in 1...3 {
        let undone = try #require(try await test.changes.undo()).undone
        #expect(undone.notMoved.isEmpty && undone.takenName == nil)
    }
    #expect(try test.keyword(japan) == Keyword(id: japan, parentID: nil, name: try KeywordName("Japan")))
    #expect(try test.keyword(cafe)?.name.text == "Café")
}

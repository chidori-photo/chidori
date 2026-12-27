// Covers no feature file: only the takeover from LightCraft creates keywords like this (#470).
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

private func makeCatalog() throws -> CatalogDatabase {
    let catalog = try CatalogDatabase(path: ":memory:")
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, displayName: "1.jpg", canonicalName: "1.jpg")
    }
    return catalog
}

/// Every keyword with those above it. As scalars, because `==` ignores how an accent is stored.
private func allPaths(_ catalog: CatalogDatabase) throws -> Set<[[Unicode.Scalar]]> {
    let tree = try catalog.keywordTree()
    return Set(tree.keywords.map { tree.path(of: $0.id).map { Array($0.name.text.unicodeScalars) } })
}

private func scalars(_ paths: [[String]]) -> Set<[[Unicode.Scalar]]> {
    Set(paths.map { $0.map { Array($0.unicodeScalars) } })
}

@Test func everyLevelOfANewKeywordIsCreatedWithoutAPhoto() throws {
    let catalog = try makeCatalog()
    let paths = [["Places", "Italy", "Rome", "Forum"], ["Places", "France"], ["Family", "Rome"]]
    let created = try catalog.createKeywords(paths)

    #expect(try allPaths(catalog) == scalars([
        ["Places"], ["Places", "Italy"], ["Places", "Italy", "Rome"], ["Places", "Italy", "Rome", "Forum"],
        ["Places", "France"], ["Family"], ["Family", "Rome"],
    ]))
    #expect(created.newKeywords.map(\.name.text) == ["Places", "Italy", "Rome", "Forum", "France", "Family", "Rome"])
    // The last keyword of each path is the one that photos get.
    let tree = try catalog.keywordTree()
    #expect(created.keywordIDs.map { tree.path(of: $0).map(\.name.text) } == paths)
    #expect(try catalog.keywordCounts(ofItems: [1]).onAll.isEmpty)
}

@Test func existingKeywordsAreFoundInAnyCaseAndWithAnyFormOfAccents() throws {
    let catalog = try makeCatalog()
    let first = try catalog.createKeywords([["Caf\u{E9}", "Rome"], ["Cafe"]])
    try #require(first.keywordIDs.count == 2)
    let before = try allPaths(catalog)

    // Another case, and the accent as a character of its own. "Cafe" without it is another name.
    let again = try catalog.createKeywords([["CAFE\u{301}", "rome"], ["cafe"], ["cafe\u{301}"]])
    #expect(again.newKeywords.isEmpty)
    #expect(again.keywordIDs == first.keywordIDs + first.newKeywords.prefix(1).map(\.id))
    #expect(try allPaths(catalog) == before)

    // Only what is missing below an existing one is new.
    let more = try catalog.createKeywords([["caf\u{E9}", "ROME", "Bar"]])
    #expect(more.newKeywords.map(\.name.text) == ["Bar"])
    #expect(more.newKeywords.map(\.parentID) == first.keywordIDs.prefix(1).map { $0 })
}

@Test func oneRefusedNameCreatesNothingAndAllOfThemAreReported() throws {
    let catalog = try makeCatalog()
    _ = try catalog.createKeywords([["Italy"]])
    let before = try allPaths(catalog)

    let error = #expect(throws: RefusedKeywordNames.self) {
        try catalog.createKeywords([
            ["Places", "France"], ["Places", "Smith, John", "a<b"], ["Family", " \u{200B}"], [], ["Rome"],
        ])
    }
    #expect(error?.refusals == [
        .init(path: 1, level: 1, reason: .forbiddenCharacter(",")),
        .init(path: 1, level: 2, reason: .forbiddenCharacter("<")),
        .init(path: 2, level: 1, reason: .emptyName),
        .init(path: 3, level: 0, reason: .emptyName),
    ])
    #expect(try allPaths(catalog) == before)
}

/// As for every other change of the catalog: all of it or nothing.
@Test func aFailureWhileCreatingKeywordsLeavesNone() throws {
    let catalog = try makeCatalog()
    try catalog.write { db in
        try db.execute(sql: """
            CREATE TRIGGER fail BEFORE INSERT ON keywords WHEN NEW.name = 'Rome'
            BEGIN SELECT RAISE(ABORT, 'as if the disk were full'); END
            """)
    }
    #expect(throws: CatalogError.storageFailure) { try catalog.createKeywords([["Family"], ["Italy", "Rome"]]) }
    #expect(try catalog.keywordTree().keywords.isEmpty)
}

// Covers how photos are found in features/browsing/filter.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test(arguments: [
    MediaFilter(keywordIDs: [1]), MediaFilter(keywordIDs: [1, 2, 3]), MediaFilter(labels: [.red, nil]),
    MediaFilter(labels: [nil]), MediaFilter(keywordIDs: [1, 2], labels: [.red, .blue]),
], [false, true])
func filteringOnlyReadsThePhotosOfTheViewAndTheirOwnKeywords(
    filter: MediaFilter, includesSubfolders: Bool
) throws {
    let population = Population(folderID: 1, includesSubfolders: includesSubfolders)
    let query = CatalogDatabase.matchingItemIDs(filter, in: population)
    // Newer versions of SQLite run an `EXISTS` as part of the join and say so. The
    // lookup is the same.
    let plan = try makeDatabase().read { try queryPlan($0, query.sql, arguments: query.arguments) }
        .map { $0.replacing(" EXISTS ", with: " ") }

    func steps(_ table: String) -> [String] {
        plan.filter { $0.hasPrefix("SEARCH \(table) ") || $0.hasPrefix("SCAN \(table)") }
    }
    // The photos of each folder come from an index alone.
    #expect(steps("items").count == 1)
    #expect(steps("items").allSatisfy {
        $0.hasPrefix("SEARCH items USING COVERING INDEX ") && $0.hasSuffix(" (folder_id=?)")
    }, "\(plan)")
    // Without the `+` this ends with "(item_id=? AND keyword_id=?)": a lookup for every
    // photo and every nested keyword.
    let links = Array(repeating: "SEARCH links USING PRIMARY KEY (item_id=?)", count: filter.keywordIDs.count)
    #expect(steps("links") == links, "\(plan)")
    // Finding the nested keywords doesn't read all of them.
    #expect(steps("keywords").count == filter.keywordIDs.count)
    #expect(steps("keywords").allSatisfy { $0.hasSuffix(" INDEX idx_keywords_nested_name (parent_id=?)") }, "\(plan)")
    // They are collected once, not again for every photo. Only the lists made on the
    // way are read as a whole, and nothing is sorted.
    #expect(plan.filter { $0.hasPrefix("SCAN") }.allSatisfy { step in
        step == "SCAN inside" || step.hasPrefix("SCAN wanted") || step == "SCAN CONSTANT ROW"
    }, "\(plan)")
    #expect(!plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
}

/// While nothing matches, no code of chidori runs that could check for this.
@Test func aCanceledFilterStopsInTheMiddleOfTheSearch() async throws {
    let database = try makeDatabase()
    try await database.dbQueue.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        // SQLite calls this when a query starts. The search then cancels its own task,
        // so that no timing is involved.
        db.trace { event in
            guard "\(event)".contains("media_items") else { return }
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    let read = Task {
        try await database.itemIDs(matching: MediaFilter(labels: [.red]), in: Population(folderID: 1))
    }
    await #expect(throws: CancellationError.self) { _ = try await read.value }
}

@Test func aFilterThatCannotReadTheCatalogSaysSo() async throws {
    let database = try makeDatabase()
    try await database.dbQueue.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: "DROP TABLE media_item_keywords")
    }
    let population = Population(folderID: 1)
    #expect(try await database.itemIDs(matching: MediaFilter(labels: [nil]), in: population).isEmpty)
    await #expect(throws: CatalogError.storageFailure) {
        _ = try await database.itemIDs(matching: MediaFilter(keywordIDs: [1]), in: population)
    }
}

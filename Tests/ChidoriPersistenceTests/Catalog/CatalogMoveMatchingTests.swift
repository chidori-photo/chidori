// Covers "Items for matching are found without reading all" in
// features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// Looks at the queries that the catalog really runs, so that no copy of them in a test
/// can differ from them.
@Test func matchingReadsItsItemsWithAnIndex() throws {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, quickHash: Data(repeating: 0xab, count: 32))
        try db.execute(sql: "UPDATE media_items SET is_provisional = 1")
    }
    // GRDB calls the closure for each query. The compiler can't know that nothing else
    // runs at the same time, which is why the list is in a `Mutex`.
    let queries = Mutex<[String]>([])
    try catalog.dbQueue.writeWithoutTransaction { db in
        db.trace { event in
            if case .statement(let statement) = event, statement.sql.contains("FROM media_items") {
                queries.withLock { $0.append(statement.expandedSQL) }
            }
        }
    }

    let size = try #require(try catalog.nextFileSizeToMatch(after: 0))
    let item = try #require(try catalog.itemsToMatch(fileSize: size, after: nil, limit: 10).first)
    #expect(try catalog.itemsToMatch(fileSize: size, after: item, limit: 10).isEmpty)
    #expect(try catalog.mediaItems(fileSize: size, afterID: 0, limit: 10) == [item])
    let fingerprint = try #require(item.contentFingerprint)
    #expect(try catalog.presentItems(
        fileSize: size, fingerprints: [fingerprint], afterID: 0, limit: 10
    ) == [item])
    #expect(try catalog.countsOfItemsToMatch([fingerprint]) == [fingerprint: 1])
    #expect(try catalog.countOfItemsToMatch(fileSize: size) == 1)

    try catalog.dbQueue.writeWithoutTransaction { $0.trace(nil) }
    let sql = queries.withLock { $0 }
    let plans = try catalog.read { db in try sql.map { try queryPlan(db, $0) } }
    let toMatch = "SEARCH media_items USING INDEX idx_media_items_to_match (file_size"
    #expect(plans.map(\.first) == [
        "\(toMatch)>?)",
        "\(toMatch)=? AND (quick_hash,rowid)>(?,?))",
        "\(toMatch)=? AND (quick_hash,rowid)>(?,?))",
        "SEARCH media_items USING INDEX idx_media_items_file_size (file_size=? AND rowid>?)",
        "SEARCH media_items USING INDEX idx_media_items_file_size (file_size=? AND rowid>?)",
        "\(toMatch)=? AND quick_hash=?)",
        "\(toMatch)=? AND quick_hash>?)",
    ])
    // Sorting would read all of them first, however few are wanted.
    #expect(!plans.joined().contains { $0.contains("SCAN media_items") || $0.contains("TEMP B-TREE") })
}

/// Matching asks this for each size, and hundreds of thousands can have to wait.
@Test func whetherASizeHasToWaitIsFoundWithIndexes() throws {
    let plan = try makeDatabase().read { db in
        try Row.fetchAll(
            db, sql: "EXPLAIN QUERY PLAN \(CatalogDatabase.hasToWaitSQL)", arguments: [500, 100]
        ).map { $0["detail"] as String }
    }
    #expect(plan.contains("SEARCH media_items USING INDEX idx_media_items_file_size (file_size=?)"), "\(plan)")
    #expect(plan.contains("SEARCH folders USING INTEGER PRIMARY KEY (rowid=?)"), "\(plan)")
    // The few items of the size are read once, and then only gone through.
    #expect(plan.contains("MATERIALIZE item"), "\(plan)")
    #expect(!plan.contains { $0.contains("SCAN media_items") || $0.contains("SCAN folders") }, "\(plan)")
}

/// Every scheduled rescan looks for twins. It may read the photos with a label and those of
/// their sizes, and never the whole table.
@Test func twinsAreFoundWithIndexes() throws {
    let catalog = try makeDatabase()
    /// The steps that SQLite takes for a query.
    func steps(_ sql: String, _ arguments: StatementArguments) throws -> [String] {
        try catalog.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(sql)", arguments: arguments).map { $0["detail"] }
        }
    }
    let search = "SEARCH twin USING INDEX idx_media_items_file_size (file_size=?)"
    for plan in [
        try steps(CatalogDatabase.itemsWithTwinsSQL, ["[1]", true]),
        try steps(CatalogDatabase.presentTwinsSQL, ["[1]", false, 10]),
    ] {
        #expect(plan.contains(search), "\(plan)")
        #expect(plan.contains { $0.hasPrefix("SEARCH media_items USING INTEGER PRIMARY KEY") }, "\(plan)")
        // The photos of a size are compared with a few hundred given ones through an index.
        #expect(plan.contains { $0.hasPrefix("SEARCH item USING AUTOMATIC") }, "\(plan)")
        #expect(!plan.contains { $0.contains("SCAN media_items") || $0.contains("SCAN twin") }, "\(plan)")
    }
    for sql in [CatalogDatabase.annotatedItemsWithFingerprintSQL, CatalogDatabase.missingItemsToFollowSQL] {
        #expect(try steps(sql, ["[1]"]).first
            == "SEARCH media_items USING INDEX idx_media_items_shuffle (folder_id=? AND is_missing=?)")
    }
}

/// After a first index nearly every photo is provisional. An index of all of them would be
/// written with every new photo, and nothing reads it.
@Test func onlyTheNewPhotosToMatchHaveAnIndex() throws {
    let indexes = try makeDatabase().read { db in
        try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'index' AND sql LIKE '%is_provisional%'
            """)
    }
    #expect(indexes == ["idx_media_items_to_match"])
}

/// The user can set the clock of the Mac back at any time.
@Test(arguments: [[100, 100, 100], [100, 50, 40], [100, 200, 200]])
func aClockThatWasSetBackHidesNoMissingItem(times: [Int64]) throws {
    let clock = FakeClock(0)
    let catalog = try CatalogDatabase(path: ":memory:", clock: clock)
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db, quickHash: Data(repeating: 0xab, count: 32))
        try db.execute(sql: "UPDATE media_items SET color_label = 'red'")
    }
    let id = try #require(try catalog.read { try Int64.fetchOne($0, sql: "SELECT id FROM media_items") })
    func finishRescan() throws { try catalog.recordScheduledRescan(volumeID: 1, at: 1, isComplete: true) }

    clock.set(times[0])
    try finishRescan()
    clock.set(times[1])
    try catalog.markMediaItemsMissing(ids: [id])
    #expect(try catalog.missingItemIDsToFollow(inFolders: [1]) == [id])
    clock.set(times[2])
    try finishRescan()
    #expect(try catalog.missingItemIDsToFollow(inFolders: [1]).isEmpty)
}

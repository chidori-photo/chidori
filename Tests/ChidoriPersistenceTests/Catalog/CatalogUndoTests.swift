// Covers features/labeling/undo.feature.
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Reading each photo by itself would take longer than changing it.
@Test func anUndoReadsAllItsPhotosWithOneQuery() throws {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        for name in ["a.jpg", "b.jpg", "c.jpg"] { try insertMediaItem(db, displayName: name, canonicalName: name) }
    }
    let shown = try catalog.mediaItems(ids: [1, 2, 3])
    let labels = try catalog.setMediaItemColorLabels(shown, label: .red).change
    let rome = KeywordChoice.new(KeywordPath(try KeywordName("Rome")), inside: nil)
    let keywords = try catalog.addKeywords([rome], moving: [], to: shown)
    // GRDB calls the closure for each query, as in `matchingReadsItsItemsWithAnIndex`.
    let queries = Mutex<[String]>([])
    try catalog.dbQueue.writeWithoutTransaction { db in
        db.trace { event in
            if case .statement(let statement) = event, statement.sql.contains("FROM media_items")
                || statement.sql.contains("JOIN media_items") {
                queries.withLock { $0.append(statement.expandedSQL) }
            }
        }
    }
    #expect(try catalog.undo(.keywords(keywords)).change.photoCount == 3)
    #expect(try catalog.undo(.colorLabels(labels)).change.photoCount == 3)
    try catalog.dbQueue.writeWithoutTransaction { $0.trace(nil) }

    let sql = queries.withLock { $0 }
    #expect(sql.count == 2)
    for plan in try catalog.read({ db in try sql.map { try queryPlan(db, $0) } }) {
        #expect(plan == [
            "SCAN changed VIRTUAL TABLE INDEX 1:", "SEARCH items USING INTEGER PRIMARY KEY (rowid=?)",
        ])
    }
}

// Covers how a deleted folder goes missing in steps, in
// features/indexing/missing-files-and-folders.feature.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// Counts the rows that each transaction changes. `@unchecked`, because the catalog calls it only on
/// the thread that writes, and the test looks at it afterwards.
private final class SavedRows: TransactionObserver, @unchecked Sendable {
    private(set) var counts: [Int] = []
    private var count = 0

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) { count += 1 }
    func databaseDidCommit(_ db: Database) {
        counts.append(count)
        count = 0
    }
    func databaseDidRollback(_ db: Database) { count = 0 }
}

private enum Finder: CaseIterable {
    case check, indexJob, opening
}

@Test(arguments: Finder.allCases)
private func aLabelWaitsForAFewPhotosOnly(finder: Finder) async throws {
    let library = try MoveLibrary()
    let database = library.catalog.database
    library.nas.addFolders("Library/Trip", "Library/Trip/Day")
    library.nas.addFile("Library/Trip/Day/a.jpg")
    try await library.indexEverything()
    let (trip, day) = (try library.folder("Library/Trip"), try library.folder("Library/Trip/Day"))
    // How an index job starts and stops thousands of folders is another question.
    let folderCount = finder == .indexJob ? 0 : 2_500
    // The NAS never listed these, but the folder is gone anyway.
    try await database.dbQueue.write { db in
        try db.execute(sql: """
            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 2500)
            INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
            SELECT \(day.id), 'photo', n || '.jpg', n || '.jpg', 1, 1, 1 FROM numbers;

            WITH RECURSIVE numbers(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM numbers WHERE n < 2500)
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            SELECT \(trip.volumeID), \(trip.id), 'f' || n, 'Library/Trip/f' || n, 'library/trip/f' || n, 'notIndexed'
            FROM numbers WHERE n <= \(folderCount);
            """)
    }
    library.nas.remove("Library/Trip")
    if finder == .indexJob { _ = try queueEverything(library.catalog) }
    let saved = SavedRows()
    database.dbQueue.add(transactionObserver: saved, extent: .databaseLifetime)

    switch finder {
    case .check: _ = try await library.rescan("Library")
    case .indexJob: _ = try await library.indexer.runNextJob()
    case .opening: _ = try await library.indexer.rescanFolder(trip.id, policy: .folderOpen)
    }

    #expect(try library.folder("Library/Trip").isMissing)
    #expect(try database.mediaItems(inFolder: day.id).count { $0.isMissing } == 2_501)
    #expect(try database.childFolders(parentID: trip.id).count { $0.isMissing } == folderCount + 1)
    #expect(try #require(saved.counts.max()) <= 1_000)
}

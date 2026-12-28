// Covers sorting with subfolders in features/browsing/sort-order.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private let library = Population(folderID: 1, includesSubfolders: true)

/// Calls `handler` with a running number each time that SQLite reads the name of a
/// photo to sort by it, on the thread of that read.
///
/// SQLite looks for a table among the temporary ones first. So a temporary view with
/// the name of the table takes its place, only on this connection, and can call a
/// function. The pool of a catalog uses the same connection again for the next read
/// as long as no two run at once.
private func interceptNames(
    in database: CatalogDatabase, _ handler: @escaping @Sendable (Int) -> Void
) throws {
    let count = LockedNumber()
    try database.read { db in
        db.add(function: DatabaseFunction("intercepted", argumentCount: 1) { values in
            handler(count.next())
            return values[0]
        })
        try db.execute(sql: """
            CREATE TEMP VIEW media_items AS
            SELECT id, folder_id, capture_date, modified_at, date_added, intercepted(canonical_name) AS canonical_name
            FROM main.media_items
            """)
    }
}

private final class LockedNumber: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0

    var value: Int { lock.withLock { number } }
    @discardableResult
    func next() -> Int {
        lock.withLock {
            number += 1
            return number
        }
    }
}

/// A catalog in a file, as in the app, with photos in one folder.
private func withCatalog(photoCount: Int, _ body: (CatalogDatabase) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-sorted-read-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try CatalogDatabase(path: directory.appendingPathComponent("catalog.sqlite").path)
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        for number in 0..<photoCount {
            try insertMediaItem(db, displayName: "\(number)", canonicalName: "\(number)")
        }
    }
    try await body(database)
}

/// No item comes out before all are read and sorted. So a check between two items
/// would let SQLite read every photo first.
@Test(arguments: StoredSortOrder.allCases)
func cancelingStopsSQLiteBeforeItHasSorted(order: StoredSortOrder) async throws {
    let photoCount = 500
    try await withCatalog(photoCount: photoCount) { database in
        let namesRead = LockedNumber()
        let isCanceled = DispatchSemaphore(value: 0)
        let (hasBegun, begun) = AsyncStream.makeStream(of: Void.self)
        try interceptNames(in: database) { number in
            namesRead.next()
            guard number == 1 else { return }
            begun.finish()
            // SQLite waits in the middle of its work until the task was canceled.
            #expect(isCanceled.wait(timeout: .now() + 20) == .success)
        }

        let read = Task {
            // If the read ends without a name, the test fails instead of hanging.
            defer { begun.finish() }
            return try await database.sortedItemIDs(of: library, by: order)
        }
        for await _ in hasBegun {}
        read.cancel()
        isCanceled.signal()

        await #expect(throws: CancellationError.self) { _ = try await read.value }
        // It looks at the interruption after each photo.
        #expect(namesRead.value < 10)

        // The connection is as good as new.
        let all = try await database.sortedItemIDs(of: library, by: order)
        #expect(all.itemIDs.count == photoCount)
    }
}

/// Otherwise a refresh would skip the photo until indexing ends, because it only
/// looks above the newest ID.
@Test func aPhotoIndexedWhileSQLiteSortsCountsAsNewAfterwards() async throws {
    try await withCatalog(photoCount: 2) { database in
        try interceptNames(in: database) { number in
            guard number == 1 else { return }
            let finished = DispatchSemaphore(value: 0)
            // This thread is busy reading.
            Thread.detachNewThread {
                try? database.write { try insertMediaItem($0, displayName: "new", canonicalName: "new") }
                finished.signal()
            }
            #expect(finished.wait(timeout: .now() + 20) == .success)
        }

        let read = try await database.sortedItemIDs(of: library, by: .filename)
        #expect(read == PopulationItemIDs(itemIDs: [1, 2], lastItemID: 2))
        #expect(try await database.itemIDs(of: library, newerThan: 2, checkCancellation: {}).itemIDs == [3])
    }
}

@Test(arguments: [true, false])
func aSortedItemWithAnImpossibleIDIsReportedAsDamage(includesSubfolders: Bool) async throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET id = -1")
    }
    await #expect(throws: CatalogError.invalidStoredData) {
        _ = try await database.sortedItemIDs(
            of: Population(folderID: 1, includesSubfolders: includesSubfolders), by: .filename)
    }
}

@Test(arguments: [
    (StoredSortOrder.filename, "idx_media_items_folder_name"),
    (.captureDate, "idx_media_items_folder_capture_date"),
    (.dateModified, "idx_media_items_folder_modified_at"),
    (.dateAdded, "idx_media_items_folder_date_added"),
])
func sortingAPopulationReadsOnlyIndexes(order: StoredSortOrder, index: String) throws {
    let database = try makeDatabase()
    func plan(includesSubfolders: Bool) throws -> [String] {
        let query = CatalogDatabase.sortedItemIDs(inFolder: 1, includesSubfolders: includesSubfolders, by: order)
        return try database.read { try queryPlan($0, query.sql, arguments: query.arguments) }
    }
    // A single folder needs no sorting.
    #expect(try plan(includesSubfolders: false)
        == ["SEARCH media_items USING COVERING INDEX \(index) (folder_id=?)"])

    let whole = try plan(includesSubfolders: true)
    #expect(whole.contains("SEARCH items USING COVERING INDEX \(index) (folder_id=?)"), "\(whole)")
    #expect(whole.contains("SEARCH folders USING INTEGER PRIMARY KEY (rowid=?)"), "\(whole)")
    #expect(whole.filter { $0.hasPrefix("SCAN") }.allSatisfy { $0 == "SCAN inside" }, "\(whole)")
}

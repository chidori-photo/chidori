// Covers sorting with subfolders in features/browsing/sort-order.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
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
            #expect(isCanceled.wait(timeout: hangTimeout()) == .success)
        }

        let read = Task {
            // If the read ends without a name, the test fails instead of hanging.
            defer { begun.finish() }
            return try await database.sortedItemIDs(of: library, by: order)
        }
        let timedOut = Mutex(false)
        let didBegin = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in hasBegun {}
                return !timedOut.withLock { $0 }
            }
            group.addTask {
                try? await Task.sleep(for: hangLimit)
                timedOut.withLock { $0 = true }
                begun.finish()
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
        #expect(didBegin, "SQLite never began to sort")
        guard didBegin else {
            read.cancel()
            isCanceled.signal()
            return
        }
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
            #expect(finished.wait(timeout: hangTimeout()) == .success)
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
    // What it made itself: the folders inside, and their places.
    #expect(whole.filter { $0.hasPrefix("SCAN") }.allSatisfy {
        $0 == "SCAN inside" || $0 == "SCAN places" || $0.hasPrefix("SCAN (subquery")
    }, "\(whole)")
}

// MARK: The order across folders

/// Folders and photos made up from a seed, written with SQL, so that there can be many
/// libraries: names in several scripts, in capitals and with accents in both forms, the same ones
/// in several folders and, for missing photos, in one, equal dates and mostly none.
private struct RandomLibrary {
    /// Some characters come before `/`, and the last two are in another order in UTF-16 than in UTF-8.
    private static let words = [
        "Trip", "trip 2", "Trip!", "TRIP-3", "\u{C9}t\u{E9}", "E\u{301}te\u{301} 2", "ete", "stra\u{DF}e", "STRASSE 2",
        "\u{4EAC}\u{90FD}", "\u{590F}\u{796D}\u{308A}", "\u{41B}\u{435}\u{442}\u{43E}", "\u{43B}\u{435}\u{442}\u{43E} 2",
        "\u{0639}\u{064A}\u{062F}", "0", "10", "9", "a", "Z", "\u{FF21}", "\u{1F600}",
    ]

    let catalog: CatalogDatabase
    let folderCount: Int64

    init(seed: UInt64) throws {
        var random = SplitMix64(seed: seed)
        func pick<Value>(_ values: [Value]) -> Value { values[Int(random.next() % UInt64(values.count))] }
        let words = Self.words.shuffled(using: &random).prefix(3 + Int(random.next() % 8))
        var paths = [try RelativePath("Library")]
        for _ in 0..<40 {
            let path = try RelativePath("\(pick(paths).displayPath)/\(pick(Array(words)))")
            // Two folders never have the same path.
            if !paths.contains(where: { $0.canonicalKey == path.canonicalKey }) { paths.append(path) }
        }
        // Everything in a missing folder is missing too.
        var missing: Set<Int> = []
        let parentIDs = paths.map { path in
            let parent = path.displayPath.split(separator: "/").dropLast().joined(separator: "/")
            return paths.firstIndex { $0.displayPath == parent }.map { $0 + 1 }
        }
        for (index, parentID) in parentIDs.enumerated() {
            if let parentID, missing.contains(parentID) || random.next() % 8 == 0 { missing.insert(index + 1) }
        }
        let names = try words.map { try RelativePath("\($0).jpg").canonicalKey }
        var photos: [(folder: Int, name: String, dates: [Int64?], isMissing: Bool)] = []
        for _ in 0..<200 {
            let folder = 1 + Int(random.next() % UInt64(paths.count)), name = pick(names)
            photos.append((
                folder, name, [pick([nil, nil, nil, 0, -5, 100]), pick([1, 2]), pick([10, 20])],
                // Only one photo at a path isn't missing.
                photos.contains { $0.folder == folder && $0.name == name && !$0.isMissing }
                    || missing.contains(folder) || pick([true, false, false])))
        }
        catalog = try makeDatabase()
        folderCount = Int64(paths.count)
        try catalog.write { db in
            try insertVolume(db)
            for (index, path) in paths.enumerated() {
                try db.execute(
                    sql: """
                        INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, is_missing)
                        VALUES (1, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        parentIDs[index], path.displayPath, path.displayPath, path.canonicalKey,
                        missing.contains(index + 1),
                    ])
            }
            for photo in photos {
                try db.execute(
                    sql: """
                        INSERT INTO media_items (folder_id, kind, display_name, canonical_name, capture_date,
                            modified_at, date_added, is_missing, color_label, file_size)
                        VALUES (?, 'photo', ?, ?, ?, ?, ?, ?, ?, 1)
                        """,
                    arguments: [
                        photo.folder, photo.name, photo.name, photo.dates[0], photo.dates[1], photo.dates[2],
                        photo.isMissing, pick([nil, nil, "red"]),
                    ])
            }
        }
    }

    /// The items sorted as before #1127: by the folder's whole path and not by a number for it.
    func sortedByPath(_ itemIDs: [Int64], by order: StoredSortOrder) throws -> [Int64] {
        let date = switch order {
        case .filename: ""
        case .captureDate: "items.capture_date DESC, "
        case .dateModified: "items.modified_at DESC, "
        case .dateAdded: "items.date_added DESC, "
        }
        let list = "[\(itemIDs.map(String.init).joined(separator: ","))]"
        return try catalog.read { db in
            try Int64.fetchAll(
                db,
                sql: """
                    SELECT items.id
                    FROM json_each(?) AS wanted
                    CROSS JOIN media_items AS items ON items.id = wanted.value
                    CROSS JOIN folders ON folders.id = items.folder_id
                    ORDER BY \(date)items.canonical_name, folders.canonical_key, items.id
                    """,
                arguments: [list])
        }
    }
}

/// Every folder with its subfolders, and smart collections: one that finds all photos, one with
/// some, and one that uses another twice, whose query has a layer.
@Test(arguments: 0..<8 as Range<UInt64>)
func theOrderAcrossFoldersIsTheOneOfTheirPaths(part: UInt64) async throws {
    for seed in part * 25..<(part + 1) * 25 {
        let library = try RandomLibrary(seed: seed)
        let red = try library.catalog.createSmartCollection(
            named: CollectionName("Red"), rules: RuleTree(.label(.red))).id
        let some = try library.catalog.createSmartCollection(
            named: CollectionName("Not red"), rules: RuleTree(.not(.collection(red)))).id
        let all = try library.catalog.createSmartCollection(
            named: CollectionName("All"),
            rules: RuleTree(.any([.collection(red), .not(.collection(red))]))).id
        let populations = (1...library.folderCount).map { Population(folderID: $0, includesSubfolders: true) }
            + [red, some, all].map { Population.collection($0) }
        for population in populations {
            let itemIDs = try await library.catalog.itemIDs(
                of: population, newerThan: nil, checkCancellation: {}).itemIDs
            for order in StoredSortOrder.allCases {
                let sorted = try await library.catalog.sortedItemIDs(of: population, by: order).itemIDs
                #expect(
                    try sorted == library.sortedByPath(itemIDs, by: order),
                    "seed \(seed), \(population), \(order)")
            }
        }
    }
}

/// Sorting by a path for each photo made SQLite write gigabytes into temporary files (#1127).
@Test func aSortReadsThePathOfAFolderOnceAndNotForEachPhoto() async throws {
    let library = try RandomLibrary(seed: 1)
    let all = try library.catalog.createSmartCollection(
        named: CollectionName("All"), rules: RuleTree(.any([.label(.red), .not(.label(.red))]))).id
    let pathsRead = LockedNumber()
    // As in `interceptNames`.
    try library.catalog.write { db in
        db.add(function: DatabaseFunction("intercepted", argumentCount: 1) { values in
            pathsRead.next()
            return values[0]
        })
        try db.execute(sql: """
            CREATE TEMP VIEW folders AS
            SELECT id, volume_id, parent_id, is_missing, intercepted(canonical_key) AS canonical_key
            FROM main.folders
            """)
    }
    for population in [Population(folderID: 1, includesSubfolders: true), .collection(all)] {
        let before = pathsRead.value
        let count = try await library.catalog.sortedItemIDs(of: population, by: .filename).itemIDs.count
        #expect(count == 200)
        #expect(pathsRead.value - before == Int(library.folderCount), "\(population)")
    }
}

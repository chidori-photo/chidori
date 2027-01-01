// Covers how photos are found for a shuffle in features/browsing/shuffle.feature.
import Foundation
import GRDB
import Testing
@testable import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// The steps that walk down the folder tree. `inside` is the list of folders
/// found so far, not a table.
private func isFolderStep(_ step: String) -> Bool {
    ["MATERIALIZE inside", "CO-ROUTINE inside", "SETUP", "RECURSIVE STEP", "SCAN inside"].contains(step)
        || step.hasPrefix("SEARCH folders USING ")
}

@Test(arguments: [nil] + ShuffleGrouping.allCases.map(Optional.some))
func readingAPopulationOnlyReadsItsIndex(grouping: ShuffleGrouping?) throws {
    let plan = try makeDatabase().read { db in
        try queryPlan(db, CatalogDatabase.populationSQL(groupedBy: grouping), arguments: [1, true])
    }
    // No other step means no table scan and no temporary sort.
    #expect(plan.filter { !isFolderStep($0) }
        == ["SEARCH items USING COVERING INDEX idx_media_items_shuffle (folder_id=?)"], "\(plan)")
    #expect(plan.contains("SEARCH folders USING INDEX idx_folders_parent (parent_id=?)"), "\(plan)")
}

@Test func comparingAPopulationOnlyReadsAnIndex() throws {
    let plan = try makeDatabase().read { db in
        try queryPlan(db, CatalogDatabase.allItemIDsSQL, arguments: [1, true])
    }
    let items = plan.filter { !isFolderStep($0) }
    #expect(items.count == 1)
    #expect(items.first?.hasPrefix("SEARCH items USING COVERING INDEX ") == true, "\(plan)")
}

/// This runs every 400 ms while photos are being indexed.
@Test func findingNewItemsOnlyReadsThose() throws {
    let plan = try makeDatabase().read { db in
        try queryPlan(db, CatalogDatabase.newerItemIDsSQL, arguments: [1, true, 5])
    }
    #expect(plan.first == "SEARCH media_items USING INTEGER PRIMARY KEY (rowid>?)", "\(plan)")
    // The folders are collected once, not again for every item.
    #expect(!plan.contains { $0.contains("CORRELATED") || $0.contains("TEMP B-TREE") }, "\(plan)")
    #expect(plan.filter { $0.hasPrefix("SCAN") }.allSatisfy { $0 == "SCAN inside" }, "\(plan)")
}

@Test func readingTheFolderTreeUsesIndexes() throws {
    let plan = try makeDatabase().read { db in
        try queryPlan(db, CatalogDatabase.folderLinksSQL, arguments: [1, true])
    }
    #expect(plan.allSatisfy(isFolderStep), "\(plan)")
}

/// Nothing saves a photo as present in a missing folder anymore, so this puts it there with
/// SQL, without the triggers that refuse it. Even then, a shuffle must not show it.
@Test(arguments: [nil] + ShuffleGrouping.allCases.map(Optional.some))
func aPhotoInAMissingFolderIsNeverShuffled(grouping: ShuffleGrouping?) async throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            DROP TRIGGER IF EXISTS prevent_present_item_in_missing_folder_insert;
            DROP TRIGGER IF EXISTS prevent_present_folder_in_missing_folder_insert;
            """)
        try db.execute(sql: presentInsideMissingFolders)
    }
    let configuration = grouping.map { ShuffleConfiguration.stratified(by: $0) } ?? .uniform

    let collection = try database.createSmartCollection(
        named: CollectionName("Trip"), rules: RuleTree(.folder(3, includesSubfolders: false)), inFolder: nil)

    for population in [Population(folderID: 3), .collection(collection.id)] {
        let input = try await database.shuffleInput(of: population, for: configuration, checkCancellation: {}).input
        #expect(input.itemIDs.isEmpty)
        #expect(input.missingItemIDs.sorted() == [11, 12, 13])
    }
}

@Test(arguments: [
    ("color_label = 'pink'", ShuffleGrouping.colorLabel), ("kind = 'audio'", .kind),
])
func anUnknownLabelOrKindIsReportedAsDamage(change: String, grouping: ShuffleGrouping) async throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE media_items SET \(change)")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    func read(checkCancellation: @escaping @Sendable () throws -> Void) async throws {
        _ = try await database.shuffleInput(
            of: Population(folderID: 1), for: .stratified(by: grouping),
            checkCancellation: checkCancellation)
    }
    await #expect(throws: CatalogError.invalidStoredData) { try await read {} }
    // A canceled read stops before it gets that far, not only when it sorts.
    await #expect(throws: CancellationError.self) { try await read { throw CancellationError() } }
}

/// `Task.checkCancellation` only works on the thread of its task. GRDB could
/// run a read somewhere else, and then a shuffle could no longer be canceled.
@Test(arguments: [true, false])
func aReadNoticesThatItsTaskWasCanceled(inMemory: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-canceled-read-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try CatalogDatabase(
        path: inMemory ? ":memory:" : directory.appendingPathComponent("catalog.sqlite").path)
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
    }

    let read = Task {
        // Cancels itself, so that no timing is involved.
        withUnsafeCurrentTask { $0?.cancel() }
        return try await database.itemIDs(
            of: Population(folderID: 1), newerThan: nil, checkCancellation: Task.checkCancellation)
    }
    await #expect(throws: CancellationError.self) { _ = try await read.value }
}

/// A snapshot relies on this instead of checking millions of IDs again.
@Test func anItemWithAnImpossibleIDIsReportedAsDamage() async throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        try db.execute(sql: "UPDATE media_items SET id = -1")
    }
    let population = Population(folderID: 1)
    await #expect(throws: CatalogError.invalidStoredData) {
        _ = try await database.shuffleInput(of: population, for: .uniform, checkCancellation: {})
    }
    await #expect(throws: CatalogError.invalidStoredData) {
        _ = try await database.itemIDs(of: population, newerThan: nil, checkCancellation: {})
    }
}

/// Otherwise a refresh would skip the photo for good, because it only looks
/// above the newest ID.
@Test func aPhotoIndexedDuringAReadCountsAsNewAfterwards() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-write-during-read-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // Only a catalog in a file can be written while it is read.
    let database = try CatalogDatabase(path: directory.appendingPathComponent("catalog.sqlite").path)
    let writes = LockedCount()
    /// Adds a photo, on a thread of its own because this one is busy reading.
    let addPhoto: @Sendable () -> Void = {
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let number = writes.next()
            try? database.write { db in
                try insertMediaItem(db, displayName: "\(number)", canonicalName: "\(number)")
            }
            finished.signal()
        }
        #expect(finished.wait(timeout: hangTimeout()) == .success)
    }
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
    }
    addPhoto()
    let population = Population(folderID: 1)

    // The check for cancellation runs after the first photo was found.
    let ids = try await database.itemIDs(of: population, newerThan: nil, checkCancellation: addPhoto)
    #expect(ids == PopulationItemIDs(itemIDs: [1], lastItemID: 1))
    #expect(try await database.itemIDs(of: population, newerThan: 1, checkCancellation: {}).itemIDs == [2])

    let checks = LockedCount()
    let read = try await database.shuffleInput(of: population, for: .uniform) {
        if checks.next() == 1 { addPhoto() }
    }
    #expect(read.lastItemID == 2)
    #expect(try Shuffle.order(of: read.input, by: .uniform, seed: ShuffleSeed(rawValue: 1)).sorted() == [1, 2])
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

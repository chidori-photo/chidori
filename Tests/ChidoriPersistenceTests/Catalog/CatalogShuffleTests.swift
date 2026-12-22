// Covers how photos are found for a shuffle in features/browsing/shuffle.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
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

@Test(arguments: [
    ("color_label = 'pink'", ShuffleGrouping.colorLabel), ("kind = 'audio'", .kind),
])
func anUnknownLabelOrKindIsReportedAsDamage(change: String, grouping: ShuffleGrouping) throws {
    let database = try makeDatabase()
    try database.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try insertMediaItem(db)
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(sql: "UPDATE media_items SET \(change)")
        try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
    }
    func read(checkCancellation: @escaping () throws -> Void) throws {
        _ = try database.shuffleInput(
            of: Population(folderID: 1), for: .stratified(by: grouping),
            checkCancellation: checkCancellation)
    }
    #expect(throws: CatalogError.invalidStoredData) { try read {} }
    // A canceled read stops before it gets that far, not only when it sorts.
    #expect(throws: CancellationError.self) { try read { throw CancellationError() } }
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
        return try database.itemIDs(
            of: Population(folderID: 1), newerThan: nil, checkCancellation: Task.checkCancellation)
    }
    await #expect(throws: CancellationError.self) { _ = try await read.value }
}

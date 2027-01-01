// Covers how a deleted folder goes missing in steps, in
// features/indexing/missing-files-and-folders.feature.
import GRDB
import Testing
import ChidoriDomain
import TestSupport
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

/// What the catalog has, however chidori got there.
private struct SavedState: Equatable {
    let folders: [Row]
    let items: [Row]

    init(_ library: MoveLibrary) throws {
        (folders, items) = try library.catalog.database.read { db in
            // Without the times of checks, because there is one more after quitting.
            (try Row.fetchAll(db, sql: """
                SELECT id, parent_id, display_path, other_name, index_state, failure, is_missing, is_chosen,
                    subfolders_known, last_checked_at IS NULL, color_label
                FROM folders ORDER BY id
                """),
             // Without the time at which each went missing, because that is when the test ran.
             try Row.fetchAll(db, sql: """
                SELECT id, folder_id, display_name, other_name, is_missing, missing_since IS NULL,
                    file_size, modified_at, date_added, quick_hash, is_provisional, color_label, rating
                FROM media_items ORDER BY id
                """))
        }
    }
}

private struct Quit: Error {}

/// A library with labeled photos in a folder and in one inside it, all with a fingerprint. No folder has changed
/// since the last check, so the next one would list none of them.
private func libraryWithLabels() async throws -> MoveLibrary {
    let library = try MoveLibrary(clock: FakeClock(1_800_000_000_000))
    library.nas.addFolders("Library/Trip", "Library/Trip/Day")
    for (number, path) in ["Trip/1", "Trip/2", "Trip/Day/3", "Trip/Day/4"].enumerated() {
        library.nas.addFile("Library/\(path).jpg", content: Character("\(number + 2)"))
    }
    library.nas.tellFolderTimes(by: library.clock)
    try await library.indexEverything()
    try await library.rescanAll()
    try library.label("Library/Trip/1.jpg", .red)
    try library.label("Library/Trip/Day/3.jpg", .green)
    #expect(try library.catalog.database.folders().allSatisfy { $0.listedModifiedAt != nil })
    return library
}

/// Runs a check that marks one photo or folder at a time, and has chidori quit before the step with
/// this number. Returns the library as it is after opening chidori again, and whether it did quit.
private func checkAndQuit(_ library: MoveLibrary, beforeStep step: Int) async throws -> (MoveLibrary, Bool) {
    // Only the writer calls this, one step after the other.
    nonisolated(unsafe) var count = 0
    library.catalog.writer.setMissingSteps(of: 1) {
        guard count < step else { throw Quit() }
        count += 1
    }
    do {
        try await library.rescanAll()
        library.catalog.writer.setMissingSteps(of: .max)
        return (library, false)
    } catch is Quit {
        return (try library.reopened(), true)
    }
}

/// Runs `body` with a library in which chidori quit before the first step, then before the second one,
/// and so on, until it didn't.
private func afterEachStep(
    _ change: (MoveLibrary) -> Void, _ body: (MoveLibrary, _ step: Int) async throws -> Void
) async throws {
    var (step, hasQuit) = (0, true)
    while hasQuit {
        try #require(step < 50)
        var library = try await libraryWithLabels()
        change(library)
        (library, hasQuit) = try await checkAndQuit(library, beforeStep: step)
        try await body(library, step)
        step += 1
    }
    // Four photos and two folders.
    #expect(step == 7)
}

@Test func aFolderGoesOnBeingMissingAfterQuitting() async throws {
    let undisturbed = try await libraryWithLabels()
    undisturbed.nas.remove("Library/Trip")
    try await undisturbed.rescanAll()
    #expect(try undisturbed.missingPaths().count == 4)

    try await afterEachStep({ $0.nas.remove("Library/Trip") }) { library, step in
        try await library.rescanAll()
        #expect(try SavedState(library) == SavedState(undisturbed), "after \(step) steps")
    }
}

@Test func aMovedFolderKeepsItsLabelsAfterQuitting() async throws {
    try await afterEachStep({ $0.nas.move("Library/Trip", to: "Library/Other/Trip") }) { library, step in
        try await library.rescanAll()
        // The new folder is inside a chosen one.
        _ = try library.catalog.database.queueAutomaticIndexJob()
        _ = try await library.indexer.runNextJob()
        try await library.rescanAll()
        for (path, label) in [("1", Label?.some(.red)), ("2", nil), ("Day/3", .green), ("Day/4", nil)] {
            #expect(try library.item("Library/Other/Trip/\(path).jpg").colorLabel == label, "\(path) after \(step) steps")
        }
        #expect(try library.missingPaths() == [], "after \(step) steps")
    }
}

@Test func aFolderThatIsBackBeforeItWasMissingHasAllItsPhotos() async throws {
    try await afterEachStep({ $0.nas.move("Library/Trip", to: "Library/Other/Trip") }) { library, step in
        // With the times that its folders had before, so nothing in them seems to have changed.
        library.nas.move("Library/Other/Trip", to: "Library/Trip")
        try await library.rescanAll()
        #expect(try library.missingPaths() == [], "after \(step) steps")
        #expect(try library.item("Library/Trip/Day/3.jpg").colorLabel == .green)
        #expect(try library.folder("Library/Trip").isMissing == false)
        #expect(try library.folder("Library/Trip/Day").isMissing == false)
    }
}

@Test func anotherCheckGoesBeforeAFolderThatGoesMissing() async throws {
    let library = try await libraryWithLabels()
    library.nas.remove("Library/Trip")
    let other = try library.folder("Library/Other")
    let indexer = library.indexer
    // Only the writer sets it, before the first step.
    nonisolated(unsafe) var opened: Task<RescanReport, any Error>?
    library.catalog.writer.setMissingSteps(of: 1) {
        if opened == nil { opened = Task { try await indexer.rescanFolder(other.id, policy: .folderOpen) } }
    }

    await #expect(throws: CancellationError.self) { _ = try await library.rescan("Library") }

    #expect(try await opened?.value != nil)
    #expect(try !library.folder("Library/Trip").isMissing)
    try await library.rescanAll()
    #expect(try library.missingPaths().count == 4)
    #expect(try library.folder("Library/Trip").isMissing)
}

@Test func aPauseComesBeforeAFolderIsMissing() async throws {
    let library = try await libraryWithLabels()
    library.nas.remove("Library/Trip")
    _ = try queueEverything(library.catalog)
    let indexer = library.indexer
    // Only the writer calls this, one step after the other.
    nonisolated(unsafe) var count = 0
    library.catalog.writer.setMissingSteps(of: 1) {
        count += 1
        // As the app does it: it cancels the task of the job.
        if count == 2 { withUnsafeCurrentTask { $0?.cancel() } }
    }

    await #expect(throws: CancellationError.self) {
        try await Task { _ = try await indexer.runNextJob() }.value
    }

    #expect(count == 2)
    #expect(try library.missingPaths().count == 2)
    #expect(try library.catalog.database.activeIndexJob()?.status == .interrupted)
    _ = try await indexer.runNextJob()
    #expect(try library.missingPaths().count == 4)
    #expect(try library.folder("Library/Trip").isMissing)
    #expect(try library.catalog.database.activeIndexJob() == nil)
}

@Test(arguments: [
    // Both are about a folder whose turn comes last: its name doesn't fit its path, or the deleted folder
    // is inside of it.
    "UPDATE folders SET display_name = 'wrong' WHERE display_path = 'Library/Trip/Zoo'",
    """
    UPDATE folders SET parent_id = (SELECT id FROM folders WHERE display_path = 'Library/Trip/Zoo')
    WHERE display_path = 'Library/Trip'
    """,
])
func damageIsNoticedBeforeAFolderGoesMissing(damage: String) async throws {
    let library = try await libraryWithLabels()
    library.nas.remove("Library/Trip")
    let trip = try library.folder("Library/Trip")
    _ = try library.catalog.database.upsertFolder(
        volumeID: trip.volumeID, parentID: trip.id, path: RelativePath("Library/Trip/Zoo"), foundBy: .other)
    try await library.catalog.database.dbQueue.write { try $0.execute(sql: damage) }
    let before = try SavedState(library)
    library.catalog.writer.setMissingSteps(of: 1)

    await #expect(throws: CatalogError.invalidStoredData) {
        _ = try await library.indexer.rescanFolder(trip.id, policy: .folderOpen)
    }

    #expect(try SavedState(library) == before)
}

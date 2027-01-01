// Covers how index jobs change many folders, in features/indexing/index-jobs.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// What can happen to an index job. Each begins with a library in which that can happen.
private enum JobChange: CaseIterable {
    case queue, start, pause, goOn, end, abandon, queueByItself, makeWay, chooseFolder

    /// Brings the job to where this can happen.
    func prepare(_ library: Library) throws {
        let catalog = library.catalog
        switch self {
        case .queue, .chooseFolder: break
        case .start: try library.queue()
        case .pause:
            try library.queue()
            _ = try catalog.startNextIndexJob()
        case .goOn, .abandon:
            try library.queue()
            _ = try catalog.startNextIndexJob()
            _ = try catalog.interruptActiveIndexJob()
        case .end:
            try library.queue()
            _ = try catalog.startNextIndexJob()
            try catalog.write { db in
                try db.execute(sql: """
                    UPDATE folders SET index_state = 'indexed', last_checked_at = 5 WHERE index_state = 'indexing'
                    """)
            }
        case .queueByItself: try library.chooseAll()
        case .makeWay:
            try library.chooseAll()
            _ = try catalog.queueAutomaticIndexJob()
        }
    }

    func run(_ library: Library) throws {
        let catalog = library.catalog
        switch self {
        case .queue: try library.queue()
        case .start, .goOn: _ = try catalog.startNextIndexJob()
        case .pause: _ = try catalog.interruptActiveIndexJob()
        case .end: _ = try catalog.completeActiveIndexJob()
        case .abandon: _ = try catalog.abandonActiveIndexJob()
        case .queueByItself: _ = try catalog.queueAutomaticIndexJob()
        case .makeWay: _ = try catalog.discardAutomaticIndexJob()
        case .chooseFolder:
            _ = try catalog.registerSubtreeFoldersAndQueueScope(
                volumeID: 1, rootID: 1,
                newFolders: [NewFolderPath(path: RelativePath("library/new"), parentPath: RelativePath("library"))],
                selectedPaths: [RelativePath("library/new"), RelativePath("library/a2")])
        }
    }

    /// What chidori or the user does after a new start until this is done. Without quitting, it
    /// changes nothing but the start of a queued job.
    func finish(_ library: Library) throws {
        let catalog = library.catalog
        let active = try catalog.activeIndexJob()
        switch self {
        case .queue, .queueByItself, .chooseFolder:
            if active == nil { try run(library) }
            _ = try catalog.startNextIndexJob()
        case .start, .goOn:
            // chidori takes a running job for one that it quit in.
            if active?.status == .running { _ = try catalog.interruptActiveIndexJob() }
            _ = try catalog.startNextIndexJob()
        case .pause: if active?.status == .running { try run(library) }
        case .end, .abandon, .makeWay: if active != nil { try run(library) }
        }
    }
}

/// A catalog file with the root folder, 40 folders in it, and as many in each of these as needed.
private final class Library {
    let catalog: CatalogDatabase
    private let directory: URL
    var path: String { directory.appendingPathComponent("catalog.sqlite").path }

    init(folderCount: Int) throws {
        directory = try Self.makeDirectory()
        catalog = try CatalogDatabase(path: directory.appendingPathComponent("catalog.sqlite").path)
        _ = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: #require(VolumeIdentity(networkServer: "server", share: "share")),
            rootPath: RelativePath("library")))
        try catalog.write { db in
            let insert = try db.makeStatement(sql: """
                INSERT INTO folders (id, volume_id, parent_id, display_name, display_path, canonical_key,
                    index_state, last_checked_at, failure, is_missing, is_chosen)
                VALUES (?1, 1, ?2, ?3, ?4, ?4, ?5, ?6, ?7, ?8, ?9)
                """)
            for id in 2...folderCount {
                let isTop = id <= 41
                let parentID = isTop ? 1 : 2 + id % 40
                // One of each kind. Those at the top aren't missing, because then nothing in them is there.
                let kind = isTop ? 0 : id % 7
                let state = [1: "indexed", 2: "stale", 4: "stale"][kind] ?? "notIndexed"
                try insert.execute(arguments: [
                    id, parentID, "a\(id)", isTop ? "library/a\(id)" : "library/a\(parentID)/a\(id)", state,
                    state == "notIndexed" ? nil : 1, kind == 3 || kind == 4 ? "unreadable" : nil, kind == 5,
                    id % 2 == 0,
                ])
            }
            try db.execute(sql: """
                INSERT INTO media_items (folder_id, kind, display_name, canonical_name, file_size, modified_at,
                    date_added, is_missing)
                SELECT id, 'photo', 'a.jpg', 'a.jpg', 1, 1, 1, is_missing FROM folders WHERE id % 3 = 0
                """)
        }
    }

    /// The same catalog as after chidori has quit and was opened again.
    init(afterQuitting other: Library) throws {
        directory = try Self.makeDirectory()
        try other.catalog.dbQueue.backup(to: DatabaseQueue(path: directory.appendingPathComponent("catalog.sqlite").path))
        catalog = try CatalogDatabase(path: directory.appendingPathComponent("catalog.sqlite").path)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-job-steps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func queue() throws {
        let plan = try IndexScope.everything.plan(rootID: 1, folders: catalog.folders())
        _ = try catalog.applyIndexScopePlan(plan, scope: .everything)
    }

    /// As if the user had chosen all folders, and none was ever indexed.
    func chooseAll() throws {
        try catalog.write { db in
            try db.execute(sql: """
                UPDATE folders SET is_chosen = 1, last_checked_at = NULL,
                    index_state = CASE index_state WHEN 'indexed' THEN 'stale' ELSE index_state END
                """)
        }
    }
}

private struct Quit: Error {}

/// Watches what is saved, and can have chidori quit. `@unchecked`, because the catalog calls it only
/// on the thread that writes, and the test looks at it afterwards.
private final class SavedChanges: TransactionObserver, @unchecked Sendable {
    /// For each transaction, how many rows it changed: folders, and what the job says about them.
    private(set) var rowCounts: [Int] = []
    var commitCount: Int { rowCounts.count }
    private var rowCount = 0
    /// So many transactions are saved before chidori quits. Nil if it doesn't.
    private let commitsBeforeQuitting: Int?
    private let afterFirst: () -> Void
    private var afterJobIsSaved: (() -> Void)?
    private var hasSavedJob = false

    init(
        quittingAfter count: Int? = nil, afterFirst: @escaping () -> Void = {}, afterJobIsSaved: (() -> Void)? = nil
    ) {
        commitsBeforeQuitting = count
        self.afterFirst = afterFirst
        self.afterJobIsSaved = afterJobIsSaved
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }
    func databaseDidChange(with event: DatabaseEvent) {
        rowCount += 1
        if event.tableName == "index_jobs" { hasSavedJob = true }
    }
    func databaseWillCommit() throws { if commitCount == commitsBeforeQuitting { throw Quit() } }
    func databaseDidCommit(_ db: Database) {
        rowCounts.append(rowCount)
        rowCount = 0
        if commitCount == 1 { afterFirst() }
        if hasSavedJob {
            afterJobIsSaved?()
            afterJobIsSaved = nil
        }
    }
    func databaseDidRollback(_ db: Database) { rowCount = 0 }
}

/// The SQL that ran on the connection that writes.
private final class WrittenSQL: @unchecked Sendable {
    private(set) var statements: Set<String> = []
    func add(_ statement: String) { statements.insert(statement) }
}

/// The statements that go through all folders, by what SQLite says about them.
private func statementsReadingAllFolders(_ sql: WrittenSQL, in catalog: CatalogDatabase) throws -> [String] {
    try catalog.read { db in
        // Those of triggers are only a comment.
        try sql.statements.filter { !$0.hasPrefix("--") }.filter { text in
            let plan = try db.makeStatement(sql: "EXPLAIN QUERY PLAN " + text)
            // The plan is the same whatever the values are.
            plan.setUncheckedArguments(StatementArguments())
            return try Row.fetchAll(plan).contains { ($0["detail"] as String).hasPrefix("SCAN folders") }
        }
    }
}

@Test(arguments: JobChange.allCases)
private func aLabelWaitsForAFewFoldersOnly(change: JobChange) throws {
    let library = try Library(folderCount: 2_600)
    try change.prepare(library)
    let before = try library.catalog.folders()
    let saved = SavedChanges()
    let sql = WrittenSQL()
    library.catalog.dbQueue.add(transactionObserver: saved, extent: .databaseLifetime)
    try library.catalog.write { db in db.trace { sql.add($0.description) } }

    try change.run(library)

    try library.catalog.write { db in db.trace(options: []) }
    #expect(try statementsReadingAllFolders(sql, in: library.catalog) == [])
    #expect(try #require(saved.rowCounts.max()) <= 500)
    // It did change them. Those of a queued job have started already.
    let changed = try zip(before, library.catalog.folders()).count { $0 != $1 }
    switch change {
    case .start, .end: #expect(changed == 0)
    case .chooseFolder: #expect(changed == 56)
    default: #expect(changed > 1_000)
    }
}

@Test(arguments: JobChange.allCases)
private func quittingBetweenTwoStepsLosesNothing(change: JobChange) throws {
    let start = try Library(folderCount: 1_300)
    try change.prepare(start)
    let undisturbed = try Library(afterQuitting: start)
    try change.run(undisturbed)
    try change.finish(undisturbed)

    // Quits after each number of saved transactions, until it gets to the end before that.
    var count = 0
    var hasQuit = true
    while hasQuit {
        let library = try Library(afterQuitting: start)
        library.catalog.dbQueue.add(transactionObserver: SavedChanges(quittingAfter: count), extent: .databaseLifetime)
        do {
            try change.run(library)
            hasQuit = false
        } catch {
            #expect(error as? CatalogError == .storageFailure)
        }
        let opened = try Library(afterQuitting: library)
        // No other job would ever index a folder that is `indexing` without one.
        let isIndexing = try opened.catalog.folders().contains { $0.indexState == .indexing }
        #expect(try !isIndexing || opened.catalog.activeIndexJob() != nil, "after \(count)")
        try change.finish(opened)
        #expect(try opened.catalog.folders() == undisturbed.catalog.folders(), "after \(count)")
        #expect(try opened.catalog.activeIndexJob() == undisturbed.catalog.activeIndexJob(), "after \(count)")
        count += 1
    }
    #expect(count > 1)
}

@Test func aPartlyAbandonedJobCanGoOn() throws {
    let start = try Library(folderCount: 1_300)
    try JobChange.abandon.prepare(start)
    let undisturbed = try Library(afterQuitting: start)
    _ = try undisturbed.catalog.startNextIndexJob()

    var count = 0
    while true {
        let library = try Library(afterQuitting: start)
        library.catalog.dbQueue.add(transactionObserver: SavedChanges(quittingAfter: count), extent: .databaseLifetime)
        guard (try? library.catalog.abandonActiveIndexJob()) == nil else { break }
        let opened = try Library(afterQuitting: library)
        _ = try opened.catalog.startNextIndexJob()
        #expect(try opened.catalog.folders() == undisturbed.catalog.folders(), "after \(count)")
        count += 1
    }
    #expect(count > 0)
}

@Test func aFolderThatChangesBetweenTwoStepsKeepsThat() throws {
    let library = try Library(folderCount: 1_300)
    try JobChange.goOn.prepare(library)
    let id: Int64 = 1_294
    try #require(try library.catalog.folder(id: id)?.indexState == .notIndexed)
    // Another connection, because that of the catalog is busy with the job.
    let other = try DatabaseQueue(path: library.path)
    let saved = SavedChanges(afterFirst: {
        do {
            try other.write { db in
                try db.execute(
                    sql: "UPDATE folders SET is_missing = 1, index_state = 'notIndexed', color_label = 'red' WHERE id = ?",
                    arguments: [id])
            }
        } catch {
            Issue.record(error)
        }
    })
    library.catalog.dbQueue.add(transactionObserver: saved, extent: .databaseLifetime)

    #expect(try library.catalog.startNextIndexJob()?.status == .running)

    let folder = try #require(try library.catalog.folder(id: id))
    #expect(folder.isMissing && folder.indexState == .notIndexed && folder.colorLabel == .red)
    #expect(try library.catalog.folder(id: id + 1)?.indexState == .indexing)
}

/// Two things that happen to a job at the same moment come one after the other, as far as anybody can tell.
@Test func aJobIsAbandonedOnlyOnceItIsQueued() throws {
    let library = try Library(folderCount: 2_600)
    let catalog = library.catalog
    let abandoned = DispatchSemaphore(value: 0)
    library.catalog.dbQueue.add(transactionObserver: SavedChanges(afterJobIsSaved: {
        Thread.detachNewThread {
            // It waits until the job is queued with all its folders.
            #expect(throws: Never.self) { _ = try catalog.abandonActiveIndexJob() }
            abandoned.signal()
        }
    }), extent: .databaseLifetime)

    try library.queue()

    #expect(abandoned.wait(timeout: hangTimeout()) == .success)
    #expect(try catalog.activeIndexJob() == nil)
    #expect(try catalog.folders().count { $0.indexState == .indexing } == 0)
}

/// Data that chidori never writes. The second is about two folders that are inside each other.
@Test(arguments: JobChange.allCases, [
    "UPDATE folders SET display_name = 'wrong' WHERE id = 1300",
    """
    DROP TRIGGER prevent_present_folder_in_missing_folder_update;
    UPDATE folders SET parent_id = 1300 WHERE id = (SELECT parent_id FROM folders WHERE id = 1300)
    """,
])
private func aDamagedFolderIsNoticedBeforeAnythingChanges(change: JobChange, damage: String) throws {
    let library = try Library(folderCount: 1_300)
    try change.prepare(library)
    let plan = try IndexScope.everything.plan(rootID: 1, folders: library.catalog.folders())
    // It is about the last folder, which steps would only get to at the end.
    try library.catalog.write { try $0.execute(sql: damage) }
    let saved = SavedChanges()
    library.catalog.dbQueue.add(transactionObserver: saved, extent: .databaseLifetime)

    #expect(throws: CatalogError.invalidStoredData) {
        if change == .queue {
            _ = try library.catalog.applyIndexScopePlan(plan, scope: .everything)
        } else {
            try change.run(library)
        }
    }

    #expect(saved.commitCount == 0)
}

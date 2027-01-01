// Covers "Browsing doesn't wait for indexing" in
// features/indexing/indexing-flow.feature, and how the catalog file is opened.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

private func withCatalogFile(_ body: (String) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-connection-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory.appendingPathComponent("catalog.sqlite").path)
}

private func addLibrary(to catalog: CatalogDatabase) throws -> RootFolder {
    try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")
    ))
}

/// A value that another thread fills in.
private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value?

    var value: Value? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Test func readingDoesNotWaitForAWriteInProgress() throws {
    try withCatalogFile { path in
        let catalog = try CatalogDatabase(path: path)
        let root = try addLibrary(to: catalog)
        let seen = Box<IndexState>()
        let finished = DispatchSemaphore(value: 0)

        let readFinished = try catalog.write { db in
            try db.execute(sql: "UPDATE folders SET index_state = 'indexing'")
            // A thread of its own, because this one is busy writing.
            Thread.detachNewThread {
                seen.value = try? catalog.folder(id: root.id)?.indexState
                finished.signal()
            }
            // The limit only ends this test when a read does wait for the write.
            return finished.wait(timeout: hangTimeout()) == .success
        }

        #expect(readFinished)
        // The reader saw the catalog as it was before the unfinished write.
        #expect(seen.value == .notIndexed)
        #expect(try catalog.folder(id: root.id)?.indexState == .indexing)
    }
}

@Test func catalogInTheOldJournalModeKeepsItsData() throws {
    try withCatalogFile { path in
        let old = try DatabaseQueue(path: path)
        try CatalogDatabase.migrator.migrate(old)
        try old.write { db in
            try db.execute(sql: "INSERT INTO volumes (identity_key, kind) VALUES ('nas.local/photos', 'network')")
        }
        #expect(try old.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "delete")
        try old.close()

        let catalog = try CatalogDatabase(path: path)

        #expect(try catalog.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "wal")
        #expect(try catalog.volume(id: 1)?.identity.canonicalKey == "nas.local/photos")
    }
}

/// Each connection has the setting for itself, and the triggers that keep labels, ratings and
/// keywords need it for replaced rows (#1258): the one that writes, those that read, and the one
/// that a backup is copied through.
@Test func everyConnectionRunsTheTriggersOfReplacedRows() throws {
    try withCatalogFile { path in
        let catalog = try CatalogDatabase(path: path)
        @Sendable func setting(_ db: Database) throws -> Int? { try Int.fetchOne(db, sql: "PRAGMA recursive_triggers") }
        #expect(try catalog.write(setting) == 1)
        #expect(try catalog.read(setting) == 1)
        let ofCopy = Box<Int>()
        _ = try catalog.copyCatalog(toFileAtPath: path + ".copy", preparingCopy: { ofCopy.value = try setting($0) })
        #expect(ofCopy.value == 1)
    }
}

/// A test can't cut the power, so this checks SQLite's setting: 2 is `FULL`.
@Test func everyChangeIsOnTheDiskWhenItIsSaved() throws {
    try withCatalogFile { path in
        let catalog = try CatalogDatabase(path: path)
        #expect(try catalog.write { try Int.fetchOne($0, sql: "PRAGMA synchronous") } == 2)
    }
}

@Test func writingWaitsWhileAnotherProcessWrites() throws {
    try withCatalogFile { path in
        let catalog = try CatalogDatabase(path: path)
        _ = try addLibrary(to: catalog)
        let other = try DatabaseQueue(path: path)
        try other.writeWithoutTransaction { db in
            try db.execute(sql: "BEGIN IMMEDIATE")
            let start = ContinuousClock.now
            #expect(throws: CatalogError.storageFailure) {
                _ = try catalog.setFolderColorLabel(folderID: 1, label: .red)
            }
            // It waits 2 seconds. A busy Mac can only make that longer.
            #expect(ContinuousClock.now - start > .seconds(1))
            try db.execute(sql: "ROLLBACK")
        }
        #expect(try catalog.setFolderColorLabel(folderID: 1, label: .red).folder.colorLabel == .red)
    }
}

// Covers features/catalog/catalog-backup.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

/// A folder with a real catalog that holds `itemCount` photos.
private final class CatalogFolder {
    let url: URL
    let catalog: CatalogDatabase
    var catalogURL: URL { url.appendingPathComponent("catalog.sqlite") }
    var copyURL: URL { url.appendingPathComponent("copies/copy.sqlite") }

    init(itemCount: Int = 10) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-catalog-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("copies"), withIntermediateDirectories: true
        )
        catalog = try CatalogDatabase(path: url.appendingPathComponent("catalog.sqlite").path)
        try catalog.write { db in
            try insertVolume(db)
            try insertRootFolder(db)
            for number in 1...itemCount {
                try insertMediaItem(db, displayName: "\(number).jpg", canonicalName: "\(number).jpg")
            }
        }
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    /// Overwrites where a table begins in the file. Open connections may still know what was
    /// there.
    func damage(_ table: String) throws {
        let (page, size) = try catalog.read { db in
            (try #require(try UInt64.fetchOne(db, sql: "SELECT rootpage FROM sqlite_schema WHERE name = ?", arguments: [table])),
             try #require(try UInt64.fetchOne(db, sql: "PRAGMA page_size")))
        }
        // Moves everything into the catalog file itself.
        try catalog.dbQueue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
        let file = try FileHandle(forUpdating: catalogURL)
        try file.seek(toOffset: (page - 1) * size)
        try file.write(contentsOf: Data(repeating: 0xAB, count: Int(size)))
        try file.close()
    }
}

@Test func theCopyIsOneCompleteFile() throws {
    let folder = try CatalogFolder()

    let copied = try folder.catalog.copyCatalog(toFileAtPath: folder.copyURL.path)

    #expect(copied == CopiedCatalog(catalogNumber: CatalogDatabase.catalogNumber, annotationCount: 0))
    #expect(try FileManager.default.contentsOfDirectory(
        atPath: folder.copyURL.deletingLastPathComponent().path) == ["copy.sqlite"])
    // Bytes 18 and 19 are 2 in a catalog with a write-ahead log. Reading such a
    // copy would create files next to it.
    #expect(try Data(contentsOf: folder.copyURL)[18...19] == Data([1, 1]))
    let restored = try CatalogDatabase(path: folder.copyURL.path)
    #expect(try restored.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM media_items") } == 10)
}

@Test func theCopySaysHowMuchTheUserAddedToIt() throws {
    let folder = try CatalogFolder()
    try folder.catalog.write { db in
        try db.execute(sql: """
            UPDATE folders SET color_label = 'red';
            UPDATE media_items SET color_label = 'blue' WHERE id <= 4;
            -- Rejected counts like stars, and a photo with a label and stars has two.
            UPDATE media_items SET rating = -1 WHERE id = 3;
            UPDATE media_items SET rating = 5 WHERE id = 7;
            -- A missing photo keeps its label.
            UPDATE media_items SET is_missing = 1 WHERE id = 4;
            INSERT INTO keywords (id, name, canonical_name) VALUES (1, 'Sea', 'sea'), (2, 'Hut', 'hut');
            INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 1), (2, 1), (2, 2);
            """)
    }
    let labelsRatingsAndKeywords = 1 + 4 + 2 + 2 + 3
    // Each kind has another number, so that none can stand for another one.
    let trips = try folder.catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    _ = try folder.catalog.createCollectionFolder(named: CollectionName("Europe"), inFolder: trips)
    for number in 1...5 {
        _ = try folder.catalog.createSmartCollection(
            named: CollectionName("Collection \(number)"), rules: RuleTree(.kind(.photo)), inFolder: number == 1 ? trips : nil)
    }
    for label in ChidoriDomain.Label.allCases.prefix(3) {
        _ = try folder.catalog.setLabelName(LabelName("My \(label.rawValue)"), for: label)
    }
    #expect(try folder.catalog.copyCatalog(toFileAtPath: folder.copyURL.path).annotationCount
        == labelsRatingsAndKeywords + 2 + 5 + 3)
}

/// Each write gives all items the same label, so a copy with two labels would mix
/// two moments.
@Test(.timeLimit(.minutes(2)))
func theCopyShowsOneMomentWhileTheCatalogIsWrittenTo() async throws {
    let folder = try CatalogFolder(itemCount: 20_000)
    let catalog = folder.catalog
    let labels = ChidoriDomain.Label.allCases
    // `Task.isCancelled` tells the writer to stop.
    let (writes, written) = AsyncStream.makeStream(of: Int.self)
    let writer = Task.detached {
        var count = 0
        while !Task.isCancelled {
            try catalog.write { db in
                try db.execute(
                    sql: "UPDATE media_items SET color_label = ?",
                    arguments: [labels[count % labels.count].rawValue]
                )
            }
            count += 1
            written.yield(count)
        }
        return count
    }
    defer { writer.cancel() }
    var iterator = writes.makeAsyncIterator()
    _ = await iterator.next()

    for number in 1...5 {
        let path = folder.url.appendingPathComponent("copies/\(number).sqlite").path
        _ = try catalog.copyCatalog(toFileAtPath: path)
        let copy = try DatabaseQueue(path: path)
        let found = try await copy.read { db in
            try String.fetchAll(db, sql: "SELECT DISTINCT color_label FROM media_items")
        }
        #expect(found.count == 1)
    }

    writer.cancel()
    #expect(try await writer.value > 1)
}

/// If the copy locked the catalog, the label would have to wait until it ends.
@Test func aLabelSetDuringTheCopyIsSavedBeforeTheCopyEnds() throws {
    let folder = try CatalogFolder()
    let catalog = folder.catalog
    let isSaved = DispatchSemaphore(value: 0)
    func labelCount(_ db: Database) throws -> Int? {
        try Int.fetchOne(db, sql: "SELECT COUNT(color_label) FROM media_items")
    }

    _ = try catalog.copyCatalog(toFileAtPath: folder.copyURL.path, beforeCopyEnds: { _ in
        Thread.detachNewThread {
            try? catalog.write { try $0.execute(sql: "UPDATE media_items SET color_label = 'red'") }
            isSaved.signal()
        }
        // The limit only ends a test that fails.
        #expect(isSaved.wait(timeout: .now() + 10) == .success)
    })

    #expect(try catalog.read(labelCount) == 10)
    // The copy still shows the moment at which it began.
    #expect(try DatabaseQueue(path: folder.copyURL.path).read(labelCount) == 0)
}

@Test func aFullDiskOnTheMacIsReported() throws {
    let folder = try CatalogFolder(itemCount: 5_000)

    #expect(throws: CatalogBackupError.macFull) {
        // SQLite then reports the same error as for a full disk.
        try folder.catalog.copyCatalog(toFileAtPath: folder.copyURL.path) { db in
            try db.execute(sql: "PRAGMA max_page_count = 10")
        }
    }
}

@Test func aFolderThatCannotBeWrittenToIsReported() throws {
    let folder = try CatalogFolder()

    #expect(throws: CatalogBackupError.catalogNotCopied) {
        _ = try folder.catalog.copyCatalog(toFileAtPath: folder.url.path + "/nowhere/copy.sqlite")
    }
}

@Test func aDamagedCatalogIsReported() throws {
    let folder = try CatalogFolder(itemCount: 5_000)
    // Moves everything into the catalog file itself.
    try folder.catalog.dbQueue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    let file = try FileHandle(forUpdating: folder.catalogURL)
    let size = try file.seekToEnd()
    // The second half of the file, so that opening the catalog still works.
    try file.seek(toOffset: size / 2 / 4_096 * 4_096)
    try file.write(contentsOf: Data(repeating: 0xAB, count: 20 * 4_096))
    try file.close()
    let damaged = try CatalogDatabase(path: folder.catalogURL.path)

    #expect(throws: CatalogBackupError.catalogDamaged) { try damaged.checkCatalog(thoroughly: false) }
    #expect(throws: CatalogBackupError.catalogDamaged) {
        _ = try damaged.copyCatalog(toFileAtPath: folder.copyURL.path)
    }
}

/// The short check after a launch doesn't compare an index with its table, or foreign keys.
@Test(arguments: HiddenDamage.allCases)
func theCheckOfACopyFindsWhatTheShortCheckMisses(damage: HiddenDamage) throws {
    let folder = try CatalogFolder()
    try folder.catalog.dbQueue.close()
    try damage.happen(toCatalogAt: folder.catalogURL.path)
    let damaged = try CatalogDatabase(path: folder.catalogURL.path)

    #expect(throws: Never.self) { try damaged.checkCatalog(thoroughly: false) }
    #expect(throws: CatalogBackupError.catalogDamaged) { try damaged.checkCatalog(thoroughly: true) }
    #expect(throws: CatalogBackupError.catalogDamaged) {
        _ = try damaged.copyCatalog(toFileAtPath: folder.copyURL.path)
    }
}

@Test func checkingTheCatalogItselfSaysOnlyThatItIsDamagedIfItIs() throws {
    let folder = try CatalogFolder()
    try folder.catalog.checkCatalog(thoroughly: false)
    try folder.catalog.dbQueue.close()
    #expect(throws: CatalogBackupError.catalogNotCopied) { try folder.catalog.checkCatalog(thoroughly: false) }
}

/// So chidori knows that a restored backup isn't the catalog that was damaged.
@Test func aRestoredCatalogIsAnotherFileInTheSamePlace() throws {
    let folder = try CatalogFolder()
    let before = try #require(folder.catalog.catalogFileID)
    // Another size and date, but the same file.
    try folder.catalog.dbQueue.writeWithoutTransaction { db in
        try db.execute(sql: "CREATE TABLE more AS SELECT zeroblob(1000000) AS bytes")
        try db.checkpoint(.truncate)
    }
    #expect(try CatalogDatabase(path: folder.catalogURL.path).catalogFileID == before)
    _ = try folder.catalog.copyCatalog(toFileAtPath: folder.copyURL.path)
    try folder.catalog.dbQueue.close()

    // As docs/RELEASING.md says.
    for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: folder.catalogURL.path + suffix) {
        try FileManager.default.moveItem(
            atPath: folder.catalogURL.path + suffix, toPath: folder.url.path + "/set aside" + suffix)
    }
    try FileManager.default.copyItem(at: folder.copyURL, to: folder.catalogURL)
    #expect(try #require(CatalogDatabase(path: folder.catalogURL.path).catalogFileID) != before)
    #expect(try CatalogDatabase(path: ":memory:").catalogFileID == nil)
}

/// An empty database passes SQLite's own check.
@Test func aCopyWithoutTheExpectedMigrationsIsReported() throws {
    let folder = try CatalogFolder()
    try folder.catalog.write { try $0.execute(sql: "DELETE FROM grdb_migrations") }

    #expect(throws: CatalogBackupError.catalogDamaged) {
        _ = try folder.catalog.copyCatalog(toFileAtPath: folder.copyURL.path)
    }
}

/// Opening the catalog still works, but not reading this table.
@Test(arguments: ["folders", "volumes"])
func aDamagedTableIsToldFromOtherProblems(table: String) throws {
    let folder = try CatalogFolder()
    func read(_ catalog: CatalogDatabase) throws {
        _ = try catalog.rootFolder()
        _ = try catalog.volume(id: 1)
    }
    try read(folder.catalog)
    try folder.damage(table)
    let damaged = try CatalogDatabase(path: folder.catalogURL.path)
    #expect(throws: CatalogError.damaged) { try read(damaged) }

    let closed = try CatalogFolder()
    try closed.catalog.dbQueue.close()
    #expect(throws: CatalogError.storageFailure) { try read(closed.catalog) }
}

/// What chidori finds out before it opens the catalog itself, which could change the files.
@Test func aFileThatIsNoCatalogIsDamagedAndStaysAsItIs() throws {
    let folder = try CatalogFolder()
    let files = folder.url.appendingPathComponent("files")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let path = files.appendingPathComponent("catalog.sqlite")
    try folder.catalog.dbQueue.writeWithoutTransaction { _ = try $0.checkpoint(.truncate) }
    let whole = try Data(contentsOf: folder.catalogURL)
    let damages = [
        Data(repeating: 0xAB, count: 8_192),
        // The first page lists the tables.
        whole.prefix(100) + Data(repeating: 0xAB, count: 3_996) + whole.dropFirst(4_096),
        whole.prefix(4_096),
    ]
    for (number, content) in damages.enumerated() {
        try content.write(to: path)
        #expect("damage \(number)") {
            _ = try CatalogDatabase(path: path.path)
        } throws: { CatalogDatabase.meansDamage($0) }
        #expect(try Data(contentsOf: path) == content)
        #expect(try FileManager.default.contentsOfDirectory(atPath: files.path) == ["catalog.sqlite"])
    }
    // A folder isn't a damaged catalog, but something else that is in the way.
    #expect {
        _ = try CatalogDatabase(path: folder.url.path)
    } throws: { !CatalogDatabase.meansDamage($0) }
}

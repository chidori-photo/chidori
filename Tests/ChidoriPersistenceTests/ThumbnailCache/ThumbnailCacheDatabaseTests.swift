// Covers features/thumbnails/thumbnail-cache-adapters.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func cacheKey(_ name: String) throws -> ThumbnailKey {
    try ThumbnailKey.make(
        spec: .current,
        volumeID: 1,
        path: try RelativePath("Library/Photos/\(name).jpg"),
        fileSize: 100,
        modifiedAt: 1_000,
        editVersion: 0
    )
}

private func cacheEntry(
    key: ThumbnailKey,
    itemID: Int64,
    spec: ThumbnailSpec = .current,
    editVersion: Int64 = 0,
    fileSize: Int64 = 123,
    lastAccess: Int64 = 10,
    isChecked: Bool = false
) throws -> ThumbnailCacheEntry {
    try ThumbnailCacheEntry(
        key: key,
        itemID: itemID,
        spec: spec,
        editVersion: editVersion,
        fileSize: fileSize,
        lastAccess: lastAccess,
        isChecked: isChecked
    )
}

private final class FakeThumbnailCacheIndex: ThumbnailCacheIndex, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [ThumbnailKey: ThumbnailCacheEntry] = [:]

    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        lock.lock()
        defer { lock.unlock() }
        return rows[key]
    }

    func upsert(_ entry: ThumbnailCacheEntry) throws {
        lock.lock()
        rows[entry.key] = entry
        lock.unlock()
    }

    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        guard timestamp >= 0 else {
            throw ThumbnailCacheError.invalidEntry
        }
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            guard let old = rows[key] else { continue }
            rows[key] = try ThumbnailCacheEntry(
                key: old.key,
                itemID: old.itemID,
                spec: old.spec,
                editVersion: old.editVersion,
                fileSize: old.fileSize,
                lastAccess: timestamp,
                isChecked: old.isChecked
            )
        }
    }

    func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        let sorted = rows.values.sorted {
            ($0.lastAccess, $0.key.hex) < ($1.lastAccess, $1.key.hex)
        }
        return Array(sorted.prefix(limit))
    }

    func totalBytes() throws -> Int64 {
        try oldestEntries(limit: .max).reduce(0) { $0 + $1.fileSize }
    }

    func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        for key in keys {
            try deleteFile(key)
            _ = lock.withLock { rows.removeValue(forKey: key) }
        }
    }
}

private protocol ThumbnailCacheIndexFixture {
    var index: any ThumbnailCacheIndex { get }
    func tearDown()
}

private struct FakeIndexFixture: ThumbnailCacheIndexFixture {
    let index: any ThumbnailCacheIndex = FakeThumbnailCacheIndex()
    func tearDown() {}
}

private struct DatabaseIndexFixture: ThumbnailCacheIndexFixture {
    let index: any ThumbnailCacheIndex
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-thumb-index-\(UUID().uuidString).sqlite")
        index = try ThumbnailCacheDatabase(path: url.path)
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(atPath: url.path + "-wal")
        try? FileManager.default.removeItem(atPath: url.path + "-shm")
    }
}

private func assertThumbnailCacheIndexContract(_ fixture: any ThumbnailCacheIndexFixture) throws {
    let index = fixture.index
    let keyA = try cacheKey("a")
    let keyB = try cacheKey("b")
    let keyMissing = try cacheKey("missing")
    let spec = try ThumbnailSpec(
        version: 2,
        format: .jpegBaseline,
        maxPixelSize: 1024,
        jpegQuality: 0.85,
        rendererVersion: 3
    )
    let entryA = try cacheEntry(
        key: keyA,
        itemID: 11,
        spec: spec,
        editVersion: 4,
        fileSize: 200,
        lastAccess: 100,
        isChecked: true
    )
    let entryB = try cacheEntry(key: keyB, itemID: 22, fileSize: 300, lastAccess: 50)

    #expect(try index.entry(for: keyA) == nil)
    #expect(try index.oldestEntries(limit: .max).isEmpty)
    #expect(try index.totalBytes() == 0)

    try index.upsert(entryA)
    try index.upsert(entryB)
    #expect(try index.entry(for: keyA) == entryA)
    #expect(try index.entry(for: keyB) == entryB)
    #expect(try index.entry(for: keyMissing) == nil)
    #expect(try index.oldestEntries(limit: .max) == [entryB, entryA])
    #expect(try index.oldestEntries(limit: 1) == [entryB])
    #expect(try index.totalBytes() == 500)

    // Upserting the same key updates the row rather than duplicating it.
    let entryA2 = try cacheEntry(
        key: keyA,
        itemID: 11,
        spec: spec,
        editVersion: 4,
        fileSize: 260,
        lastAccess: 150
    )
    try index.upsert(entryA2)
    #expect(try index.totalBytes() == 560)
    #expect(try index.entry(for: keyA) == entryA2, "no longer checked either")
    #expect(try index.oldestEntries(limit: .max).count == 2)
    try index.upsert(try cacheEntry(key: keyB, itemID: 22, fileSize: 300, lastAccess: 50, isChecked: true))

    try index.touch(keys: [keyA, keyB, keyMissing], at: 250)
    let touchedA = try #require(try index.entry(for: keyA))
    let touchedB = try #require(try index.entry(for: keyB))
    #expect(touchedA.lastAccess == 250)
    #expect(touchedB.lastAccess == 250)
    #expect(touchedA.itemID == 11)
    #expect(touchedA.spec == spec)
    #expect(touchedA.editVersion == 4)
    #expect(touchedB.fileSize == 300)
    #expect(touchedB.isChecked && !touchedA.isChecked)
    #expect(throws: ThumbnailCacheError.invalidEntry) {
        try index.touch(keys: [keyA], at: -1)
    }

    // A file that can't be deleted ends the batch. Only the files before it are gone, and
    // so are their entries.
    var triedFiles: [ThumbnailKey] = []
    #expect(throws: ThumbnailCacheError.storageFailure) {
        try index.remove(keys: [keyB, keyA, keyMissing]) { key in
            triedFiles.append(key)
            if key == keyA { throw ThumbnailCacheError.storageFailure }
        }
    }
    #expect(triedFiles == [keyB, keyA])
    #expect(try index.oldestEntries(limit: .max) == [touchedA])
    #expect(try index.totalBytes() == 260)
    try index.upsert(touchedB)

    var deletedFiles: [ThumbnailKey] = []
    try index.remove(keys: [keyA, keyMissing]) { deletedFiles.append($0) }
    #expect(deletedFiles == [keyA, keyMissing])
    #expect(try index.entry(for: keyA) == nil)
    #expect(try index.oldestEntries(limit: .max) == [touchedB])
    #expect(try index.totalBytes() == 300)
}

@Test func fakeThumbnailCacheIndexSatisfiesContract() throws {
    try assertThumbnailCacheIndexContract(FakeIndexFixture())
}

@Test func thumbnailCacheDatabaseSatisfiesContract() throws {
    let fixture = try DatabaseIndexFixture()
    defer { fixture.tearDown() }
    try assertThumbnailCacheIndexContract(fixture)
}

/// The index that the app uses, in a folder of its own.
private struct SelfRepairingIndexFixture: ThumbnailCacheIndexFixture {
    let index: any ThumbnailCacheIndex
    let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-thumb-index-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        index = try SelfRepairingThumbnailCacheIndex(directory: folder) { _ in }
    }

    func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }
}

@Test func selfRepairingThumbnailCacheIndexSatisfiesContract() throws {
    let fixture = try SelfRepairingIndexFixture()
    defer { fixture.tearDown() }
    try assertThumbnailCacheIndexContract(fixture)
}

@Test func thumbnailCacheDatabaseRejectsCorruptStoredRows() throws {
    let fixture = try DatabaseIndexFixture()
    defer { fixture.tearDown() }
    let url = fixture.url
    let database = try ThumbnailCacheDatabase(path: url.path)
    let queue = try DatabaseQueue(path: url.path)
    let key = try cacheKey("corrupt")
    try database.upsert(try cacheEntry(key: key, itemID: 1, fileSize: 100))

    // Disable CHECK enforcement on this test connection so the row can be
    // corrupted in place and the adapter's read validation exercised.
    try queue.write { db in
        try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
        try db.execute(
            sql: "UPDATE thumbnail_cache SET spec_max_pixel_size = 0 WHERE key = ?",
            arguments: [key.hex]
        )
    }
    #expect(throws: ThumbnailCacheError.invalidStoredData) {
        _ = try database.entry(for: key)
    }
}

@Test func thumbnailCacheDatabaseHandlesEachMalformedFieldVariant() throws {
    enum Mutation {
        case key(String)
        case column(String, any DatabaseValueConvertible)
    }
    let variants: [(String, Mutation)] = [
        ("nonHexKey", .key(String(repeating: "z", count: 64))),
        ("shortKey", .key("abcd")),
        ("badFormat", .column("spec_format", "png")),
        ("zeroSpecVersion", .column("spec_version", 0)),
        ("zeroMaxPixel", .column("spec_max_pixel_size", 0)),
        ("tooLargeMaxPixel", .column("spec_max_pixel_size", 16_385)),
        ("nanQuality", .column("spec_jpeg_quality_bits", Int64(bitPattern: Double.nan.bitPattern))),
        ("qualityTooLarge", .column("spec_jpeg_quality_bits", Int64(bitPattern: Double(1.5).bitPattern))),
        ("zeroRendererVersion", .column("renderer_version", 0)),
        ("negativeEditVersion", .column("edit_version", -1)),
        ("zeroItemID", .column("item_id", 0)),
        ("negativeFileSize", .column("file_size", -5)),
        ("negativeLastAccess", .column("last_access", -1)),
    ]

    for (label, mutation) in variants {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-thumb-corrupt-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(atPath: url.path + "-wal")
            try? FileManager.default.removeItem(atPath: url.path + "-shm")
        }
        let database = try ThumbnailCacheDatabase(path: url.path)
        let queue = try DatabaseQueue(path: url.path)
        let key = try cacheKey(label)
        try database.upsert(try cacheEntry(key: key, itemID: 1, lastAccess: 10))
        let good = try cacheEntry(
            key: try cacheKey("good"),
            itemID: 2,
            fileSize: 200,
            lastAccess: 20
        )
        try database.upsert(good)

        switch mutation {
        case .key(let badKey):
            try queue.write { db in
                try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
                try db.execute(
                    sql: "UPDATE thumbnail_cache SET key = ? WHERE key = ?",
                    arguments: [badKey, key.hex]
                )
            }
        case .column(let column, let value):
            try queue.write { db in
                try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
                try db.execute(
                    sql: "UPDATE thumbnail_cache SET \(column) = ? WHERE key = ?",
                    arguments: [value, key.hex]
                )
            }
        }
        if case .column = mutation {
            #expect(throws: ThumbnailCacheError.invalidStoredData, "entry \(label)") {
                _ = try database.entry(for: key)
            }
        }
        // The malformed row is the oldest. It is removed and doesn't take the
        // place of the next one.
        #expect(try database.oldestEntries(limit: 1) == [good], "entries \(label)")
        #expect(try database.totalBytes() == 200, "total \(label)")
    }
}

private struct StubThumbnailGenerator: ThumbnailGenerator {
    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> Data {
        throw ThumbnailCacheError.storageFailure
    }
}

private struct EmptyThumbnailFileStore: ThumbnailFileStore {
    func readThumbnail(for key: ThumbnailKey) throws -> Data? { nil }
    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {}
    func removeThumbnail(for key: ThumbnailKey) throws {}
}

private struct StubClock: CatalogClock {
    func nowMilliseconds() -> Int64 { 1_000 }
    func awakeTime() -> Duration { .zero }
}

@Test func unreadableOldestEntryDoesNotStopTheCleanup() async throws {
    let fixture = try DatabaseIndexFixture()
    defer { fixture.tearDown() }
    let database = try ThumbnailCacheDatabase(path: fixture.url.path)
    let unreadable = try cacheKey("unreadable")
    try database.upsert(try cacheEntry(key: unreadable, itemID: 1, fileSize: 1_000, lastAccess: 0))
    for number in 1...5 {
        try database.upsert(
            try cacheEntry(
                key: try cacheKey("\(number)"),
                itemID: Int64(number),
                fileSize: 100,
                lastAccess: Int64(number)
            )
        )
    }
    // 64 characters pass the table's own check, but aren't a hash.
    try await DatabaseQueue(path: fixture.url.path).write { db in
        try db.execute(
            sql: "UPDATE thumbnail_cache SET key = ? WHERE key = ?",
            arguments: [String(repeating: "z", count: 64), unreadable.hex]
        )
    }
    let service = ThumbnailService(
        generator: StubThumbnailGenerator(),
        fileStore: EmptyThumbnailFileStore(),
        cacheIndex: database,
        clock: StubClock(),
        budget: try ThumbnailCacheBudget(highWaterBytes: 10_000, lowWaterBytes: 9_000)
    )

    try await service.updateBudget(
        try ThumbnailCacheBudget(highWaterBytes: 450, lowWaterBytes: 400)
    )
    // Removing the unreadable entry counts, so only one good entry goes too.
    #expect(try database.oldestEntries(limit: .max).map(\.itemID) == [2, 3, 4, 5])
    #expect(try database.totalBytes() == 400)
}

@Test func thumbnailCacheDatabaseSchemaEnforcesStrictChecks() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-schema-\(UUID().uuidString).sqlite")
    defer {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(atPath: url.path + "-wal")
        try? FileManager.default.removeItem(atPath: url.path + "-shm")
    }
    _ = try ThumbnailCacheDatabase(path: url.path)
    let queue = try DatabaseQueue(path: url.path)
    let insertSQL = """
        INSERT INTO thumbnail_cache (
            key, item_id, spec_version, spec_format,
            spec_max_pixel_size, spec_jpeg_quality_bits,
            renderer_version, edit_version, file_size, last_access
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
    let validKey = try cacheKey("schema").hex
    let validQuality = Int64(bitPattern: Double(0.8).bitPattern)
    let invalidRows: [(String, [any DatabaseValueConvertible])] = [
        ("short key", ["abcd", 1, 1, "jpeg-baseline", 512, validQuality, 1, 0, 10, 1]),
        ("bad format", [validKey, 1, 1, "png", 512, validQuality, 1, 0, 10, 1]),
        ("zero item", [validKey, 0, 1, "jpeg-baseline", 512, validQuality, 1, 0, 10, 1]),
        ("zero max pixel", [validKey, 1, 1, "jpeg-baseline", 0, validQuality, 1, 0, 10, 1]),
        ("large max pixel", [validKey, 1, 1, "jpeg-baseline", 16_385, validQuality, 1, 0, 10, 1]),
        ("zero renderer", [validKey, 1, 1, "jpeg-baseline", 512, validQuality, 0, 0, 10, 1]),
        ("negative edit", [validKey, 1, 1, "jpeg-baseline", 512, validQuality, 1, -1, 10, 1]),
        ("zero size", [validKey, 1, 1, "jpeg-baseline", 512, validQuality, 1, 0, 0, 1]),
        ("negative access", [validKey, 1, 1, "jpeg-baseline", 512, validQuality, 1, 0, 10, -1]),
        ("text in integer", [validKey, "abc", 1, "jpeg-baseline", 512, validQuality, 1, 0, 10, 1]),
    ]
    for (label, values) in invalidRows {
        #expect(throws: DatabaseError.self, "constraint \(label)") {
            try queue.write { db in
                try db.execute(
                    sql: insertSQL,
                    arguments: StatementArguments(values)
                )
            }
        }
    }
}

@Test func thumbnailCacheDatabasePersistsAcrossReopen() throws {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-reopen-\(UUID().uuidString).sqlite")
    defer {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(atPath: url.path + "-wal")
        try? FileManager.default.removeItem(atPath: url.path + "-shm")
    }
    let key = try cacheKey("reopen")
    let entry = try cacheEntry(key: key, itemID: 77, editVersion: 2, fileSize: 999, lastAccess: 55)
    do {
        let database = try ThumbnailCacheDatabase(path: url.path)
        try database.upsert(entry)
    }
    let reopened = try ThumbnailCacheDatabase(path: url.path)
    #expect(try reopened.entry(for: key) == entry)
    #expect(try reopened.oldestEntries(limit: .max) == [entry])
    #expect(try reopened.totalBytes() == 999)
}

/// Opens two copies of the cache index on one file, like two copies of the app.
private func withSharedCacheFile(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-thumb-shared-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory.appendingPathComponent("index.sqlite"))
}

@Test func storedTotalCountsChangesFromAnotherCopyOfTheApp() throws {
    try withSharedCacheFile { url in
        let first = try ThumbnailCacheDatabase(path: url.path)
        let second = try ThumbnailCacheDatabase(path: url.path)
        try first.upsert(try cacheEntry(key: try cacheKey("a"), itemID: 1, fileSize: 200))
        try second.upsert(try cacheEntry(key: try cacheKey("b"), itemID: 2, fileSize: 300))
        try second.upsert(try cacheEntry(key: try cacheKey("a"), itemID: 1, fileSize: 50))
        #expect(try first.totalBytes() == 350)
        try first.remove(keys: [try cacheKey("b")])
        #expect(try second.totalBytes() == 50)
    }
}

/// The other copy makes the tables after this one saw that there are none, and before it
/// makes them itself.
@Test func anIndexThatAnotherCopyOfTheAppMakesAtTheSameTimeIsNotDamaged() throws {
    try withSharedCacheFile { url in
        let entry = try cacheEntry(key: try cacheKey("a"), itemID: 1)
        let isFirst = Mutex(true)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            // SQLite calls this right before it runs a statement. A migration starts with
            // this one, when what is applied has been read already.
            db.trace(options: .statement) { event in
                guard case .statement(let statement) = event,
                      statement.sql.hasPrefix("BEGIN IMMEDIATE"),
                      isFirst.withLock({ value in defer { value = false }; return value }) else {
                    return
                }
                do {
                    try ThumbnailCacheDatabase(path: url.path).upsert(entry)
                } catch {
                    Issue.record(error)
                }
            }
        }
        let database = try ThumbnailCacheDatabase(path: url.path, configuration: configuration)
        #expect(!isFirst.withLock { $0 })
        #expect(try database.entry(for: entry.key) == entry)
        #expect(try database.totalBytes() == entry.fileSize)
    }
}

@Test func openingAnExistingCacheCountsItsEntries() throws {
    try withSharedCacheFile { url in
        // Build the cache as the version before the stored total left it.
        let old = try DatabaseQueue(path: url.path)
        try ThumbnailCacheDatabase.migrator.migrate(old, upTo: "thumbnail_cache_v1")
        try old.write { db in
            for (name, size) in [("a", 200), ("b", 300)] {
                try db.execute(
                    sql: """
                        INSERT INTO thumbnail_cache VALUES
                        (?, 1, 1, 'jpeg-baseline', 512, ?, 1, 0, ?, 10)
                        """,
                    arguments: [try cacheKey(name).hex, Int64(bitPattern: Double(0.8).bitPattern), size]
                )
            }
        }
        try old.close()

        let database = try ThumbnailCacheDatabase(path: url.path)
        #expect(try database.totalBytes() == 500)
        try database.remove(keys: [try cacheKey("a")])
        #expect(try database.totalBytes() == 300)
    }
}

/// Version 0.1.9 doesn't look for migrations that it doesn't know, so it goes on using the index.
@Test func whatTheLastReleaseAddsAfterwardsIsUnchecked() throws {
    try withSharedCacheFile { url in
        let entry = try cacheEntry(key: try cacheKey("a"), itemID: 1)
        _ = try ThumbnailCacheDatabase(path: url.path)
        try DatabaseQueue(path: url.path).write { db in
            // As version 0.1.9 does it.
            try db.execute(
                sql: """
                    INSERT INTO thumbnail_cache (
                        key, item_id, spec_version, spec_format,
                        spec_max_pixel_size, spec_jpeg_quality_bits,
                        renderer_version, edit_version, file_size, last_access
                    ) VALUES (?, 1, 1, 'jpeg-baseline', 512, ?, 1, 0, 123, 10)
                    """,
                arguments: [entry.key.hex, Int64(bitPattern: Double(0.8).bitPattern)]
            )
        }
        let database = try ThumbnailCacheDatabase(path: url.path)
        #expect(try database.entry(for: entry.key) == entry)
        #expect(try database.totalBytes() == 123)
        // The column is there, and holds both values.
        let checked = try cacheEntry(key: entry.key, itemID: 1, isChecked: true)
        try database.upsert(checked)
        #expect(try database.entry(for: entry.key) == checked)
    }
}

@Test func noOtherCopyCanWriteWhileFilesAndEntriesAreRemoved() throws {
    try withSharedCacheFile { url in
        let database = try ThumbnailCacheDatabase(path: url.path)
        let key = try cacheKey("a")
        try database.upsert(try cacheEntry(key: key, itemID: 1))
        // A plain GRDB queue fails at once when the file is locked.
        let other = try DatabaseQueue(path: url.path)
        try database.remove(keys: [key]) { _ in
            let error = #expect(throws: DatabaseError.self) {
                try other.write { db in
                    try db.execute(sql: "UPDATE thumbnail_cache SET last_access = 99")
                }
            }
            #expect(error?.resultCode == .SQLITE_BUSY)
        }
        #expect(try database.entry(for: key) == nil)
    }
}

@Test func writeWaitsForAnotherCopyOfTheAppInsteadOfFailing() throws {
    try withSharedCacheFile { url in
        let database = try ThumbnailCacheDatabase(path: url.path)
        let other = try DatabaseQueue(path: url.path)
        let entry = try cacheEntry(key: try cacheKey("a"), itemID: 1)
        // A test can't see when a write starts waiting, so it can't free the
        // file at the right moment. Instead the other copy never frees it, and
        // the write must keep trying for about its 2 seconds before it fails.
        // A slow Mac only makes this longer, so the lower bound is reliable.
        try other.write { _ in
            let waited = ContinuousClock().measure {
                #expect(throws: ThumbnailCacheError.storageFailure) {
                    try database.upsert(entry)
                }
            }
            #expect(waited >= .seconds(1))
        }
        try database.upsert(entry)
        #expect(try database.entry(for: entry.key) == entry)
    }
}

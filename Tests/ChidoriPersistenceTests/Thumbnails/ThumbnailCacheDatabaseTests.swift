// Covers features/thumbnails/thumbnail-cache-adapters.feature.
import Foundation
import GRDB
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
    lastAccess: Int64 = 10
) throws -> ThumbnailCacheEntry {
    try ThumbnailCacheEntry(
        key: key,
        itemID: itemID,
        spec: spec,
        editVersion: editVersion,
        fileSize: fileSize,
        lastAccess: lastAccess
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
                lastAccess: timestamp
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
        }
        lock.lock()
        for key in keys {
            rows.removeValue(forKey: key)
        }
        lock.unlock()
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
        lastAccess: 100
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
    #expect(try index.entry(for: keyA) == entryA2)
    #expect(try index.oldestEntries(limit: .max).count == 2)

    try index.touch(keys: [keyA, keyB, keyMissing], at: 250)
    let touchedA = try #require(try index.entry(for: keyA))
    let touchedB = try #require(try index.entry(for: keyB))
    #expect(touchedA.lastAccess == 250)
    #expect(touchedB.lastAccess == 250)
    #expect(touchedA.itemID == 11)
    #expect(touchedA.spec == spec)
    #expect(touchedA.editVersion == 4)
    #expect(touchedB.fileSize == 300)
    #expect(throws: ThumbnailCacheError.invalidEntry) {
        try index.touch(keys: [keyA], at: -1)
    }

    // A file that can't be deleted keeps every entry of the batch.
    #expect(throws: (any Error).self) {
        try index.remove(keys: [keyB, keyA]) { key in
            if key == keyA { throw ThumbnailCacheError.storageFailure }
        }
    }
    #expect(try index.totalBytes() == 560)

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
    #expect(throws: ThumbnailCacheError.invalidStoredData) {
        _ = try database.oldestEntries(limit: .max)
    }
}

@Test func thumbnailCacheDatabaseRejectsEachMalformedFieldVariant() throws {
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
        try database.upsert(try cacheEntry(key: key, itemID: 1))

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
        #expect(throws: ThumbnailCacheError.invalidStoredData, "entries \(label)") {
            _ = try database.oldestEntries(limit: .max)
        }
        if case .column = mutation {
            #expect(throws: ThumbnailCacheError.invalidStoredData, "entry \(label)") {
                _ = try database.entry(for: key)
            }
        }
    }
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
        // The other copy waits too, or its commit could fail while this one
        // checks the lock.
        var configuration = Configuration()
        configuration.busyMode = .timeout(2)
        let other = try DatabaseQueue(path: url.path, configuration: configuration)
        let entry = try cacheEntry(key: try cacheKey("a"), itemID: 1)
        let started = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        try other.write { db in
            try db.execute(sql: "UPDATE thumbnail_cache SET last_access = 99")
            DispatchQueue.global().async(group: group) {
                started.signal()
                #expect(throws: Never.self) { try database.upsert(entry) }
            }
            started.wait()
        }
        group.wait()
        #expect(try database.entry(for: entry.key) == entry)
    }
}

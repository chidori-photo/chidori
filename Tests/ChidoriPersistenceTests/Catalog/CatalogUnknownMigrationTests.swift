// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

/// How the newer version left the catalog's files behind.
enum LeftoverFiles: CaseIterable {
    /// Closed normally: only `catalog.sqlite`.
    case none
    /// Only `catalog.sqlite`, but in SQLite's WAL mode, like a restored backup.
    /// Merely opening it creates `-wal` and `-shm` files next to it.
    case noneInWALMode
    /// Crashed in WAL mode: the unknown migration is only in the `-wal` file.
    case writeAheadLog
    /// Crashed during a write: the next normal open rolls the catalog back
    /// from the `-journal` file and deletes it.
    case rollbackJournal
}

/// Every file in `directory` with its contents, keyed by name.
private func files(in directory: URL) throws -> [String: Data] {
    let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    return try Dictionary(uniqueKeysWithValues: urls.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
}

private let unknownMigrationSQL =
    "INSERT INTO grdb_migrations (identifier) VALUES ('v999_from_a_newer_version')"

/// Copies the folder `live` in the middle of a write by `queue`, as a crash
/// would leave it: changed pages are already in `catalog.sqlite`, and the old
/// ones are in the journal. The write starts with `sql`.
private func copyDuringWrite(
    _ queue: DatabaseQueue,
    startingWith sql: String = "",
    from live: URL,
    to copied: URL
) throws {
    try queue.write { db in
        for id in 1...2_000 {
            try insertVolume(db, id: Int64(id), key: "nas.local/share-\(id)")
        }
    }
    try queue.writeWithoutTransaction { db in
        // A tiny page cache makes SQLite write changed pages to the catalog
        // before the transaction ends. Apple's SQLite needs `cache_spill` too.
        try db.execute(sql: "PRAGMA cache_size = 1; PRAGMA cache_spill = 1")
        try db.inTransaction {
            try db.execute(sql: sql)
            try db.execute(sql: "UPDATE volumes SET identity_key = identity_key || '-renamed'")
            try FileManager.default.copyItem(at: live, to: copied)
            return .rollback
        }
    }
    let journal = try Data(contentsOf: copied.appendingPathComponent("catalog.sqlite-journal"))
    // SQLite ignores a journal that starts with a zero byte.
    #expect(journal.first != 0)
}

/// Makes a catalog with an unknown migration in `directory`, and returns it.
///
/// To imitate a crash, it copies the files while the connection that wrote
/// them is still open, because closing it would tidy them up.
private func makeNewerCatalog(in directory: URL, leaving leftovers: LeftoverFiles) throws -> URL {
    let live = directory.appendingPathComponent("live", isDirectory: true)
    let copied = directory.appendingPathComponent("copied", isDirectory: true)
    try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
    let queue = try DatabaseQueue(path: live.appendingPathComponent("catalog.sqlite").path)
    try CatalogDatabase.migrator.migrate(queue)

    if leftovers == .noneInWALMode || leftovers == .writeAheadLog {
        try queue.writeWithoutTransaction { db in
            _ = try String.fetchOne(db, sql: "PRAGMA journal_mode = WAL")
            // Moves everything so far into catalog.sqlite itself. Only `main`,
            // because a migration that drops a column also opens SQLite's
            // database for temporary tables, which has no log to move.
            _ = try Row.fetchOne(db, sql: "PRAGMA main.wal_checkpoint(TRUNCATE)")
        }
    }
    try queue.write { db in
        try db.execute(sql: unknownMigrationSQL)
    }

    switch leftovers {
    case .none:
        try queue.close()
        return live.appendingPathComponent("catalog.sqlite")
    case .noneInWALMode:
        // Moves the unknown migration into catalog.sqlite, so that the copy
        // needs no other file.
        try queue.writeWithoutTransaction { db in
            _ = try Row.fetchOne(db, sql: "PRAGMA main.wal_checkpoint(TRUNCATE)")
        }
        try FileManager.default.createDirectory(at: copied, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: live.appendingPathComponent("catalog.sqlite"),
            to: copied.appendingPathComponent("catalog.sqlite")
        )
    case .writeAheadLog:
        try FileManager.default.copyItem(at: live, to: copied)
    case .rollbackJournal:
        try copyDuringWrite(queue, from: live, to: copied)
    }
    try queue.close()
    return copied.appendingPathComponent("catalog.sqlite")
}

@Test(arguments: LeftoverFiles.allCases)
func refusingACatalogWithUnknownMigrationsChangesNoFile(leftovers: LeftoverFiles) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-newer-catalog-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = try makeNewerCatalog(in: directory, leaving: leftovers)
    let folder = url.deletingLastPathComponent()
    let before = try files(in: folder)
    let expectedNames: Set<String> = switch leftovers {
    case .none, .noneInWALMode: ["catalog.sqlite"]
    case .writeAheadLog: ["catalog.sqlite", "catalog.sqlite-wal", "catalog.sqlite-shm"]
    case .rollbackJournal: ["catalog.sqlite", "catalog.sqlite-journal"]
    }
    #expect(Set(before.keys) == expectedNames)

    #expect(throws: CatalogError.unknownMigrations) {
        _ = try CatalogDatabase(path: url.path)
    }

    #expect(try files(in: folder) == before)
}

@Test func checkingACatalogLeavesNoCopyBehind() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-catalog-copies-\(UUID().uuidString)", isDirectory: true)
    let copies = directory.appendingPathComponent("copies", isDirectory: true)
    try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let known = directory.appendingPathComponent("known.sqlite").path
    _ = try CatalogDatabase(path: known)
    try CatalogDatabase.refuseUnknownMigrations(inCatalogAt: known, temporaryDirectory: copies)
    #expect(try FileManager.default.contentsOfDirectory(atPath: copies.path).isEmpty)

    let newer = try makeNewerCatalog(in: directory, leaving: .none)
    #expect(throws: CatalogError.unknownMigrations) {
        try CatalogDatabase.refuseUnknownMigrations(inCatalogAt: newer.path, temporaryDirectory: copies)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: copies.path).isEmpty)
}

@Test func aCatalogWhoseUnknownMigrationNeverFinishedStillOpens() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-unfinished-migration-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let live = directory.appendingPathComponent("live", isDirectory: true)
    let copied = directory.appendingPathComponent("copied", isDirectory: true)
    try FileManager.default.createDirectory(at: live, withIntermediateDirectories: true)
    let queue = try DatabaseQueue(path: live.appendingPathComponent("catalog.sqlite").path)
    try CatalogDatabase.migrator.migrate(queue)
    try copyDuringWrite(queue, startingWith: unknownMigrationSQL, from: live, to: copied)
    try queue.close()

    let catalog = try CatalogDatabase(path: copied.appendingPathComponent("catalog.sqlite").path)

    #expect(try catalog.read(CatalogDatabase.migrator.appliedIdentifiers)
        == Set(CatalogDatabase.migrator.migrations))
}

/// The migrations before #177, which one new first migration replaced. They
/// were never released, so those catalogs aren't converted.
private let migrationsBeforeTheNewSchema = [
    "v1_catalog_schema",
    "v2_index_jobs",
    "v3_media_item_missing",
    "v4_media_item_provisional",
    "v5_media_item_folder_canonical_index",
    "v6_color_labels",
    "v7_folder_sort_indexes",
    "v8_folder_states_missing_files_and_names",
]

/// Editing the first migration gives it a new name (#102).
@Test(arguments: [
    Array(migrationsBeforeTheNewSchema.prefix(1)),
    migrationsBeforeTheNewSchema,
    ["v1_names_in_folders"],
])
func aCatalogFromBeforeTheNewSchemaIsRefusedUnchanged(migrations: [String]) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-older-catalog-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    var older = DatabaseMigrator()
    for identifier in migrations {
        older.registerMigration(identifier) { _ in }
    }
    let queue = try DatabaseQueue(path: path)
    try older.migrate(queue)
    try queue.close()
    let before = try files(in: directory)

    #expect(throws: CatalogError.unknownMigrations) {
        _ = try CatalogDatabase(path: path)
    }

    #expect(try files(in: directory) == before)
}

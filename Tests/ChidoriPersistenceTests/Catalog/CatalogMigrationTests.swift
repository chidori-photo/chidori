// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

/// Every row of the tables that hold the library, as text. The column that the
/// migration under test changes is left out.
private func contents(_ db: Database, without column: String) throws -> [String] {
    try ["volumes", "folders", "media_items", "index_jobs", "index_job_folders"].flatMap { table in
        // `rowid` is SQLite's own number for a row, and gives a fixed order.
        try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid").map { row in
            "\(table): \(row.filter { $0.0 != column })"
        }
    }
}

@Test(arguments: 1...CatalogDatabase.catalogNumber)
func migrationsMakeTheRecordedCatalog(catalogNumber: Int) throws {
    let queue = try DatabaseQueue()
    let migrator = CatalogDatabase.migrator
    try migrator.migrate(queue, upTo: migrator.migrations[catalogNumber - 1])

    let made = try queue.read(RecordedCatalogs.record)

    let recorded = try? RecordedCatalogs.sql(catalogNumber: catalogNumber)
    if made != recorded {
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("catalog-v\(catalogNumber).sql")
        try made.write(to: copy, atomically: true, encoding: .utf8)
        Issue.record("""
            Catalog \(catalogNumber) isn't the recorded one. If a release has it, undo the change \
            and add a new migration. If its migration is new, compare and copy \(copy.path) \
            to Catalog/RecordedCatalogs.
            """)
    }
}

/// Releases 0.0.1 to 0.0.3 have catalog number 1.
@Test func aCatalogOfTheFirstReleasesKeepsEverything() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-first-release-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    let queue = try DatabaseQueue(path: path)
    try queue.write { try $0.execute(sql: RecordedCatalogs.sql(catalogNumber: 1)) }
    // The job was running when chidori crashed. It had finished Indexed, and
    // Again was indexed completely once before.
    try queue.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        try db.execute(sql: """
            INSERT INTO folders
                (id, volume_id, parent_id, display_name, display_path, canonical_key,
                 index_state, last_checked_at, failure, is_missing, is_chosen, color_label)
            VALUES
                (2, 1, 1, 'Indexed', 'Library/Indexed', 'library/indexed', 'indexed', 5, NULL, 0, 1, 'red'),
                (3, 1, 1, 'Stale', 'Library/Stale', 'library/stale', 'stale', 5, 'timedOut', 0, 1, NULL),
                (4, 1, 1, 'New', 'Library/New', 'library/new', 'notIndexed', NULL, NULL, 0, 0, 'blue'),
                (5, 1, 1, 'First', 'Library/First', 'library/first', 'indexing', NULL, NULL, 0, 1, NULL),
                (6, 1, 1, 'Again', 'Library/Again', 'library/again', 'indexing', 5, NULL, 0, 1, NULL),
                (7, 1, 1, 'Gone', 'Library/Gone', 'library/gone', 'stale', 5, NULL, 1, 1, 'green');
            INSERT INTO media_items
                (folder_id, kind, display_name, canonical_name, random_key, file_size,
                 modified_at, date_added, is_missing, color_label)
            VALUES
                (2, 'photo', 'a.jpg', 'a.jpg', 1, 10, 1, 1, 0, 'red'),
                (2, 'photo', 'b.jpg', 'b.jpg', 2, 10, 1, 1, 1, 'purple'),
                (7, 'photo', 'c.jpg', 'c.jpg', 3, 10, 1, 1, 1, 'yellow');
            INSERT INTO index_jobs (id, scope_kind, status) VALUES (1, 'folders', 'running');
            INSERT INTO index_job_folders (job_id, folder_id) VALUES (1, 2), (1, 5), (1, 6);
            """)
    }
    let before = try queue.read { try contents($0, without: "subfolders_known") }
    try queue.close()

    let catalog = try CatalogDatabase(path: path)

    #expect(try catalog.read { try contents($0, without: "subfolders_known") } == before)
    #expect(try catalog.folders().filter(\.subfoldersKnown).map(\.displayName) == ["Indexed", "Stale", "Again"])
    #expect(try catalog.activeIndexJob()?.status == .running)
}

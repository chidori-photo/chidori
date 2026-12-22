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

/// Releases 0.0.1 and 0.0.2 have only the first migration. It is never edited,
/// so running it alone makes the same catalog as they do.
@Test func aCatalogOfTheFirstReleasesKeepsEverything() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-first-release-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appendingPathComponent("catalog.sqlite").path
    let queue = try DatabaseQueue(path: path)
    try CatalogDatabase.migrator.migrate(queue, upTo: "v1_chosen_folders")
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

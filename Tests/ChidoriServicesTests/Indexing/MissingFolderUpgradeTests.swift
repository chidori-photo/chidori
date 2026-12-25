// Covers updating a catalog with something present inside a missing folder, in
// features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriPersistence

/// The missing folder Trip, with photos and folders inside it that are present. Nothing can
/// save that anymore (#509). A crash left the job running, which has New and Next to do.
private let presentInsideMissingFolder = """
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key,
         index_state, last_checked_at, is_missing, subfolders_known, is_chosen, color_label)
    VALUES
        (1, 1, NULL, 'Library', 'Library', 'library', 'indexed', 5, 0, 1, 1, NULL),
        (2, 1, 1, 'Here', 'Library/Here', 'library/here', 'indexed', 5, 0, 1, 1, NULL),
        (3, 1, 1, 'Trip', 'Library/Trip', 'library/trip', 'stale', 5, 1, 0, 1, 'green'),
        (4, 1, 3, 'Day', 'Library/Trip/Day', 'library/trip/day', 'indexed', 5, 0, 1, 1, NULL),
        (5, 1, 4, 'New', 'Library/Trip/Day/New', 'library/trip/day/new', 'indexing', NULL, 0, 0, 1, NULL),
        (6, 1, 1, 'Next', 'Library/Next', 'library/next', 'indexing', NULL, 0, 0, 1, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added,
         quick_hash, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'here.jpg', 'here.jpg', 100, 1000, 1, NULL, 0, 'blue'),
        (2, 3, 'photo', 'new.jpg', 'new.jpg', 101, 1000, 1, zeroblob(32), 1, NULL),
        (3, 3, 'photo', 'red.jpg', 'red.jpg', 102, 1000, 1, NULL, 0, 'red'),
        (4, 4, 'photo', 'rome.jpg', 'rome.jpg', 103, 1000, 1, zeroblob(32), 1, 'yellow'),
        (5, 5, 'photo', 'late.jpg', 'late.jpg', 104, 1000, 1, NULL, 1, 'purple');
    INSERT INTO keywords (id, parent_id, name, canonical_name) VALUES (1, NULL, 'Rome', 'rome');
    INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 1), (3, 1), (4, 1);
    INSERT INTO index_jobs (id, scope_kind, status) VALUES (1, 'folders', 'running');
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (1, 5), (1, 6);
    """

/// Opens a catalog of release 0.1.9, which has number 8, with this version of chidori.
/// `migrationsMakeTheRecordedCatalog` proves that these migrations make the catalog of that
/// release.
private func upgradedCatalog(in directory: URL) throws -> TestCatalog {
    let path = directory.appendingPathComponent("catalog.sqlite").path
    let identity = try #require(VolumeIdentity(networkServer: "test-nas.local", share: "TestShare"))
    let queue = try DatabaseQueue(path: path)
    try CatalogDatabase.migrator.migrate(queue, upTo: "v8_items_to_match")
    try queue.write { db in
        try db.execute(
            sql: "INSERT INTO volumes (id, identity_key, kind) VALUES (1, ?, 'network')",
            arguments: [identity.canonicalKey]
        )
        try db.execute(sql: presentInsideMissingFolder)
    }
    try queue.close()
    let database = try CatalogDatabase(path: path)
    return TestCatalog(
        database: database,
        root: try #require(try database.rootFolder()),
        writer: RecordingWriter(base: database),
        identity: identity
    )
}

/// Before the update, every one of these rescans failed, whether the folder was back or not.
@Test(arguments: [true, false])
func aScheduledRescanWorksAfterTheUpgrade(folderIsBack: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-missing-folder-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try MoveLibrary(catalog: upgradedCatalog(in: directory))
    let nas = library.nas
    nas.addFolders("Library/Here", "Library/Next")
    nas.addFile("Library/Here/here.jpg", size: 100)
    if folderIsBack {
        nas.addFolders("Library/Trip", "Library/Trip/Day", "Library/Trip/Day/New")
        nas.addFile("Library/Trip/new.jpg", size: 101, content: "b")
        nas.addFile("Library/Trip/red.jpg", size: 102, content: "c")
        nas.addFile("Library/Trip/Day/rome.jpg", size: 103, content: "d")
        nas.addFile("Library/Trip/Day/New/late.jpg", size: 104, content: "e")
    }

    try await library.rescanAll()
    // The job that the crash left behind goes on, also with New if that is back.
    _ = try await library.indexer.runNextJob()

    #expect(try jobStatus(library.catalog.database, id: 1) == "completed")
    let trip = ["Library/Trip", "Library/Trip/Day", "Library/Trip/Day/New"]
    #expect(try library.catalog.database.folders().filter(\.isMissing).map(\.path.displayPath)
        == (folderIsBack ? [] : trip))
    #expect(try library.folder("Library/Next").indexState == .indexed)
    #expect(try library.folder("Library/Trip").colorLabel == .green)

    let expected: [(id: Int64, path: String, label: Label?, keywords: Set<String>)] = [
        (1, "Library/Here/here.jpg", .blue, ["Rome"]),
        (2, "Library/Trip/new.jpg", nil, []),
        (3, "Library/Trip/red.jpg", .red, ["Rome"]),
        (4, "Library/Trip/Day/rome.jpg", .yellow, ["Rome"]),
        (5, "Library/Trip/Day/New/late.jpg", .purple, []),
    ]
    for photo in expected {
        // `item` also expects that there is only one at the path.
        let item = try library.item(photo.path)
        #expect(item.id == photo.id)
        #expect(item.isMissing == (photo.id != 1 && !folderIsBack), "\(photo.path)")
        #expect(item.colorLabel == photo.label, "\(photo.path)")
        #expect(try library.names(item) == photo.keywords, "\(photo.path)")
    }
}

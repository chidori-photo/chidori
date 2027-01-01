// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

/// What migration 4 adds and migration 5 takes away again.
private let rememberedPhoto: Set = [
    "replaced_size", "replaced_hash", "replaced_modified_at", "replaced_capture_date",
]

/// What the migrations since release 0.0.4 take away or add.
private let changedSinceRelease4 = rememberedPhoto.union(["random_key"]).union(unusedSeed)

/// What migration 7 takes away: the seed of each folder, which nothing reads since the
/// whole app has one (decision 0019). Nothing else is lost.
private let unusedSeed: Set = ["shuffle_seed"]

/// What migration 11 adds. `aCatalogOfRelease0_1_14KeepsEverything` checks that all of it is empty.
private let addedForTwins: Set = ["missing_since", "last_full_rescan_at"]

/// What migration 13 adds. `aCatalogOfRelease0_1_16KeepsEverythingAndHasNoRatings` checks that
/// every photo is unrated.
private let addedForRatings: Set = ["rating"]

/// What migration 15 adds. `aCatalogOfRelease0_2_0KeepsEverythingAndListsAllFoldersOnceMore` checks that
/// it is empty.
private let addedForFolderTimes: Set = ["listed_modified_at"]

/// Every row of the tables that hold the library, as text, and the highest ID
/// that each table ever gave out. Columns that a migration changes are left out.
private func contents(_ db: Database, without columns: Set<String> = []) throws -> [String] {
    let tables = [
        "volumes", "folders", "media_items", "index_jobs", "index_job_folders", "sqlite_sequence",
    ]
    return try tables.flatMap { table in
        // `rowid` is SQLite's own number for a row, and gives a fixed order.
        try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY rowid").map { row in
            "\(table): \(row.filter { !columns.union(addedForTwins).union(addedForRatings).union(addedForFolderTimes).contains($0.0) })"
        }
    }
}

/// A catalog that a release left behind, in a temporary folder.
private struct OldCatalog {
    let directory: URL
    var path: String { directory.appendingPathComponent("catalog.sqlite").path }

    init(directory: URL) {
        self.directory = directory
    }

    init(catalogNumber: Int, content: String) throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-old-catalog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: path)
        try queue.write { db in
            try db.execute(sql: RecordedCatalogs.sql(catalogNumber: catalogNumber))
            try insertVolume(db)
            try insertRootFolder(db)
            try db.execute(sql: content)
        }
        try queue.close()
    }

    /// Reads the catalog as it is, without upgrading it.
    func read<Value>(_ body: (Database) throws -> Value) throws -> Value {
        let queue = try DatabaseQueue(path: path)
        defer { try? queue.close() }
        return try queue.read(body)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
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

/// Checks that a catalog has the newest schema, and no damage.
private func expectNewestAndSound(_ db: Database) throws {
    #expect(try RecordedCatalogs.record(db) == RecordedCatalogs.sql(catalogNumber: CatalogDatabase.catalogNumber))
    #expect(try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty)
    #expect(try String.fetchAll(db, sql: "PRAGMA quick_check") == ["ok"])
    #expect(try Bool.fetchOne(db, sql: "PRAGMA foreign_keys") == true)
}

/// Releases 0.0.1 to 0.0.3 have catalog number 1.
@Test func aCatalogOfTheFirstReleasesKeepsEverything() throws {
    // The job was running when chidori crashed. It had finished Indexed, and
    // Again was indexed completely once before.
    let old = try OldCatalog(catalogNumber: 1, content: """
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
    defer { old.remove() }
    let changed = changedSinceRelease4.union(["subfolders_known"])
    let before = try old.read { try contents($0, without: changed) }

    let catalog = try CatalogDatabase(path: old.path)

    #expect(try catalog.read { try contents($0, without: changed) } == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.folders().filter(\.subfoldersKnown).map(\.displayName) == ["Indexed", "Stale", "Again"])
    #expect(try catalog.activeIndexJob()?.status == .running)
}

/// Release 0.0.4 has catalog number 2. Every column is used by some row. The
/// newest item was deleted, so only `sqlite_sequence` still knows its ID. The
/// many items in Large don't fit into a small page cache.
private let contentOfRelease4 = """
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name,
         index_state, last_checked_at, failure, is_missing, subfolders_known, is_chosen,
         shuffle_seed, color_label)
    VALUES
        (2, 1, 1, 'Trips', 'Library/Trips', 'library/trips', 'TRIPS', 'indexed', 5, NULL, 0, 1, 1, -7, 'red'),
        (3, 1, 2, 'Bad', 'Library/Trips/Bad', 'library/trips/bad', NULL, 'stale', 5, 'timedOut', 0, 1, 1, NULL, NULL),
        (4, 1, 1, 'Gone', 'Library/Gone', 'library/gone', NULL, 'stale', 5, NULL, 1, 1, 1, NULL, 'green'),
        (5, 1, 1, 'Next', 'Library/Next', 'library/next', NULL, 'indexing', NULL, NULL, 0, 0, 1, NULL, NULL),
        (6, 1, 1, 'Large', 'Library/Large', 'library/large', NULL, 'indexed', 5, NULL, 0, 1, 1, NULL, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, random_key, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 9, 100, 40, 30, 6, NULL, NULL, 10, 1, 2,
         zeroblob(32), 0, 0, 'red'),
        (2, 2, 'video', 'b.mov', 'b.mov', NULL, 9, 200, 40, 30, NULL, 5000, 'hvc1', 11, 1, 3,
         NULL, 0, 1, 'purple'),
        (3, 2, 'unsupported', 'c.raw', 'c.raw', NULL, 0, NULL, NULL, NULL, NULL, NULL, NULL, 12, 1, 4,
         NULL, 0, 0, NULL),
        (5, 2, 'photo', 'a.jpg', 'a.jpg', NULL, 3, 100, 40, 30, 1, NULL, NULL, 13, 1, 5,
         NULL, 1, 0, 'yellow'),
        (8, 4, 'photo', 'd.jpg', 'd.jpg', NULL, 9223372036854775807, NULL, NULL, NULL, NULL, NULL, NULL,
         14, 1, 6, NULL, 1, 0, 'blue');
    WITH RECURSIVE numbers(n) AS (SELECT 100 UNION ALL SELECT n + 1 FROM numbers WHERE n < 5000)
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, random_key, file_size, modified_at, date_added)
    SELECT n, 6, 'photo', n || '.jpg', n || '.jpg', n * 7919 % 5000, 1, 1, 1 FROM numbers;
    DELETE FROM media_items WHERE id = 5000;
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic)
    VALUES (1, 'everything', 'completed', 0), (2, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (2, 2), (2, 5);
    """

/// Checks that opening `old` upgrades it completely and keeps `before`.
private func expectUpgrade(of old: OldCatalog, keeping before: [String]) throws {
    let catalog = try CatalogDatabase(path: old.path)
    try catalog.read { (db: Database) throws in
        #expect(try contents(db, without: changedSinceRelease4) == before)
        try expectNewestAndSound(db)
    }
    #expect(try catalog.mediaItems(ids: [1, 2, 3, 5, 8]).map(\.colorLabel) == [.red, .purple, nil, .yellow, .blue])
    #expect(try catalog.activeIndexJob()?.status == .interrupted)
}

@Test func aCatalogOfRelease4KeepsEverythingButTheOldRandomOrder() throws {
    let old = try OldCatalog(catalogNumber: 2, content: contentOfRelease4)
    defer { old.remove() }
    let before = try old.read { try contents($0, without: changedSinceRelease4) }

    try expectUpgrade(of: old, keeping: before)
}

@Test func aCatalogWithNumber3KeepsEverything() throws {
    let old = try OldCatalog(catalogNumber: 2, content: contentOfRelease4)
    defer { old.remove() }
    let queue = try DatabaseQueue(path: old.path)
    try CatalogDatabase.migrator.migrate(queue, upTo: "v3_no_random_keys")
    try queue.close()
    #expect(try old.read(RecordedCatalogs.record) == RecordedCatalogs.sql(catalogNumber: 3))

    try expectUpgrade(of: old, keeping: old.read { try contents($0, without: changedSinceRelease4) })
}

/// The job covers a folder that doesn't exist. GRDB notices that at the end of
/// the upgrade, when the indexes and the column are already gone.
@Test func anErrorDuringTheUpgradeLeavesTheOldCatalogUsable() throws {
    let old = try OldCatalog(catalogNumber: 2, content: contentOfRelease4)
    defer { old.remove() }
    let before = try old.read { try contents($0) }
    var withoutForeignKeys = Configuration()
    withoutForeignKeys.foreignKeysEnabled = false
    func change(_ sql: String) throws {
        let queue = try DatabaseQueue(path: old.path, configuration: withoutForeignKeys)
        try queue.write { try $0.execute(sql: sql) }
        try queue.close()
    }
    try change("INSERT INTO index_job_folders (job_id, folder_id) VALUES (2, 99)")

    let error = #expect(throws: DatabaseError.self) { _ = try CatalogDatabase(path: old.path) }
    #expect(error?.resultCode == .SQLITE_CONSTRAINT)

    try change("DELETE FROM index_job_folders WHERE folder_id = 99")
    #expect(try old.read(RecordedCatalogs.record) == RecordedCatalogs.sql(catalogNumber: 2))
    #expect(try old.read { try contents($0) } == before)
    try expectUpgrade(of: old, keeping: old.read { try contents($0, without: changedSinceRelease4) })
}

/// Releases up to 0.0.9 have catalog number 4. There, items 11 to 16 show another
/// file than the photo that their label is for: a photo, a video, a file that can't be
/// read, an empty one, one that wasn't compared yet, and one that is missing itself.
private let contentOfRelease9 = """
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key,
         index_state, last_checked_at, is_missing, subfolders_known, is_chosen, color_label)
    VALUES
        (2, 1, 1, 'Trips', 'Library/Trips', 'library/trips', 'indexed', 5, 0, 1, 1, 'red'),
        (3, 1, 1, 'Gone', 'Library/Gone', 'library/gone', 'stale', 5, 1, 1, 1, 'green'),
        (4, 1, 1, 'Next', 'Library/Next', 'library/next', 'indexing', NULL, 0, 0, 1, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', '1.jpg', '1.jpg', '1.JPG', 100, 40, 30, 6, NULL, NULL, 10, 1, 2, zeroblob(32), 0, 0, 'red'),
        (2, 2, 'photo', '2.jpg', '2.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 10, 1, 2, NULL, 0, 1, NULL),
        (3, 2, 'video', '3.mov', '3.mov', NULL, 100, 40, 30, NULL, 5, 'hvc1', 10, 1, 2, NULL, 0, 1, 'blue'),
        (4, 2, 'photo', '1.jpg', '1.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 11, 1, 2, NULL, 1, 0, 'purple'),
        (5, 2, 'photo', '5.jpg', '5.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 10, 1, 2, NULL, 1, 1, NULL),
        (6, 3, 'photo', '6.jpg', '6.jpg', NULL, 100, 40, 30, 6, NULL, NULL, 10, 1, 2, NULL, 1, 0, 'yellow');
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label,
         replaced_size, replaced_hash, replaced_modified_at, replaced_capture_date)
    VALUES
        (11, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 200, 40, 30, 6, NULL, NULL, 20, 2000, 7,
         zeroblob(32), 0, 0, 'red', 10, randomblob(32), 1000, 100),
        (12, 2, 'video', 'b.mov', 'b.mov', NULL, 200, 40, 30, NULL, 5000, 'hvc1', 21, 2000, 7,
         NULL, 0, 0, 'green', 11, randomblob(32), 1000, 100),
        (13, 2, 'unsupported', 'c.jpg', 'c.jpg', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 22, 2000, 7,
         NULL, 0, 0, 'blue', 12, randomblob(32), 1000, 100),
        (14, 2, 'unsupported', 'd.jpg', 'd.jpg', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0, 2000, 7,
         NULL, 0, 0, 'purple', 13, randomblob(32), 1000, 100),
        (15, 2, 'photo', 'e.jpg', 'e.jpg', NULL, 200, 40, 30, 1, NULL, NULL, 24, 2000, 7,
         zeroblob(32), 0, 1, 'yellow', 14, randomblob(32), 1000, 100),
        (16, 3, 'photo', 'f.jpg', 'f.jpg', NULL, 200, 40, 30, 1, NULL, NULL, 25, 2000, 7,
         zeroblob(32), 1, 0, 'red', 15, randomblob(32), 1000, 100);
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic) VALUES (2, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (2, 2), (2, 4);
    """

@Test func aLabeledItemThatShowsAnotherPhotoBecomesTwo() throws {
    let old = try OldCatalog(catalogNumber: 4, content: contentOfRelease9)
    defer { old.remove() }
    let before = try old.read { try contents($0, without: rememberedPhoto.union(unusedSeed)) }
    let rows = try old.read { try Row.fetchAll($0, sql: "SELECT * FROM media_items WHERE id > 10 ORDER BY id") }

    let catalog = try CatalogDatabase(path: old.path)
    try catalog.read(expectNewestAndSound)

    // Only those six rows changed, and the highest ID of the table.
    let after = try catalog.read { try contents($0, without: rememberedPhoto.union(unusedSeed)) }
    #expect(Set(before).subtracting(after).count == 6 + 1)
    #expect(after.count == before.count + 5)

    // Each is the photo its label is for again, which isn't there anymore.
    let split = try catalog.read { try Row.fetchAll($0, sql: "SELECT * FROM media_items WHERE id > 10 ORDER BY id") }
    try #require(split.count == 11)
    for (row, item) in zip(rows, split) {
        for column in ["id", "folder_id", "kind", "display_name", "canonical_name", "date_added", "is_provisional", "color_label"] {
            #expect(item[column] as DatabaseValue == row[column] as DatabaseValue, "\(column) of \(item)")
        }
        #expect(item["is_missing"] == 1)
        #expect(item["file_size"] == (row["replaced_size"] as Int64))
        #expect(item["quick_hash"] as Data? == row["replaced_hash"] as Data?)
        #expect(item["modified_at"] == 1000)
        #expect(item["capture_date"] == (row["kind"] == "unsupported" ? nil : 100))
        for column in ["other_name", "width", "height", "orientation", "duration_ms", "codec"] {
            #expect(item[column] as DatabaseValue == .null, "\(column) of \(item)")
        }
    }
    // The file that is there now has an item of its own, without the label.
    for (row, item) in zip(rows.filter { $0["is_missing"] == 0 }, split.dropFirst(6)) {
        for column in row.columnNames where !rememberedPhoto.contains(column)
            && !["id", "is_provisional", "color_label"].contains(column) {
            #expect(item[column] as DatabaseValue == row[column] as DatabaseValue, "\(column) of \(item)")
        }
        #expect(item["color_label"] as DatabaseValue == .null)
        #expect(item["is_provisional"] == (row["file_size"] != 0))
    }

    // The app can read all of them.
    #expect(try [2, 3].flatMap { try catalog.mediaItems(inFolder: $0) }.count == 6 + 11)
    let provisional = try [2, 3].flatMap { try catalog.mediaItems(inFolder: $0) }.filter(\.isProvisional)
    #expect(provisional.count { !$0.isMissing } == 2 + 4)
    #expect(try catalog.activeIndexJob()?.status == .interrupted)
}

/// Release 0.0.10 has catalog number 5.
private let contentOfRelease10 = """
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name,
         index_state, last_checked_at, failure, is_missing, subfolders_known, is_chosen,
         shuffle_seed, color_label)
    VALUES
        (2, 1, 1, 'Trips', 'Library/Trips', 'library/trips', 'TRIPS', 'indexed', 5, NULL, 0, 1, 1, -7, 'red'),
        (3, 1, 1, 'Gone', 'Library/Gone', 'library/gone', NULL, 'stale', 5, NULL, 1, 1, 1, NULL, 'green'),
        (4, 1, 1, 'Next', 'Library/Next', 'library/next', NULL, 'indexing', NULL, NULL, 0, 0, 1, NULL, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 100, 40, 30, 6, NULL, NULL, 10, 1, 2, zeroblob(32), 0, 0, 'red'),
        (2, 2, 'video', 'b.mov', 'b.mov', NULL, 200, 40, 30, NULL, 5000, 'hvc1', 11, 1, 3, NULL, 0, 1, NULL),
        (3, 2, 'photo', 'a.jpg', 'a.jpg', NULL, 100, 40, 30, 1, NULL, NULL, 13, 1, 5, zeroblob(32), 1, 0, 'yellow'),
        (4, 3, 'unsupported', 'c.raw', 'c.raw', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 12, 1, 4, NULL, 1, 0, 'blue'),
        (9, 2, 'photo', 'z.jpg', 'z.jpg', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 1, 1, 1, NULL, 0, 0, NULL);
    DELETE FROM media_items WHERE id = 9;
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic)
    VALUES (1, 'everything', 'completed', 0), (2, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (2, 2), (2, 4);
    """

@Test func aCatalogOfRelease10KeepsEverythingAndCanHaveKeywords() throws {
    let old = try OldCatalog(catalogNumber: 5, content: contentOfRelease10)
    defer { old.remove() }
    let before = try old.read { try contents($0, without: unusedSeed) }

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 5)
    #expect(try catalog.read { try contents($0, without: unusedSeed) } == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.mediaItems(ids: [1, 2, 3, 4]).map(\.colorLabel) == [.red, nil, .yellow, .blue])
    #expect(try catalog.activeIndexJob()?.status == .interrupted)

    // A present and a missing photo from before the update.
    let shown = try catalog.mediaItems(ids: [2, 3])
    #expect(shown.allSatisfy { !$0.hasKeywords })
    let rome = KeywordPath(try KeywordName("Rome"))
    let change = try catalog.addKeywords([.new(rome, inside: nil)], to: shown)
    let new = try #require(change.newKeywords.first)
    #expect(change.photos.map(\.itemID) == [2, 3])
    #expect(try catalog.keywordCounts(ofItems: [1, 2, 3, 4]).onAll == [new.id: 2])
    try catalog.read(expectNewestAndSound)
}

/// Releases 0.1.0 to 0.1.2 have catalog number 6.
private let keywordsOfRelease0_1 = """
    INSERT INTO keywords (id, parent_id, name, canonical_name)
    VALUES (1, NULL, 'Italy', 'italy'), (2, 1, 'Rome', 'rome'), (4, NULL, 'Family', 'family'), (9, NULL, 'x', 'x');
    DELETE FROM keywords WHERE id = 9;
    INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 2), (2, 1), (2, 4), (3, 2);
    """

@Test func aCatalogOfRelease0_1KeepsEverythingAndCanHaveSmartCollections() throws {
    let old = try OldCatalog(catalogNumber: 6, content: contentOfRelease10 + keywordsOfRelease0_1)
    defer { old.remove() }
    func everything(_ db: Database) throws -> [String] {
        try contents(db, without: unusedSeed) + ["keywords", "media_item_keywords"].flatMap { table in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2").map { "\(table): \($0)" }
        }
    }
    let before = try old.read(everything)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 6)
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.keywordCounts(ofItems: [1, 2, 3, 4]).onAll == [1: 1, 2: 2, 4: 1])
    #expect(try catalog.activeIndexJob()?.status == .interrupted)

    #expect(try catalog.smartCollections().isEmpty)
    let rules = try RuleTree(.all([.keyword(1, includesNested: true), .folder(2, includesSubfolders: true)]))
    let italy = try catalog.createSmartCollection(named: CollectionName("Italy"), rules: rules)
    #expect(try catalog.smartCollection(id: italy.id).rules == rules)
    try catalog.read(expectNewestAndSound)
}

/// What migration 9 adds to smart collections. Keywords also have a column with that name.
private let addedToCollections: Set = ["folder_id", "canonical_name"]

/// Catalog number 7 has smart collections, and no index of new photos to match.
@Test func aCatalogWithNumber7KeepsEverythingAndFindsItsNewPhotos() throws {
    let old = try OldCatalog(catalogNumber: 6, content: contentOfRelease10 + keywordsOfRelease0_1)
    defer { old.remove() }
    let queue = try DatabaseQueue(path: old.path)
    try CatalogDatabase.migrator.migrate(queue, upTo: "v7_smart_collections")
    // The second collection uses the first one, which a trigger writes down. Item 2 is new
    // and has a fingerprint, item 5 has none, and item 6 is missing.
    try queue.write { db in
        try db.execute(sql: """
            INSERT INTO smart_collections (id, name, rules)
            VALUES (1, 'Red', '{"label": "red"}'), (2, 'Both', '{"collection": 1}');
            UPDATE media_items SET quick_hash = zeroblob(32) WHERE id = 2;
            INSERT INTO media_items
                (id, folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added,
                 quick_hash, is_missing, is_provisional)
            VALUES
                (5, 2, 'photo', '5.jpg', '5.jpg', 15, 1, 1, NULL, 0, 1),
                (6, 2, 'photo', '6.jpg', '6.jpg', 16, 1, 1, zeroblob(32), 1, 1);
            """)
    }
    try queue.close()
    #expect(try old.read(RecordedCatalogs.record) == RecordedCatalogs.sql(catalogNumber: 7))
    func everything(_ db: Database) throws -> [String] {
        let added = ["keywords", "media_item_keywords", "smart_collections", "smart_collection_uses"]
        return try contents(db) + added.flatMap { table in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2").map { row in
                "\(table): \(row.filter { !addedToCollections.contains($0.0) || table == "keywords" })"
            }
        }
    }
    let before = try old.read(everything)
    #expect(before.contains { $0.hasPrefix("smart_collection_uses") })

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 7)
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.nextFileSizeToMatch(after: 0) == 11)
    #expect(try catalog.nextFileSizeToMatch(after: 11) == nil)
    #expect(try catalog.itemsToMatch(fileSize: 11, after: nil, limit: 10).map(\.id) == [2])
}

/// Releases 0.1.6 to 0.1.8 have catalog number 8. There, collections could have equal names.
@Test func aCatalogOfRelease0_1_8KeepsEveryCollectionAndGivesEachANameOfItsOwn() throws {
    let old = try OldCatalog(catalogNumber: 8, content: """
        INSERT INTO smart_collections (id, name, rules) VALUES
            (1, 'Rome', '{"label": "red"}'),
            (2, 'rome', '{"not": {"collection": 1}}'),
            (4, 'Rome 2', '{"any": [{"collection": 2}, {"collection": 1}]}'),
            (5, 'ROME', '{"label": "red"}'),
            (6, 'CAFÉ', '{"collection": 4}'),
            (7, 'café', '{"rating": 3, "collection": 6}'),
            (8, 'Cafe', '{"noSuchRule": 1}'),
            (9, 'Rome ', '{"label": "blue"}'),
            (10, 'Rome ', '{"label": "blue"}'),
            (12, 'Last', '{"label": "red"}');
        -- A newer rule names an older collection, so the order of the IDs isn't that of the uses.
        UPDATE smart_collections SET rules = '{"collection":7}' WHERE id = 5;
        DELETE FROM smart_collections WHERE id = 12;
        """)
    defer { old.remove() }
    func everything(_ db: Database) throws -> [String] {
        try contents(db)
            + Row.fetchAll(db, sql: "SELECT id, rules FROM smart_collections ORDER BY id").map { "\($0)" }
            + Row.fetchAll(db, sql: "SELECT * FROM smart_collection_uses ORDER BY 1, 2").map { "\($0)" }
    }
    let before = try old.read(everything)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 8)
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
    // The oldest one keeps the name, and no other gets a name that one had before. A name that
    // chidori can't read stays, and is in nobody's way.
    let tree = try catalog.collectionTree()
    #expect(tree.folders.isEmpty)
    #expect(tree.collections.map(\.id) == [1, 2, 4, 5, 6, 7, 8, 9, 10])
    #expect(tree.collections.allSatisfy { $0.folderID == nil })
    #expect(tree.collections.map(\.name?.text) == ["Rome", "rome 3", "Rome 2", "ROME 4", "CAFÉ", "café 2", "Cafe", nil, nil])
    #expect(try catalog.read { db in
        try String.fetchAll(db, sql: "SELECT name FROM smart_collections WHERE id > 8")
    } == ["Rome ", "Rome "])

    // They are in the way of new ones from now on, and can go into a folder.
    let rome = CollectionReference(id: 1, name: try CollectionName("Rome"))
    #expect(throws: CatalogError.collectionNameTaken(by: .collection(rome))) {
        try catalog.createCollectionFolder(named: CollectionName("ROME"), inFolder: nil)
    }
    let trips = try catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil)
    try catalog.moveSmartCollection(1, toFolder: trips.id)
    #expect(try catalog.smartCollection(id: 2).rules.usedCollectionIDs == [1])
    #expect(try catalog.createSmartCollection(named: CollectionName("New"), rules: RuleTree(.noKeyword)).id == 13)
    try catalog.read(expectNewestAndSound)
}

/// Before catalog number 10, something could be present inside a missing folder.
@Test func everythingInsideAMissingFolderIsMissingAfterTheUpgrade() throws {
    let old = try OldCatalog(catalogNumber: 8, content: presentInsideMissingFolders)
    defer { old.remove() }
    func everythingElse(_ db: Database) throws -> [String] {
        try contents(db, without: ["is_missing", "other_name", "index_state", "subfolders_known"])
            + Row.fetchAll(db, sql: "SELECT * FROM keywords ORDER BY id").map { "\($0)" }
            + Row.fetchAll(db, sql: "SELECT * FROM media_item_keywords ORDER BY 1, 2").map { "\($0)" }
    }
    let before = try old.read(everythingElse)

    let catalog = try CatalogDatabase(path: old.path)

    // Labels, keywords, fingerprints, dates, failures and the job.
    #expect(try catalog.read(everythingElse) == before)
    try catalog.read(expectNewestAndSound)
    // `quote` writes NULL as text.
    #expect(try catalog.read { db in
        try String.fetchAll(db, sql: """
            SELECT concat_ws(' ', id, index_state, iif(is_missing, 'missing', 'present'),
                             iif(subfolders_known, 'known', 'unknown'), quote(other_name))
            FROM folders ORDER BY id
            """)
    } == [
        "1 notIndexed present unknown NULL",
        "2 indexing present known 'HERE'",
        "3 stale missing unknown NULL",
        "4 stale missing unknown NULL",
        "5 stale missing unknown NULL", // It has an item.
        "6 stale missing unknown NULL", // It was indexed completely once.
        "7 notIndexed missing unknown NULL",
        "8 notIndexed missing unknown NULL",
        "9 stale missing unknown NULL",
    ])
    #expect(try catalog.read { db in
        try String.fetchAll(db, sql: """
            SELECT concat_ws(' ', id, iif(is_missing, 'missing', 'present'), quote(other_name))
            FROM media_items ORDER BY id
            """)
    } == ["1 present 'A.jpg'", "2 missing NULL"] + (11...17).map { "\($0) missing NULL" })

    // The app can read all of it, and the job goes on with the folder that is there.
    #expect(try catalog.folders().count == 9)
    #expect(try catalog.mediaItems(ids: Array(11...17)).count == 7)
    #expect(try catalog.interruptActiveIndexJob()?.status == .interrupted)
    #expect(try catalog.startNextIndexJob()?.status == .running)
    #expect(try catalog.folders().filter { $0.indexState == .indexing }.map(\.id) == [2])
}

/// Releases 0.1.10 to 0.1.14 have catalog number 10. What migration 11 adds is empty, so no
/// missing item is new.
@Test func aCatalogOfRelease0_1_14KeepsEverything() throws {
    let old = try OldCatalog(catalogNumber: 6, content: contentOfRelease10 + keywordsOfRelease0_1)
    defer { old.remove() }
    let queue = try DatabaseQueue(path: old.path)
    try CatalogDatabase.migrator.migrate(queue, upTo: "v10_missing_folder_contents")
    try queue.write { try $0.execute(sql: "UPDATE volumes SET last_rescan_at = 7") }
    try queue.close()
    #expect(try old.read(RecordedCatalogs.record) == RecordedCatalogs.sql(catalogNumber: 10))
    func everything(_ db: Database) throws -> [String] {
        let keywords = try ["keywords", "media_item_keywords"].flatMap { table in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2").map { "\(table): \($0)" }
        }
        return try contents(db) + keywords
    }
    let before = try old.read(everything)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
    for column in addedForTwins {
        let table = column.hasPrefix("last_") ? "volumes" : "media_items"
        #expect(try catalog.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE \(column) IS NOT NULL")
        } == 0, "\(column)")
    }
    let items = try catalog.mediaItems(ids: [1, 2, 3, 4])
    #expect(items.map(\.colorLabel) == [.red, nil, .yellow, .blue])
    // The app can write to them.
    #expect(try catalog.setMediaItemColorLabels([items[1]], label: .green).items.first?.colorLabel == .green)
    try catalog.read(expectNewestAndSound)
}

/// Release 0.1.15 has catalog number 11. Item 3 went missing with that release, so it has a time.
/// Item 4 was missing before. The modification dates give another order than the IDs, the names
/// and the other dates.
private let contentOfRelease0_1_15 = """
    UPDATE volumes SET last_rescan_at = 7, last_full_rescan_at = 6;
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name,
         index_state, last_checked_at, failure, is_missing, subfolders_known, is_chosen, color_label)
    VALUES
        (2, 1, 1, 'Trips', 'Library/Trips', 'library/trips', 'TRIPS', 'indexed', 5, NULL, 0, 1, 1, 'red'),
        (3, 1, 1, 'Gone', 'Library/Gone', 'library/gone', NULL, 'stale', 5, NULL, 1, 0, 1, 'green'),
        (4, 1, 1, 'Next', 'Library/Next', 'library/next', NULL, 'indexing', NULL, NULL, 0, 0, 1, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label, missing_since)
    VALUES
        (1, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 100, 40, 30, 6, NULL, NULL, 10, 20, 2,
         zeroblob(32), 0, 0, 'red', NULL),
        (2, 2, 'video', 'b.mov', 'b.mov', NULL, 200, 40, 30, NULL, 5000, 'hvc1', 11, 40, 3,
         NULL, 0, 1, NULL, NULL),
        (3, 2, 'photo', 'a.jpg', 'a.jpg', NULL, 100, 40, 30, 1, NULL, NULL, 13, 30, 5,
         zeroblob(32), 1, 0, 'yellow', 8),
        (4, 3, 'unsupported', 'c.raw', 'c.raw', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 12, 50, 4,
         NULL, 1, 0, 'blue', NULL);
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic)
    VALUES (1, 'everything', 'completed', 0), (2, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (2, 2), (2, 4);
    INSERT INTO collection_folders (id, name, canonical_name) VALUES (1, 'Trips', 'trips');
    INSERT INTO smart_collections (id, name, canonical_name, folder_id, rules)
    VALUES (1, 'Red', 'red', 1, '{"label": "red"}'), (2, 'Both', 'both', NULL, '{"collection": 1}');
    """

/// Every column of every table, also those that `contents` leaves out. Only the ratings and the times of
/// folders aren't there.
private func everything(_ db: Database) throws -> [String] {
    let tables = try String.fetchAll(db, sql: """
        SELECT name FROM sqlite_master WHERE type = 'table' AND name <> 'grdb_migrations' ORDER BY name
        """)
    return try tables.flatMap { table in
        try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2").map { row in
            "\(table): \(row.filter { !addedForRatings.union(addedForFolderTimes).contains($0.0) })"
        }
    }
}

@Test func aCatalogOfRelease0_1_15KeepsEverythingAndSortsByDateModified() throws {
    let old = try OldCatalog(catalogNumber: 11, content: contentOfRelease0_1_15 + keywordsOfRelease0_1)
    defer { old.remove() }
    let before = try old.read(everything)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 11)
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.mediaItems(ids: [1, 2, 3, 4]).map(\.colorLabel) == [.red, nil, .yellow, .blue])
    #expect(try catalog.activeIndexJob()?.status == .interrupted)
    #expect(try catalog.mediaItemIDs(inFolder: 2, sortedBy: .dateModified) == [2, 3, 1])
}

/// Release 0.1.16 has catalog number 11 too. Migration 13 adds a column to the photos and makes an
/// index again, and everything else stays.
@Test func aCatalogOfRelease0_1_16KeepsEverythingAndHasNoRatings() throws {
    let old = try OldCatalog(catalogNumber: 11, content: contentOfRelease0_1_15 + keywordsOfRelease0_1)
    defer { old.remove() }
    let before = try old.read(everything)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
    let items = try catalog.mediaItems(ids: [1, 2, 3, 4])
    #expect(items.map(\.rating) == [.unrated, .unrated, .unrated, .unrated])
    #expect(items.map(\.colorLabel) == [.red, nil, .yellow, .blue])
    // The app can write to them, also to missing ones.
    _ = try catalog.setMediaItemRatings([items[1], items[2]], rating: .rejected)
    #expect(try catalog.mediaItems(ids: [1, 2, 3, 4]).map(\.rating) == [.unrated, .rejected, .rejected, .unrated])
    #expect(try catalog.read(everything) == before)
    try catalog.read(expectNewestAndSound)
}

/// Releases 0.1.17 to 0.1.20 have catalog number 13. What migration 14 adds is empty, so all labels
/// are called by their color.
@Test func aCatalogOfRelease0_1_20KeepsEverythingAndCanHaveLabelNames() throws {
    let old = try OldCatalog(catalogNumber: 13, content: contentOfRelease0_1_15 + keywordsOfRelease0_1 + """
        UPDATE media_items SET rating = 4 WHERE id = 1;
        UPDATE media_items SET rating = -1 WHERE id = 3;
        """)
    defer { old.remove() }
    /// Every column of every table, with the ratings that `everything` leaves out.
    func allTables(_ db: Database) throws -> [String] {
        try everything(db)
            + Row.fetchAll(db, sql: "SELECT id, rating FROM media_items ORDER BY id").map { "\($0)" }
    }
    let before = try old.read(allTables)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 13)
    #expect(try catalog.read(allTables) == before)
    try catalog.read(expectNewestAndSound)
    let items = try catalog.mediaItems(ids: [1, 2, 3, 4])
    #expect(items.map(\.colorLabel) == [.red, nil, .yellow, .blue])
    #expect(items.map(\.rating) == [.stars(.four), .unrated, .rejected, .unrated])
    #expect(try catalog.activeIndexJob()?.status == .interrupted)
    #expect(try catalog.labelNames() == LabelNames())

    let named = try catalog.setLabelName(LabelName("To print"), for: .blue)
    #expect(named[.blue]?.text == "To print")
    #expect(try catalog.labelNames() == named)
    #expect(try catalog.mediaItems(ids: [1, 2, 3, 4]) == items)
    try catalog.read(expectNewestAndSound)
}

/// Release 0.2.0 has catalog number 14. What migration 15 adds is empty, so the next check lists every
/// folder. Migration 16 refuses to delete or replace a labeled photo from then on.
@Test func aCatalogOfRelease0_2_0KeepsEverythingAndListsAllFoldersOnceMore() throws {
    let old = try OldCatalog(catalogNumber: 14, content: contentOfRelease0_1_15 + keywordsOfRelease0_1 + """
        UPDATE media_items SET rating = 4 WHERE id = 1;
        INSERT INTO label_names (label, name, canonical_name) VALUES ('blue', 'To print', 'to print');
        """)
    defer { old.remove() }
    func allTables(_ db: Database) throws -> [String] {
        try everything(db)
            + Row.fetchAll(db, sql: "SELECT id, rating FROM media_items ORDER BY id").map { "\($0)" }
    }
    let before = try old.read(allTables)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 14)
    #expect(try catalog.read(allTables) == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.folders().allSatisfy { $0.listedModifiedAt == nil })
    #expect(try catalog.lastScheduledRescanAt(volumeID: 1) == 7)
    #expect(try catalog.lastCompleteRescanAt(volumeID: 1) == 6)

    for deletion in [
        "DELETE FROM media_items WHERE id = 1",
        """
        INSERT OR REPLACE INTO media_items
            (id, folder_id, kind, display_name, canonical_name, file_size, modified_at, date_added)
        VALUES (1, 2, 'photo', 'new.jpg', 'new.jpg', 1, 1, 1)
        """,
    ] {
        let error = #expect(throws: DatabaseError.self, "\(deletion)") {
            try catalog.write { db in
                // Keywords prevent it too, so they go first.
                try db.execute(sql: "DELETE FROM media_item_keywords")
                try db.execute(sql: deletion)
            }
        }
        #expect(error?.message == "a photo with a label, rating or keywords cannot be deleted", "\(deletion)")
    }
    #expect(try catalog.read(allTables) == before)

    // The app can write to it.
    _ = try catalog.recordFolderCheck(folderID: 2, checkedAt: 8, listedModifiedAt: 3)
    #expect(try catalog.folders().map(\.listedModifiedAt) == [nil, 3, nil, nil])
    try catalog.read(expectNewestAndSound)
}

/// Migration 16 adds only triggers. They don't mind the labels that are there already, and refuse to
/// delete them from then on.
@Test func aCatalogWithNumber15KeepsEverythingAndThenRefusesToDeleteLabels() throws {
    let old = try OldCatalog(catalogNumber: 15, content: contentOfRelease0_1_15 + keywordsOfRelease0_1 + """
        UPDATE media_items SET rating = 4 WHERE id = 1;
        UPDATE media_items SET rating = -1 WHERE id = 2;
        UPDATE folders SET listed_modified_at = 3 WHERE id = 2;
        INSERT INTO label_names (label, name, canonical_name) VALUES ('blue', 'To print', 'to print');
        """)
    defer { old.remove() }
    /// Every column of every table.
    func allTables(_ db: Database) throws -> [String] {
        try everything(db)
            + Row.fetchAll(db, sql: "SELECT id, rating FROM media_items ORDER BY id").map { "\($0)" }
            + Row.fetchAll(db, sql: "SELECT id, listed_modified_at FROM folders ORDER BY id").map { "\($0)" }
    }
    let before = try old.read(allTables)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 15)
    #expect(try catalog.read(allTables) == before)
    try catalog.read(expectNewestAndSound)
    #expect(try catalog.activeIndexJob()?.status == .interrupted)

    // Items 3 and 4 and folder 3 are missing.
    for (table, ids, refusal) in [
        ("media_items", 1...4, "a photo with a label, rating or keywords cannot be deleted"),
        ("folders", 2...3, "a folder with a color label cannot be deleted"),
    ] {
        for id in ids {
            let error = #expect(throws: DatabaseError.self, "\(table) \(id)") {
                try catalog.write { db in
                    // Keywords and what is in a folder prevent it too, so they go first.
                    try db.execute(sql: """
                        DELETE FROM media_item_keywords;
                        DELETE FROM index_job_folders;
                        UPDATE media_items SET folder_id = 1;
                        DELETE FROM \(table) WHERE id = \(id);
                        """)
                }
            }
            #expect(error?.message == refusal, "\(table) \(id)")
        }
    }
    #expect(try catalog.read(allTables) == before)
    // The app can write to it.
    let items = try catalog.mediaItems(ids: [1, 2, 3, 4])
    #expect(try catalog.setMediaItemColorLabels(items, label: .green).items.map(\.colorLabel) == [.green, .green, .green, .green])
    try catalog.read(expectNewestAndSound)
}

/// Release 0.2.40 has catalog number 16. Migration 17 adds only triggers. They don't mind rows that
/// already look present inside a missing folder, and what doesn't say where something is, such as a
/// label, can still be saved on them.
@Test func aCatalogWithNumber16KeepsEverythingAlsoWhatLooksPresentInAMissingFolder() throws {
    let old = try OldCatalog(catalogNumber: 16, content: presentInsideMissingFolders)
    defer { old.remove() }
    func allTables(_ db: Database) throws -> [String] {
        try ["volumes", "folders", "media_items", "keywords", "media_item_keywords", "index_jobs",
             "index_job_folders", "sqlite_sequence"].flatMap { table in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table) ORDER BY 1, 2").map { "\(table): \($0)" }
        }
    }
    let before = try old.read(allTables)

    let catalog = try CatalogDatabase(path: old.path)
    #expect(CatalogDatabase.catalogNumber > 16)
    #expect(try catalog.read(allTables) == before)
    try catalog.read(expectNewestAndSound)

    // Folder 4 and items 12 and 14 look present in the missing folder 3. Naming where they are
    // without changing it is no new mistake either.
    try catalog.write { db in
        try db.execute(sql: """
            UPDATE media_items SET color_label = 'red', rating = 2, is_provisional = 1 WHERE id = 14;
            UPDATE media_items SET is_missing = 0, folder_id = folder_id WHERE id = 12;
            UPDATE folders SET color_label = 'red', is_missing = 0, parent_id = parent_id WHERE id = 4;
            INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (14, 2) ON CONFLICT DO NOTHING;
            """)
    }
    let items = try catalog.mediaItems(ids: [11, 12, 14])
    #expect(try catalog.setMediaItemColorLabels(items, label: .blue).items.count == 3)

    // Marking the folder missing once more also repairs what the walk reaches.
    #expect(try catalog.markFolderMissing(folderID: 3))
    #expect(try catalog.mediaItems(ids: [11, 12, 14]).map(\.isMissing) == [true, true, true])
}

/// Copies the catalog's files right before every commit, as a crash at that
/// moment would leave them.
private final class CrashCopies: TransactionObserver {
    let source: URL
    private(set) var copies: [URL] = []

    init(of source: URL) {
        self.source = source
    }

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }
    func databaseDidChange(with event: DatabaseEvent) {}
    func databaseWillCommit() throws {
        let copy = source.appendingPathExtension("crash-\(copies.count)")
        try FileManager.default.copyItem(at: source, to: copy)
        copies.append(copy)
    }
    func databaseDidCommit(_ db: Database) {}
    func databaseDidRollback(_ db: Database) {}
}

@Test func aCrashDuringTheUpgradeLeavesTheOldCatalogUsable() throws {
    let old = try OldCatalog(catalogNumber: 2, content: contentOfRelease4)
    defer { old.remove() }
    let before = try old.read { try contents($0, without: changedSinceRelease4) }
    // Like the app, with a write-ahead log. A tiny page cache makes SQLite write
    // changed pages to it before the commit.
    let pool = try DatabasePool(path: old.path)
    try pool.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA cache_size = 1; PRAGMA cache_spill = 1")
    }
    let crash = CrashCopies(of: old.directory)
    pool.add(transactionObserver: crash)
    defer { crash.copies.forEach { try? FileManager.default.removeItem(at: $0) } }

    try CatalogDatabase.migrator.migrate(pool)
    try pool.close()

    // Each migration is a transaction of its own, so a crash before the commit
    // of number 4 leaves a complete catalog 3.
    #expect(crash.copies.count == 15)
    for (directory, catalogNumber) in zip(crash.copies, [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]) {
        let copy = OldCatalog(directory: directory)
        // The log already has most of the change, which was never committed.
        let log = try Data(contentsOf: directory.appendingPathComponent("catalog.sqlite-wal"))
        #expect(log.count > 100_000)
        #expect(try copy.read(RecordedCatalogs.record) == RecordedCatalogs.sql(catalogNumber: catalogNumber))
        #expect(try copy.read { try contents($0, without: changedSinceRelease4) } == before)
        try expectUpgrade(of: copy, keeping: before)
    }
}

/// The window says so while chidori opens.
@Test func onlyACatalogOfAnOlderVersionIsUpgraded() throws {
    let old = try OldCatalog(catalogNumber: CatalogDatabase.catalogNumber - 1, content: "")
    defer { old.remove() }
    /// Whether the upgrade was still to be done each time it was announced.
    func announced(whenOpening path: String) throws -> [Bool] {
        var isToBeDone: [Bool] = []
        _ = try CatalogDatabase(path: path) {
            isToBeDone.append((try? old.read(CatalogDatabase.migrator.hasCompletedMigrations)) == false)
        }
        return isToBeDone
    }
    #expect(try announced(whenOpening: old.path) == [true])
    #expect(try announced(whenOpening: old.path) == [], "it is up to date now")
    #expect(try announced(whenOpening: old.directory.appendingPathComponent("new.sqlite").path) == [])
}

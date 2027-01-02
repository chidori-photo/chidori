// Covers features/catalog/catalog-schema.feature.
import Foundation
import GRDB
import Testing
@testable import ChidoriPersistence

// The migrations that write rows: what a released one writes must stay the same, also what the
// Swift code that it calls decides. The recorded schema can't show that.
//
// For each, a catalog of the number before it gets the content below, is upgraded up to that
// migration only, and every row is compared with `RecordedCatalogs/catalog-v<number>-rows.txt`.
// A new migration that writes rows gets content and a file of its own. Once a release has it,
// neither changes again. So nothing here is random, depends on the time, or is shared with
// other tests.
//
// Each content has rows in every table that its catalog has, so that a statement added to one of
// these migrations is noticed too.

/// Catalog 1. Only a folder that was checked and isn't missing gets its subfolders known. The
/// others keep what they had, also the ones that already had them.
private let beforeKnownSubfolders = """
    INSERT INTO volumes (id, identity_key, kind, last_rescan_at) VALUES (1, 'nas.local/photos', 'network', 7);
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name, index_state,
         last_checked_at, failure, is_missing, subfolders_known, is_chosen, shuffle_seed, color_label)
    VALUES
        (1, 1, NULL, 'Library', 'Library', 'library', NULL, 'notIndexed', NULL, NULL, 0, 0, 0, NULL, NULL),
        (2, 1, 1, 'Checked', 'Library/Checked', 'library/checked', 'CHECKED', 'indexed', 5, NULL, 0, 0, 1, -7, 'red'),
        (3, 1, 2, 'Epoch', 'Library/Checked/Epoch', 'library/checked/epoch', NULL, 'stale', 0, 'timedOut', 0, 0, 1,
         8, NULL),
        (4, 1, 1, 'New', 'Library/New', 'library/new', NULL, 'notIndexed', NULL, NULL, 0, 0, 0, NULL, 'blue'),
        (5, 1, 1, 'Gone', 'Library/Gone', 'library/gone', NULL, 'stale', 5, NULL, 1, 0, 1, NULL, 'green'),
        (6, 1, 1, 'Lost', 'Library/Lost', 'library/lost', NULL, 'notIndexed', NULL, NULL, 1, 0, 0, NULL, NULL),
        (7, 1, 1, 'Known', 'Library/Known', 'library/known', NULL, 'indexing', NULL, NULL, 0, 1, 1, NULL, NULL),
        (8, 1, 1, 'Was', 'Library/Was', 'library/was', NULL, 'stale', 5, NULL, 1, 1, 1, NULL, NULL),
        (9, 1, 1, 'NotChosen', 'Library/NotChosen', 'library/notchosen', NULL, 'stale', 6, NULL, 0, 0, 0, NULL, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, random_key, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 9, 100, 40, 30, 6, NULL, NULL, 10, 20, 30,
         CAST(printf('%032d', 1) AS BLOB), 0, 0, 'red'),
        (2, 5, 'video', 'b.mov', 'b.mov', NULL, 8, 200, 41, 31, NULL, 5000, 'hvc1', 11, 21, 31, NULL, 1, 1, 'purple');
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic) VALUES (1, 'folders', 'running', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (1, 2), (1, 7);
    """

/// Catalog 4. A labeled item that shows another file than the photo its label is for becomes two:
/// a photo, a video, a file that can't be read, an empty one, one that wasn't compared yet, and one
/// that is missing itself. What remembers a photo without a label (17), and what doesn't remember
/// one (1 to 3), stays one item. The newest ID, 30, isn't used anymore.
private let beforeOnePhotoPerItem = """
    INSERT INTO volumes (id, identity_key, kind, last_rescan_at) VALUES (1, 'nas.local/photos', 'network', 7);
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name, index_state,
         last_checked_at, failure, is_missing, subfolders_known, is_chosen, shuffle_seed, color_label)
    VALUES
        (1, 1, NULL, 'Library', 'Library', 'library', NULL, 'notIndexed', NULL, NULL, 0, 0, 0, NULL, NULL),
        (2, 1, 1, 'Trips', 'Library/Trips', 'library/trips', 'TRIPS', 'indexed', 5, NULL, 0, 1, 1, -7, 'red'),
        (3, 1, 1, 'Gone', 'Library/Gone', 'library/gone', NULL, 'stale', 5, 'timedOut', 1, 1, 1, NULL, 'green');
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', '1.jpg', '1.jpg', '1.JPG', 100, 40, 30, 6, NULL, NULL, 10, 20, 30,
         CAST(printf('%032d', 1) AS BLOB), 0, 0, 'red'),
        (2, 2, 'photo', '2.jpg', '2.jpg', NULL, 101, 41, 31, 1, NULL, NULL, 11, 21, 31, NULL, 0, 1, NULL),
        (3, 2, 'video', '3.mov', '3.mov', NULL, 102, 42, 32, NULL, 5, 'hvc1', 12, 22, 32, NULL, 0, 1, 'blue');
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label,
         replaced_size, replaced_hash, replaced_modified_at, replaced_capture_date)
    VALUES
        (11, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 211, 51, 61, 6, NULL, NULL, 111, 2011, 3011,
         CAST(printf('%032d', 11) AS BLOB), 0, 0, 'red', 411, CAST(printf('%032d', 411) AS BLOB), 1011, 511),
        (12, 2, 'video', 'b.mov', 'b.mov', 'B.mov', 212, 52, 62, NULL, 5012, 'hvc1', 112, 2012, 3012,
         CAST(printf('%032d', 12) AS BLOB), 0, 0, 'green', 412, CAST(printf('%032d', 412) AS BLOB), 1012, 512),
        (13, 2, 'unsupported', 'c.jpg', 'c.jpg', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 113, 2013, 3013,
         NULL, 0, 0, 'blue', 413, CAST(printf('%032d', 413) AS BLOB), 1013, 513),
        (14, 2, 'unsupported', 'd.jpg', 'd.jpg', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0, 2014, 3014,
         NULL, 0, 0, 'purple', 414, CAST(printf('%032d', 414) AS BLOB), 1014, 514),
        (15, 2, 'photo', 'e.jpg', 'e.jpg', NULL, 215, 55, 65, 8, NULL, NULL, 115, 2015, 3015,
         CAST(printf('%032d', 15) AS BLOB), 0, 1, 'yellow', 415, CAST(printf('%032d', 415) AS BLOB), 1015, 515),
        (16, 3, 'photo', 'f.jpg', 'f.jpg', 'F.jpg', 216, 56, 66, 2, NULL, NULL, 116, 2016, 3016,
         CAST(printf('%032d', 16) AS BLOB), 1, 0, 'red', 416, CAST(printf('%032d', 416) AS BLOB), 1016, 516),
        (17, 2, 'photo', 'g.jpg', 'g.jpg', 'G.jpg', 217, 57, 67, 3, NULL, NULL, 117, 2017, 3017,
         CAST(printf('%032d', 17) AS BLOB), 0, 0, NULL, 417, CAST(printf('%032d', 417) AS BLOB), 1017, 517),
        (30, 2, 'photo', 'z.jpg', 'z.jpg', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 1, 1, 1,
         NULL, 0, 0, NULL, NULL, NULL, NULL, NULL);
    DELETE FROM media_items WHERE id = 30;
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic) VALUES (2, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (2, 2), (2, 3);
    """

/// Catalog 8, where collections could have equal names. The names differ in case, in accents, in
/// spaces and in what can't be seen, some have a number already, and some aren't as chidori writes
/// names, so it can't read them.
private let beforeCollectionFolders = """
    INSERT INTO volumes (id, identity_key, kind, last_rescan_at) VALUES (1, 'nas.local/photos', 'network', 7);
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name, index_state,
         last_checked_at, failure, is_missing, subfolders_known, is_chosen, color_label)
    VALUES
        (1, 1, NULL, 'Library', 'Library', 'library', NULL, 'notIndexed', NULL, NULL, 0, 0, 0, NULL),
        (2, 1, 1, 'Trips', 'Library/Trips', 'library/trips', 'TRIPS', 'indexed', 5, NULL, 0, 1, 1, 'red');
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'A.jpg', 'a.jpg', 'a.JPG', 100, 40, 30, 6, NULL, NULL, 10, 20, 30,
         CAST(printf('%032d', 1) AS BLOB), 0, 0, 'red');
    INSERT INTO keywords (id, parent_id, name, canonical_name) VALUES (1, NULL, 'Italy', 'italy'), (2, 1, 'Rome', 'rome');
    INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 2);
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic) VALUES (1, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (1, 2);
    INSERT INTO smart_collections (id, name, rules) VALUES
        (1, 'Rome', '{"label": "red"}'),
        (2, 'rome', '{"not": {"collection": 1}}'),
        (4, 'Rome 2', '{"any": [{"collection": 2}, {"collection": 1}]}'),
        (5, 'ROME', '{"label": "red"}'),
        (6, 'CAFÉ', '{"collection": 4}'),
        (7, 'café', '{"rating": 3, "collection": 6}'),
        (8, 'Cafe', '{"noSuchRule": 1}'),
        -- A space at the end, two spaces, and an accent of its own after the letter.
        (9, 'Rome ', '{"label": "blue"}'),
        (10, 'Rome  2', '{"label": "blue"}'),
        (11, 'Cafe' || char(769), '{"label": "blue"}'),
        -- Not UTF-8, and nothing but an invisible space.
        (12, CAST(X'526F6D65FF' AS TEXT), '{"label": "blue"}'),
        (13, char(8203), '{"label": "blue"}'),
        -- A name with a number that is taken itself.
        (14, 'Rome 2', '{"label": "green"}'),
        (15, 'New York', '{"label": "red"}'),
        (16, 'NewYork', '{"label": "red"}'),
        (17, 'new york', '{"label": "red"}'),
        -- The same heart in color and in black.
        (18, char(10084), '{"label": "red"}'),
        (19, char(10084, 65039), '{"label": "red"}'),
        -- A joiner between the letter and its accent. Without it, this is "Café".
        (20, 'Cafe' || char(8205, 769), '{"label": "red"}'),
        -- The flag of England, which ends in invisible tags, and the black flag without them.
        (21, char(127988, 917607, 917602, 917605, 917614, 917607, 917631), '{"label": "red"}'),
        (22, char(127988), '{"label": "red"}'),
        -- A control character, a tab, a non-joiner, and nothing but a joiner.
        (23, 'Par' || char(7) || 'is', '{"label": "red"}'),
        (24, 'Las' || char(9) || 'Vegas', '{"label": "red"}'),
        (25, 'Ber' || char(8204) || 'lin', '{"label": "red"}'),
        (26, char(8205), '{"label": "red"}'),
        -- Not the newest ID anymore.
        (30, 'Last', '{"label": "red"}');
    DELETE FROM smart_collections WHERE id = 30;
    """

/// Catalog 9, which could hold something present inside a missing folder. Folder 3 is missing, and
/// the folders below it look present in every state. What was missing already, and what is outside,
/// stays as it is.
private let beforeMissingFolderContents = """
    INSERT INTO volumes (id, identity_key, kind, last_rescan_at) VALUES (1, 'nas.local/photos', 'network', 7);
    INSERT INTO folders
        (id, volume_id, parent_id, display_name, display_path, canonical_key, other_name, index_state,
         last_checked_at, failure, is_missing, subfolders_known, is_chosen, color_label)
    VALUES
        (1, 1, NULL, 'Library', 'Library', 'library', NULL, 'notIndexed', NULL, NULL, 0, 0, 0, NULL),
        (2, 1, 1, 'Here', 'Library/Here', 'library/here', 'HERE', 'indexed', 5, NULL, 0, 1, 1, 'red'),
        (3, 1, 1, 'Gone', 'Library/Gone', 'library/gone', 'GONE', 'stale', 5, NULL, 1, 1, 1, 'green'),
        (4, 1, 3, 'Indexed', 'Library/Gone/Indexed', 'library/gone/indexed', 'INDEXED', 'indexed', 5, NULL, 0, 1, 1,
         'blue'),
        (5, 1, 3, 'HasItem', 'Library/Gone/HasItem', 'library/gone/hasitem', NULL, 'indexing', NULL, NULL, 0, 1, 1, NULL),
        (6, 1, 3, 'Was', 'Library/Gone/Was', 'library/gone/was', NULL, 'indexing', 5, NULL, 0, 1, 1, NULL),
        (7, 1, 3, 'First', 'Library/Gone/First', 'library/gone/first', NULL, 'indexing', NULL, NULL, 0, 1, 1, NULL),
        (8, 1, 4, 'New', 'Library/Gone/Indexed/New', 'library/gone/indexed/new', NULL, 'notIndexed', NULL,
         'permissionDenied', 0, 1, 0, NULL),
        (9, 1, 8, 'Stale', 'Library/Gone/Indexed/New/Stale', 'library/gone/indexed/new/stale', 'STALE', 'stale', 6,
         'unreadable', 0, 1, 1, 'yellow'),
        (10, 1, 3, 'Already', 'Library/Gone/Already', 'library/gone/already', 'ALREADY', 'stale', 5, NULL, 1, 1, 1, NULL),
        (11, 1, 3, 'HadItem', 'Library/Gone/HadItem', 'library/gone/haditem', NULL, 'indexing', NULL, NULL, 0, 0, 1, NULL),
        (12, 1, 2, 'Below', 'Library/Here/Below', 'library/here/below', 'BELOW', 'indexing', NULL, NULL, 0, 1, 1, NULL);
    INSERT INTO media_items
        (id, folder_id, kind, display_name, canonical_name, other_name, capture_date,
         width, height, orientation, duration_ms, codec, file_size, modified_at, date_added,
         quick_hash, is_missing, is_provisional, color_label)
    VALUES
        (1, 2, 'photo', 'a.jpg', 'a.jpg', 'A.jpg', 100, 40, 30, 6, NULL, NULL, 10, 20, 30,
         CAST(printf('%032d', 1) AS BLOB), 0, 0, 'red'),
        (2, 2, 'photo', 'b.jpg', 'b.jpg', 'B.jpg', 101, 41, 31, 1, NULL, NULL, 11, 21, 31, NULL, 1, 0, 'blue'),
        (3, 3, 'photo', 'c.jpg', 'c.jpg', 'C.jpg', 102, 42, 32, 2, NULL, NULL, 12, 22, 32, NULL, 1, 0, 'yellow'),
        (4, 3, 'video', 'd.mov', 'd.mov', 'D.mov', 103, 43, 33, NULL, 5000, 'hvc1', 13, 23, 33, NULL, 0, 1, 'green'),
        (5, 4, 'photo', 'e.jpg', 'e.jpg', 'E.jpg', 104, 44, 34, 3, NULL, NULL, 14, 24, 34,
         CAST(printf('%032d', 5) AS BLOB), 0, 0, 'purple'),
        (6, 5, 'unsupported', 'f.raw', 'f.raw', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 15, 25, 35, NULL, 0, 0, NULL),
        (7, 9, 'photo', 'g.jpg', 'g.jpg', NULL, 106, 46, 36, 4, NULL, NULL, 16, 26, 36, NULL, 0, 0, NULL),
        (8, 11, 'photo', 'h.jpg', 'h.jpg', 'H.jpg', 107, 47, 37, 5, NULL, NULL, 17, 27, 37, NULL, 1, 0, NULL),
        (9, 12, 'photo', 'i.jpg', 'i.jpg', 'I.jpg', 108, 48, 38, 7, NULL, NULL, 18, 28, 38, NULL, 0, 1, NULL);
    INSERT INTO keywords (id, parent_id, name, canonical_name) VALUES (1, NULL, 'Italy', 'italy'), (2, 1, 'Rome', 'rome');
    INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1, 1), (4, 2);
    INSERT INTO index_jobs (id, scope_kind, status, is_automatic) VALUES (1, 'folders', 'interrupted', 1);
    INSERT INTO index_job_folders (job_id, folder_id) VALUES (1, 2), (1, 5), (1, 7);
    INSERT INTO collection_folders (id, parent_id, name, canonical_name) VALUES (1, NULL, 'Trips', 'trips');
    INSERT INTO smart_collections (id, name, canonical_name, folder_id, rules)
    VALUES (1, 'Red', 'red', 1, '{"label": "red"}'), (2, 'Both', 'both', NULL, '{"collection": 1}');
    """

/// What the catalog before each migration that writes rows holds.
private let contentBefore = [
    "v2_known_subfolders": beforeKnownSubfolders,
    "v5_one_photo_per_item": beforeOnePhotoPerItem,
    "v9_collection_folders": beforeCollectionFolders,
    "v10_missing_folder_contents": beforeMissingFolderContents,
]

/// The migrations that only change tables, indexes or triggers, which the recorded schema shows.
private let writeNoRows: Set<String> = [
    "v1_chosen_folders",
    "v3_no_random_keys",
    "v4_move_matching",
    "v6_keywords",
    "v7_smart_collections",
    "v8_items_to_match",
    "v11_twins",
    "v12_sort_by_date_modified",
    "v13_ratings",
    "v14_label_names",
    "v15_folder_times",
    "v16_keep_labels",
    "v17_keep_keywords_and_missing_folders",
]

/// Otherwise nobody would notice that a new migration writes rows and has no content here.
@Test func eachMigrationHasContentOrWritesNoRows() {
    let all = Set(CatalogDatabase.migrator.migrations)
    let sorted = writeNoRows.union(contentBefore.keys)
    #expect(all.subtracting(sorted).isEmpty, "Add it to contentBefore if it writes rows, or else to writeNoRows")
    #expect(sorted.subtracting(all).isEmpty, "No migration has this name")
    #expect(writeNoRows.isDisjoint(with: contentBefore.keys))
}

@Test(arguments: contentBefore.keys.sorted())
func aMigrationWritesTheRecordedRows(migration: String) throws {
    let migrator = CatalogDatabase.migrator
    let catalogNumber = try #require(migrator.migrations.firstIndex(of: migration)) + 1
    let content = try #require(contentBefore[migration])
    let queue = try DatabaseQueue()
    try queue.write { db in
        try db.execute(sql: RecordedCatalogs.sql(catalogNumber: catalogNumber - 1))
        try db.execute(sql: content)
    }
    // Not further, or each new migration would change the recorded rows.
    try migrator.migrate(queue, upTo: migration)

    let made = try queue.read(RecordedCatalogs.rows)

    let recorded = (try? RecordedCatalogs.rows(catalogNumber: catalogNumber)) ?? ""
    guard made != recorded else { return }
    let copy = FileManager.default.temporaryDirectory
        .appendingPathComponent("catalog-v\(catalogNumber)-rows.txt")
    try made.write(to: copy, atomically: true, encoding: .utf8)
    let madeRows = made.split(separator: "\n")
    let recordedRows = recorded.split(separator: "\n")
    // Each line starts with its table and the row's key.
    let differences = recordedRows.filter { !madeRows.contains($0) }.map { "recorded: \($0)" }
        + madeRows.filter { !recordedRows.contains($0) }.map { "written:  \($0)" }
    Issue.record("""
        Migration \(migration) writes other rows than recorded. A released migration must not \
        change (decision 0018): undo the change, also in the Swift code that it calls, and add a new \
        migration. If this migration is new, compare and copy \(copy.path) to Catalog/RecordedCatalogs.
        \(differences.joined(separator: "\n"))
        """)
}

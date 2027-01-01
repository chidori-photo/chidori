import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Schema migrations for `CatalogDatabase`.
extension CatalogDatabase {
    /// The number of the newest migration, such as 8 for `v8_…`. A catalog has
    /// this number once this build has opened it.
    ///
    /// Migrations are numbered from 1 without gaps, so it is how many there are.
    public static var catalogNumber: Int { migrator.migrations.count }

    /// Schema migrations in order. GRDB records each migration identifier in
    /// its own table, so only new migrations run on an existing catalog.
    ///
    /// Never change a migration that a release contains, such as the first one:
    /// catalogs that already ran it would silently differ. Add a new one that
    /// keeps the data (decision 0018).
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_chosen_folders") { db in
            // All tables are STRICT: SQLite rejects a TEXT or REAL value in an
            // INTEGER column instead of silently storing a mixed storage class,
            // which keeps Int64 decoding sound.
            try createVolumes(db)
            try createFolders(db)
            try createMediaItems(db)
            try createIndexJobs(db)
        }
        migrator.registerMigration("v2_known_subfolders") { db in
            // Releases 0.0.1 to 0.0.3 never set this. Indexing a folder finds
            // all its subfolders, so they are known (#158). Without this, every
            // indexed folder would look as if it could be expanded.
            try db.execute(sql: """
                UPDATE folders SET subfolders_known = 1
                WHERE last_checked_at IS NOT NULL AND is_missing = 0
                """)
        }
        migrator.registerMigration("v3_no_random_keys") { db in
            // Random order comes from ordering sessions now (decision 0019).
            // SQLite removes a column only if no index uses it. It then writes
            // every row of the table again, without the column and its check.
            // GRDB runs all of this in one transaction.
            try db.execute(sql: """
                DROP INDEX idx_media_items_folder_random_key;
                DROP INDEX idx_media_items_random_key;
                ALTER TABLE media_items DROP COLUMN random_key;
                """)
        }
        migrator.registerMigration("v4_move_matching") { db in
            // The labeled photo that another photo replaced (#109), and indexes
            // for finding matches across the whole library (#109, #128, #174).
            //
            // Its four columns are set together or not at all. A new column's
            // check is tested on every row, so one check covers all of them.
            try db.execute(sql: """
                ALTER TABLE media_items ADD COLUMN replaced_size INTEGER;
                ALTER TABLE media_items ADD COLUMN replaced_hash BLOB;
                ALTER TABLE media_items ADD COLUMN replaced_modified_at INTEGER;
                ALTER TABLE media_items ADD COLUMN replaced_capture_date INTEGER CHECK (
                    (replaced_size IS NULL AND replaced_hash IS NULL
                        AND replaced_modified_at IS NULL AND replaced_capture_date IS NULL)
                    OR (replaced_size IS NOT NULL AND replaced_size >= 0
                        AND replaced_hash IS NOT NULL AND length(replaced_hash) = 32
                        AND replaced_modified_at IS NOT NULL AND replaced_capture_date IS NOT NULL)
                );
                CREATE INDEX idx_media_items_replaced
                    ON media_items (replaced_size, replaced_hash)
                    WHERE replaced_size IS NOT NULL;
                CREATE INDEX idx_media_items_provisional
                    ON media_items (file_size) WHERE is_provisional = 1;
                """)
        }
        migrator.registerMigration("v5_one_photo_per_item") { db in
            // An item stands for one photo (#261). Before, a labeled item stayed in
            // its place when another file took it, and remembered its photo. Each
            // such item becomes two. A TEMP table is only in this connection.
            try db.execute(sql: """
                DROP INDEX idx_media_items_replaced;

                -- Items that show another photo than the one their label is for.
                CREATE TEMP TABLE replaced AS
                SELECT * FROM media_items WHERE replaced_size IS NOT NULL AND color_label IS NOT NULL;

                -- The item stands for its labeled photo again, which isn't there anymore.
                -- Its pixel size, duration and codec aren't known.
                UPDATE media_items SET
                    file_size = replaced_size,
                    modified_at = replaced_modified_at,
                    quick_hash = replaced_hash,
                    capture_date = CASE WHEN kind = 'unsupported' THEN NULL ELSE replaced_capture_date END,
                    width = NULL, height = NULL, orientation = NULL, duration_ms = NULL, codec = NULL,
                    other_name = NULL, is_missing = 1
                WHERE id IN (SELECT id FROM temp.replaced);

                -- The photo that is there now is a new item, without the label.
                INSERT INTO media_items (
                    folder_id, kind, display_name, canonical_name, other_name,
                    capture_date, width, height, orientation, duration_ms, codec,
                    file_size, modified_at, date_added, quick_hash, is_provisional
                )
                SELECT
                    folder_id, kind, display_name, canonical_name, other_name,
                    capture_date, width, height, orientation, duration_ms, codec,
                    file_size, modified_at, date_added, quick_hash, file_size > 0
                FROM temp.replaced WHERE is_missing = 0 ORDER BY id;

                DROP TABLE temp.replaced;

                -- The last column holds the check on all four, so it goes first.
                ALTER TABLE media_items DROP COLUMN replaced_capture_date;
                ALTER TABLE media_items DROP COLUMN replaced_modified_at;
                ALTER TABLE media_items DROP COLUMN replaced_hash;
                ALTER TABLE media_items DROP COLUMN replaced_size;
                """)
        }
        migrator.registerMigration("v6_keywords") { db in
            // Nested keywords and which items have them (decision 0021). `RESTRICT`
            // refuses to delete an item or keyword that is still linked, so a mistake
            // fails instead of losing keywords.
            try db.execute(sql: """
                CREATE TABLE keywords (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    parent_id INTEGER REFERENCES keywords(id) ON DELETE RESTRICT,
                    name TEXT NOT NULL CHECK (length(name) > 0),
                    canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
                    CHECK (parent_id IS NULL OR parent_id <> id)
                ) STRICT;

                -- Two indexes, because NULL never equals NULL in a unique index.
                CREATE UNIQUE INDEX idx_keywords_nested_name
                    ON keywords (parent_id, canonical_name) WHERE parent_id IS NOT NULL;
                CREATE UNIQUE INDEX idx_keywords_top_level_name
                    ON keywords (canonical_name) WHERE parent_id IS NULL;

                -- Follows the parents of the new parent upward. The keyword mustn't be among them.
                CREATE TRIGGER prevent_keyword_cycle
                BEFORE UPDATE OF parent_id ON keywords
                WHEN NEW.parent_id IS NOT NULL
                BEGIN
                    SELECT RAISE(ABORT, 'a keyword cannot be inside itself')
                    WHERE NEW.id IN (
                        WITH RECURSIVE above(id) AS (
                            SELECT NEW.parent_id
                            UNION
                            SELECT keywords.parent_id FROM above JOIN keywords ON keywords.id = above.id
                            WHERE keywords.parent_id IS NOT NULL
                        )
                        SELECT id FROM above
                    );
                END;

                CREATE TABLE media_item_keywords (
                    item_id INTEGER NOT NULL REFERENCES media_items(id) ON DELETE RESTRICT,
                    keyword_id INTEGER NOT NULL REFERENCES keywords(id) ON DELETE RESTRICT,
                    PRIMARY KEY (item_id, keyword_id)
                ) STRICT, WITHOUT ROWID;
                CREATE INDEX idx_media_item_keywords_keyword
                    ON media_item_keywords (keyword_id, item_id);
                """)
        }
        migrator.registerMigration("v7_smart_collections") { db in
            // Smart collections and which of them use which others (decision 0023).
            //
            // `StoredRule` reads and writes the rules. SQLite only knows that every key
            // "collection" in them names another smart collection, so a new kind of rule
            // needs no migration.
            //
            // It also drops the seed of each folder, which nothing uses since the whole app
            // has one (decision 0019).
            try db.execute(sql: """
                ALTER TABLE folders DROP COLUMN shuffle_seed;

                CREATE TABLE smart_collections (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL CHECK (length(name) > 0),
                    rules TEXT NOT NULL CHECK (json_valid(rules))
                ) STRICT;

                -- The first two triggers below write it. The others refuse to add a row that the
                -- rules don't name, and to delete one that they name. A collection takes its own
                -- rows along when it is deleted, but can't be deleted while others use it.
                CREATE TABLE smart_collection_uses (
                    collection_id INTEGER NOT NULL REFERENCES smart_collections(id) ON DELETE CASCADE,
                    used_id INTEGER NOT NULL REFERENCES smart_collections(id) ON DELETE RESTRICT,
                    PRIMARY KEY (collection_id, used_id)
                ) STRICT, WITHOUT ROWID;
                CREATE INDEX idx_smart_collection_uses_used
                    ON smart_collection_uses (used_id, collection_id);

                -- SQLite would also take "2" or true for an ID. As NULL, they are refused.
                CREATE TRIGGER add_smart_collection_uses
                AFTER INSERT ON smart_collections
                BEGIN
                    INSERT INTO smart_collection_uses (collection_id, used_id)
                    SELECT DISTINCT NEW.id, iif(type = 'integer', atom, NULL)
                    FROM json_tree(NEW.rules) WHERE key = 'collection';
                END;
                CREATE TRIGGER change_smart_collection_uses
                AFTER UPDATE OF rules ON smart_collections
                BEGIN
                    DELETE FROM smart_collection_uses
                    WHERE collection_id = NEW.id
                        AND used_id NOT IN (SELECT atom FROM json_tree(NEW.rules) WHERE key = 'collection');
                    INSERT INTO smart_collection_uses (collection_id, used_id)
                    SELECT DISTINCT NEW.id, iif(type = 'integer', atom, NULL)
                    FROM json_tree(NEW.rules)
                    WHERE key = 'collection' AND NOT EXISTS (
                        SELECT 1 FROM smart_collection_uses
                        WHERE collection_id = NEW.id AND used_id = iif(type = 'integer', atom, NULL)
                    );
                END;

                -- First refuses a loop: it follows what the used collection uses itself. `UNION`
                -- leaves out what was found before, so this ends even if a loop is there already.
                -- Then it refuses what the rules don't name. They are saved before the triggers
                -- above add a row. One trigger does both, because SQLite doesn't promise which
                -- of two triggers runs first.
                CREATE TRIGGER check_new_smart_collection_use
                BEFORE INSERT ON smart_collection_uses
                BEGIN
                    SELECT RAISE(ABORT, 'a smart collection cannot use itself')
                    WHERE NEW.collection_id IN (
                        WITH RECURSIVE used(id) AS (
                            SELECT NEW.used_id
                            UNION
                            SELECT uses.used_id FROM used
                            JOIN smart_collection_uses AS uses ON uses.collection_id = used.id
                        )
                        SELECT id FROM used
                    );
                    SELECT RAISE(ABORT, 'change the rules instead')
                    WHERE NOT EXISTS (
                        SELECT 1 FROM smart_collections AS collections, json_tree(collections.rules) AS rules
                        WHERE collections.id = NEW.collection_id AND rules.key = 'collection' AND rules.atom = NEW.used_id
                    );
                END;
                CREATE TRIGGER prevent_smart_collection_uses_update
                BEFORE UPDATE ON smart_collection_uses
                BEGIN
                    SELECT RAISE(ABORT, 'change the rules instead');
                END;

                -- A deleted collection has no rules anymore when its rows go.
                CREATE TRIGGER prevent_smart_collection_uses_delete
                BEFORE DELETE ON smart_collection_uses
                WHEN EXISTS (
                    SELECT 1 FROM smart_collections AS collections, json_tree(collections.rules) AS rules
                    WHERE collections.id = OLD.collection_id AND rules.key = 'collection' AND rules.atom = OLD.used_id
                )
                BEGIN
                    SELECT RAISE(ABORT, 'change the rules instead');
                END;
                """)
        }
        migrator.registerMigration("v8_items_to_match") { db in
            // The new photos that have a fingerprint and wait to be compared with missing
            // ones (#455). After a first index almost every photo is provisional, but only
            // these few are in this index, so matching never reads the others. Nothing needs
            // the index of all provisional items anymore, which each new photo was added to.
            try db.execute(sql: """
                DROP INDEX idx_media_items_provisional;
                CREATE INDEX idx_media_items_to_match
                    ON media_items (file_size, quick_hash)
                    WHERE is_provisional = 1 AND is_missing = 0 AND quick_hash IS NOT NULL;
                """)
        }
        migrator.registerMigration("v9_collection_folders", migrate: createCollectionFolders)
        // It changes no foreign key. With `immediate`, GRDB doesn't check those of all photos
        // afterwards, which would read the whole table.
        migrator.registerMigration("v10_missing_folder_contents", foreignKeyChecks: .immediate) { db in
            // Nothing is present inside a missing folder (#509). The catalog refuses to save
            // that now, but an earlier version may have, and then every scheduled rescan would
            // fail. This does what marking the folder missing does, and changes nothing else.
            // It is written out here, because a migration must not change when `Folder` does.
            //
            // `inside` has the missing folders and all folders below them. SQLite collects it
            // completely before it changes the first row.
            try db.execute(sql: """
                UPDATE folders SET
                    index_state = CASE
                        WHEN index_state = 'indexed' THEN 'stale'
                        WHEN index_state = 'indexing' THEN iif(
                            last_checked_at IS NOT NULL
                                OR EXISTS (SELECT 1 FROM media_items WHERE folder_id = folders.id),
                            'stale', 'notIndexed')
                        ELSE index_state
                    END,
                    is_missing = 1, other_name = NULL, subfolders_known = 0
                WHERE is_missing = 0 AND id IN (
                    WITH RECURSIVE inside(id) AS (
                        SELECT id FROM folders WHERE is_missing = 1
                        UNION
                        SELECT folders.id FROM inside JOIN folders ON folders.parent_id = inside.id
                    )
                    SELECT id FROM inside
                );

                -- By now, all folders inside missing ones are missing too.
                UPDATE media_items SET is_missing = 1, other_name = NULL
                WHERE is_missing = 0 AND folder_id IN (SELECT id FROM folders WHERE is_missing = 1);
                """)
        }
        migrator.registerMigration("v11_twins", foreignKeyChecks: .immediate) { db in
            // For photos that a listing can't tell apart (#513). Both columns start as NULL, so
            // no row is written.
            //
            // missing_since: when an item went missing (`CatalogDatabase.markMissingSQL`), in
            // milliseconds. NULL for those that already were.
            //
            // last_full_rescan_at: when a scheduled rescan last ended that had read everything it
            // wanted to. `last_rescan_at` also counts those that reached their limit.
            try db.execute(sql: """
                ALTER TABLE media_items ADD COLUMN missing_since INTEGER
                    CHECK (missing_since IS NULL OR is_missing = 1);
                ALTER TABLE volumes ADD COLUMN last_full_rescan_at INTEGER;
                """)
        }
        migrator.registerMigration("v12_sort_by_date_modified") { db in
            // Date modified is a sort order of its own (#437, decision 0024). The
            // catalog already stores modified_at. This index lets a single folder
            // sort by it without a temporary sort, like every other stored order.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_modified_at
                ON media_items (folder_id, modified_at DESC, canonical_name)
                """)
        }
        migrator.registerMigration("v13_ratings", foreignKeyChecks: .immediate) { db in
            // Stars and rejected photos (#540, decision 0025): -1 is rejected, 0 is unrated.
            // SQLite only notes the default and writes no row. It reads all of them once for
            // the check.
            //
            // The index for shuffles is made again with the rating, because `isAnnotatedSQL`
            // asks for that. Without it there, looking for annotated photos would read the row of
            // nearly every photo.
            try db.execute(sql: """
                ALTER TABLE media_items ADD COLUMN rating INTEGER NOT NULL DEFAULT 0
                    CHECK (rating BETWEEN -1 AND 5);
                DROP INDEX idx_media_items_shuffle;
                CREATE INDEX idx_media_items_shuffle
                    ON media_items (folder_id, is_missing, capture_date, color_label, kind, rating);
                """)
        }
        migrator.registerMigration("v14_label_names", foreignKeyChecks: .immediate) { db in
            // The user's names for the color labels (#471, decision 0027). A label without a row is
            // called by its color.
            //
            // canonical_name is the name as it is compared. No two labels are called the same, so
            // it is never the word for a color either: another label is called that, or could be.
            // The choice without a label is called "No label".
            try db.execute(sql: """
                CREATE TABLE label_names (
                    label TEXT NOT NULL PRIMARY KEY
                        CHECK (label IN ('red', 'yellow', 'green', 'blue', 'purple')),
                    name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 50),
                    canonical_name TEXT NOT NULL UNIQUE CHECK (
                        length(canonical_name) > 0
                        AND canonical_name NOT IN ('red', 'yellow', 'green', 'blue', 'purple', 'no label')
                    )
                ) STRICT, WITHOUT ROWID
                """)
        }
        migrator.registerMigration("v15_folder_times", foreignKeyChecks: .immediate) { db in
            // The folder's own modification time when a check last listed it (#638, decision 0017). It
            // starts as NULL, so no row is written, and the first check lists all folders once more.
            //
            // Whatever makes a folder another one than `indexed` has to forget it, or a check could
            // leave out a folder that has to be read.
            try db.execute(sql: """
                ALTER TABLE folders ADD COLUMN listed_modified_at INTEGER
                    CHECK (listed_modified_at IS NULL OR index_state = 'indexed')
                """)
        }
        migrator.registerMigration("v16_keep_labels", foreignKeyChecks: .immediate) { db in
            // What has a label or rating can't be deleted, missing or not (#1140), like an item
            // with keywords (`v6_keywords`). A mistake fails instead of losing them. Whoever deletes
            // such a row on purpose hands them over first and takes them off it.
            //
            // It adds only triggers, so no row is read or written. SQLite runs them for replaced
            // rows too, because `CatalogDatabase.init` turns `recursive_triggers` on.
            try db.execute(sql: """
                CREATE TRIGGER prevent_annotated_item_delete
                BEFORE DELETE ON media_items
                WHEN OLD.color_label IS NOT NULL OR OLD.rating <> 0
                BEGIN
                    SELECT RAISE(ABORT, 'a photo with a label or rating cannot be deleted');
                END;
                CREATE TRIGGER prevent_labeled_folder_delete
                BEFORE DELETE ON folders
                WHEN OLD.color_label IS NOT NULL
                BEGIN
                    SELECT RAISE(ABORT, 'a folder with a color label cannot be deleted');
                END;
                """)
        }
        migrator.registerMigration("v17_keep_keywords_and_missing_folders", foreignKeyChecks: .immediate) { db in
            // Two more rules that a script can't get past. Only triggers, so no row is read or written.
            //
            // A photo with only keywords can't be deleted either (#1220). The foreign key of
            // `media_item_keywords` refuses that only on a connection that checks foreign keys,
            // and it lets `INSERT OR REPLACE` give the keywords to the new row.
            //
            // Nothing is present inside a missing folder (D5, #1257). An update is refused only if
            // it changes where something is or whether it is missing. So rows that an earlier
            // version left like that can still be saved, for example with a label.
            try db.execute(sql: """
                DROP TRIGGER prevent_annotated_item_delete;
                CREATE TRIGGER prevent_annotated_item_delete
                BEFORE DELETE ON media_items
                WHEN OLD.color_label IS NOT NULL OR OLD.rating <> 0
                    OR EXISTS (SELECT 1 FROM media_item_keywords WHERE item_id = OLD.id)
                BEGIN
                    SELECT RAISE(ABORT, 'a photo with a label, rating or keywords cannot be deleted');
                END;

                CREATE TRIGGER prevent_present_item_in_missing_folder_insert
                BEFORE INSERT ON media_items
                WHEN NEW.is_missing = 0
                    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.folder_id AND is_missing = 1)
                BEGIN
                    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
                END;
                CREATE TRIGGER prevent_present_item_in_missing_folder_update
                BEFORE UPDATE OF folder_id, is_missing ON media_items
                WHEN NEW.is_missing = 0
                    AND (OLD.is_missing <> 0 OR NEW.folder_id <> OLD.folder_id)
                    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.folder_id AND is_missing = 1)
                BEGIN
                    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
                END;

                CREATE TRIGGER prevent_present_folder_in_missing_folder_insert
                BEFORE INSERT ON folders
                WHEN NEW.is_missing = 0
                    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.parent_id AND is_missing = 1)
                BEGIN
                    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
                END;
                CREATE TRIGGER prevent_present_folder_in_missing_folder_update
                BEFORE UPDATE OF parent_id, is_missing ON folders
                WHEN NEW.is_missing = 0
                    AND (OLD.is_missing <> 0 OR NEW.parent_id IS NOT OLD.parent_id)
                    AND EXISTS (SELECT 1 FROM folders WHERE id = NEW.parent_id AND is_missing = 1)
                BEGIN
                    SELECT RAISE(ABORT, 'nothing can be present in a missing folder');
                END;

                -- A folder goes missing after everything in it did. Looking at what is directly
                -- in it is enough, because of the triggers above.
                CREATE TRIGGER prevent_missing_folder_with_present_contents
                BEFORE UPDATE OF is_missing ON folders
                WHEN NEW.is_missing = 1 AND OLD.is_missing = 0
                    AND (EXISTS (SELECT 1 FROM media_items WHERE folder_id = NEW.id AND is_missing = 0)
                        OR EXISTS (SELECT 1 FROM folders WHERE parent_id = NEW.id AND is_missing = 0))
                BEGIN
                    SELECT RAISE(ABORT, 'a folder with something present in it cannot be marked missing');
                END;
                -- `INSERT OR REPLACE` can put a missing folder in the place of one with content,
                -- which the foreign keys refuse only on a connection that checks them.
                CREATE TRIGGER prevent_missing_folder_with_present_contents_insert
                BEFORE INSERT ON folders
                WHEN NEW.is_missing = 1
                    AND (EXISTS (SELECT 1 FROM media_items WHERE folder_id = NEW.id AND is_missing = 0)
                        OR EXISTS (SELECT 1 FROM folders WHERE parent_id = NEW.id AND is_missing = 0))
                BEGIN
                    SELECT RAISE(ABORT, 'a folder with something present in it cannot be marked missing');
                END;
                """)
        }
        return migrator
    }

    /// Volumes: stable catalog ID plus normalized logical identity.
    ///
    /// Mount path, fsid and volumeIdentifier are session-only and are
    /// intentionally not persisted (decision 0013). The adapter writes canonical
    /// keys from `VolumeIdentity`; SQLite cannot apply Unicode case folding, but
    /// NOCASE catches ASCII case variants and `CHECK` enforces that kind and key
    /// shape agree.
    private static func createVolumes(_ db: Database) throws {
        // last_rescan_at: when the last scheduled rescan finished (#111, #112).
        try db.execute(sql: """
            CREATE TABLE volumes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                identity_key TEXT NOT NULL COLLATE NOCASE UNIQUE
                    CHECK (length(identity_key) > 0),
                kind TEXT NOT NULL CHECK (kind IN ('network', 'local')),
                last_rescan_at INTEGER,
                CHECK (
                    (kind = 'network' AND instr(identity_key, '/') > 0)
                    OR (kind = 'local' AND instr(identity_key, '/') = 0)
                )
            ) STRICT
            """)
    }

    /// Folders form the root-folder tree. The root folder is the single row
    /// without a parent, and always has ID 1 (decisions 0003, 0015).
    ///
    /// The composite foreign key to the parent makes every subfolder share its
    /// parent's volume, so the root decides the catalog's volume (D1). SQLite
    /// needs `UNIQUE (id, volume_id)` for it, although `id` is unique already.
    private static func createFolders(_ db: Database) throws {
        // index_state has the values of `IndexState`. The facts after it must
        // fit it (D19, decision 0017): a `CHECK` may read the row's other
        // columns, so impossible combinations are refused.
        // subfolders_known: whether its subfolders were ever listed (#158).
        // other_name: the second of two names that differ only by case or
        // Unicode form (#104).
        // is_chosen: whether the user wants it indexed (#170).
        // shuffle_seed: the seed of this folder's random order, until migration 7
        // drops it (decision 0019).
        try db.execute(sql: """
            CREATE TABLE folders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
                parent_id INTEGER,
                display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                display_path TEXT NOT NULL,
                canonical_key TEXT NOT NULL,
                other_name TEXT CHECK (other_name IS NULL OR length(other_name) > 0),
                index_state TEXT NOT NULL DEFAULT 'notIndexed'
                    CHECK (index_state IN ('notIndexed', 'indexing', 'indexed', 'stale')),
                last_checked_at INTEGER,
                failure TEXT CHECK (
                    failure IS NULL
                    OR (failure IN ('permissionDenied', 'unreadable', 'timedOut')
                        AND index_state IN ('notIndexed', 'stale'))
                ),
                is_missing INTEGER NOT NULL DEFAULT 0 CHECK (
                    is_missing = 0
                    OR (is_missing = 1
                        AND parent_id IS NOT NULL
                        AND index_state IN ('notIndexed', 'stale'))
                ),
                subfolders_known INTEGER NOT NULL DEFAULT 0 CHECK (subfolders_known IN (0, 1)),
                is_chosen INTEGER NOT NULL DEFAULT 0 CHECK (is_chosen IN (0, 1)),
                shuffle_seed INTEGER,
                \(colorLabelColumn),
                UNIQUE (volume_id, canonical_key),
                UNIQUE (id, volume_id),
                CHECK ((parent_id IS NULL AND id = 1) OR (parent_id IS NOT NULL AND id <> 1)),
                FOREIGN KEY (parent_id, volume_id)
                    REFERENCES folders(id, volume_id) ON DELETE RESTRICT
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE UNIQUE INDEX idx_folders_single_root
            ON folders((1)) WHERE parent_id IS NULL
            """)
        // Finds a folder's direct subfolders. An index also holds the row's ID
        // as its last column, so they come in ID order without sorting.
        try db.execute(sql: "CREATE INDEX idx_folders_parent ON folders(parent_id)")
        // Counts chosen folders by state (#188), and finds those that were never
        // completely indexed (#170), without reading all folders.
        try db.execute(sql: """
            CREATE INDEX idx_folders_chosen
            ON folders (index_state, last_checked_at) WHERE is_chosen = 1 AND is_missing = 0
            """)
        // A catalog always keeps its single root (D2).
        try db.execute(sql: """
            CREATE TRIGGER prevent_root_folder_delete
            BEFORE DELETE ON folders
            WHEN OLD.parent_id IS NULL
            BEGIN
                SELECT RAISE(ABORT, 'root folder cannot be deleted');
            END
            """)
    }

    /// Media items keep technical metadata only, a nullable non-unique quick
    /// fingerprint (decision 0009), a 63-bit non-negative random key (decision
    /// 0008), and AUTOINCREMENT IDs that are never used again (D5).
    ///
    /// An item stores only its name. Its volume and the rest of its path are
    /// those of its folder. With millions of items, repeating the path in every
    /// row and index would double the size of the catalog.
    private static func createMediaItems(_ db: Database) throws {
        // canonical_name is the last part of the path's canonical key (D4).
        //
        // The last three checks refuse details that don't fit the kind. The app
        // can't read a folder that has such a row.
        try db.execute(sql: """
            CREATE TABLE media_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE RESTRICT,
                kind TEXT NOT NULL CHECK (kind IN ('photo', 'video', 'unsupported')),
                display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
                other_name TEXT CHECK (other_name IS NULL OR length(other_name) > 0),
                random_key INTEGER NOT NULL CHECK (random_key >= 0),
                capture_date INTEGER,
                width INTEGER CHECK (width IS NULL OR width >= 0),
                height INTEGER CHECK (height IS NULL OR height >= 0),
                orientation INTEGER CHECK (orientation IS NULL OR orientation BETWEEN 1 AND 8),
                duration_ms INTEGER CHECK (duration_ms IS NULL OR duration_ms >= 0),
                codec TEXT,
                file_size INTEGER NOT NULL CHECK (file_size >= 0),
                modified_at INTEGER NOT NULL,
                date_added INTEGER NOT NULL,
                quick_hash BLOB CHECK (quick_hash IS NULL OR length(quick_hash) = 32),
                is_missing INTEGER NOT NULL DEFAULT 0 CHECK (is_missing IN (0, 1)),
                is_provisional INTEGER NOT NULL DEFAULT 0 CHECK (is_provisional IN (0, 1)),
                \(colorLabelColumn),
                CHECK (kind <> 'photo' OR (duration_ms IS NULL AND codec IS NULL)),
                CHECK (kind <> 'video' OR orientation IS NULL),
                CHECK (kind <> 'unsupported' OR (
                    capture_date IS NULL AND width IS NULL AND height IS NULL
                    AND orientation IS NULL AND duration_ms IS NULL AND codec IS NULL
                ))
            ) STRICT
            """)

        // A folder's items in every sort order, with missing ones. Each index
        // ends with the row's ID, as above, so SQLite reads the IDs from the
        // index alone: no table rows and no sorting. Dates are newest first with
        // NULL last, like `FolderSort`.
        try db.execute(sql: """
            CREATE INDEX idx_media_items_folder_name
            ON media_items (folder_id, canonical_name)
            """)
        try db.execute(sql: """
            CREATE INDEX idx_media_items_folder_capture_date
            ON media_items (folder_id, capture_date DESC, canonical_name)
            """)
        try db.execute(sql: """
            CREATE INDEX idx_media_items_folder_date_added
            ON media_items (folder_id, date_added DESC, canonical_name)
            """)
        try db.execute(sql: """
            CREATE INDEX idx_media_items_folder_random_key
            ON media_items (folder_id, random_key)
            """)
        // The whole library in random order. The third migration removes both
        // indexes and their column.
        try db.execute(sql: """
            CREATE INDEX idx_media_items_random_key
            ON media_items (random_key)
            """)
        // Everything any shuffle needs to know about a folder's items, so that
        // reading millions of them never touches the much larger table.
        try db.execute(sql: """
            CREATE INDEX idx_media_items_shuffle
            ON media_items (folder_id, is_missing, capture_date, color_label, kind)
            """)
        // A partial index holds only the rows its WHERE matches, so this one
        // makes a name unique among the folder's items that aren't missing (D4).
        // Missing ones may share it.
        try db.execute(sql: """
            CREATE UNIQUE INDEX idx_media_items_present_name
            ON media_items (folder_id, canonical_name) WHERE is_missing = 0
            """)
        // Finds the few items with a second name (#104) without reading all.
        try db.execute(sql: """
            CREATE INDEX idx_media_items_other_name
            ON media_items (folder_id) WHERE other_name IS NOT NULL
            """)
        // Finds items of the same size when matching moves (#109, #128).
        try db.execute(sql: """
            CREATE INDEX idx_media_items_file_size
            ON media_items (file_size)
            """)
    }

    /// Persisted resumable indexing jobs (D19 / decision 0015). At most one job
    /// may be active at a time; completed jobs stay as history.
    private static func createIndexJobs(_ db: Database) throws {
        // is_automatic: chidori queued it for new folders inside chosen ones
        // (#170). Only the user can choose to index everything.
        try db.execute(sql: """
            CREATE TABLE index_jobs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                scope_kind TEXT NOT NULL CHECK (scope_kind IN ('everything', 'folders')),
                status TEXT NOT NULL
                    CHECK (status IN ('queued', 'running', 'interrupted', 'completed')),
                is_automatic INTEGER NOT NULL DEFAULT 0 CHECK (
                    is_automatic = 0 OR (is_automatic = 1 AND scope_kind = 'folders')
                )
            ) STRICT
            """)
        try db.execute(sql: """
            CREATE UNIQUE INDEX idx_index_jobs_single_active
            ON index_jobs((1)) WHERE status IN ('queued', 'running', 'interrupted')
            """)
        try db.execute(sql: """
            CREATE TABLE index_job_folders (
                job_id INTEGER NOT NULL REFERENCES index_jobs(id) ON DELETE CASCADE,
                folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE RESTRICT,
                PRIMARY KEY (job_id, folder_id)
            ) STRICT
            """)
        // SQLite looks here before it deletes a folder. The primary key can't
        // help, because it starts with the job.
        try db.execute(sql: """
            CREATE INDEX idx_index_job_folders_folder
            ON index_job_folders (folder_id)
            """)
    }

    /// Folders and media items share the five named color labels; NULL means
    /// unlabeled (decision 0004 / D8).
    private static let colorLabelColumn = """
        color_label TEXT CHECK (
            color_label IS NULL
            OR color_label IN ('red', 'yellow', 'green', 'blue', 'purple')
        )
        """

    /// Folders for smart collections, and a name of its own for everything in one of them
    /// (decision 0023, section 7). All collections stay at the top level.
    private static func createCollectionFolders(_ db: Database) throws {
        // canonical_name is the name as it is compared. A new column can't be NOT NULL without
        // a default, and NULL also fits a collection whose name chidori can't read now: it takes
        // none until it gets a new one.
        try db.execute(sql: """
            CREATE TABLE collection_folders (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                parent_id INTEGER REFERENCES collection_folders(id) ON DELETE RESTRICT,
                name TEXT NOT NULL CHECK (length(name) > 0),
                canonical_name TEXT NOT NULL CHECK (length(canonical_name) > 0),
                CHECK (parent_id IS NULL OR parent_id <> id)
            ) STRICT;

            ALTER TABLE smart_collections
                ADD COLUMN folder_id INTEGER REFERENCES collection_folders(id) ON DELETE RESTRICT;
            ALTER TABLE smart_collections
                ADD COLUMN canonical_name TEXT CHECK (canonical_name IS NULL OR length(canonical_name) > 0);
            """)
        try giveEachCollectionItsOwnName(db)
        // NULL never equals NULL in a unique index. No ID is 0, so that stands for the top
        // level here.
        try db.execute(sql: """
            CREATE UNIQUE INDEX idx_collection_folders_name
                ON collection_folders (ifnull(parent_id, 0), canonical_name);
            CREATE UNIQUE INDEX idx_smart_collections_name
                ON smart_collections (ifnull(folder_id, 0), canonical_name);

            -- As for keywords: follows the parents of the new parent upward.
            CREATE TRIGGER prevent_collection_folder_loop
            BEFORE UPDATE OF parent_id ON collection_folders
            WHEN NEW.parent_id IS NOT NULL
            BEGIN
                SELECT RAISE(ABORT, 'a collection folder cannot be inside itself')
                WHERE NEW.id IN (
                    WITH RECURSIVE above(id) AS (
                        SELECT NEW.parent_id
                        UNION
                        SELECT folders.parent_id FROM above
                        JOIN collection_folders AS folders ON folders.id = above.id
                        WHERE folders.parent_id IS NOT NULL
                    )
                    SELECT id FROM above
                );
            END;
            """)
        // An index is only about one table, so triggers compare folders with collections.
        for (event, suffix) in [("INSERT", "new"), ("UPDATE", "changed")] {
            try db.execute(sql: """
                CREATE TRIGGER check_\(suffix)_collection_folder_name
                BEFORE \(event) ON collection_folders
                WHEN EXISTS (
                    SELECT 1 FROM smart_collections
                    WHERE ifnull(folder_id, 0) = ifnull(NEW.parent_id, 0) AND canonical_name = NEW.canonical_name
                )
                BEGIN
                    SELECT RAISE(ABORT, 'a smart collection here has this name');
                END;
                CREATE TRIGGER check_\(suffix)_smart_collection_name
                BEFORE \(event) ON smart_collections
                WHEN EXISTS (
                    SELECT 1 FROM collection_folders
                    WHERE ifnull(parent_id, 0) = ifnull(NEW.folder_id, 0) AND canonical_name = NEW.canonical_name
                )
                BEGIN
                    SELECT RAISE(ABORT, 'a collection folder here has this name');
                END;
                """)
        }
    }

    /// Until now, collections could have equal names. The oldest keeps it, and the others get
    /// the first number that no collection has, or had before. SQLite can't compare the names
    /// as chidori does, so this is Swift. Rules name collections by ID, so none changes.
    private static func giveEachCollectionItsOwnName(_ db: Database) throws {
        // Not `fetchCollectionTree`: that one may read columns of later migrations some day.
        let named = try Row.fetchAll(db, sql: "SELECT id, CAST(name AS BLOB) FROM smart_collections ORDER BY id")
            .compactMap { row in decodeCollectionName(row[1]).map { (id: row[0] as Int64, name: $0) } }
        let before = Set(named.map(\.name.canonicalText))
        var given: Set<String> = []
        for (id, name) in named {
            let own = try name.firstFree {
                given.contains($0.canonicalText) || ($0 != name && before.contains($0.canonicalText))
            }
            given.insert(own.canonicalText)
            try db.execute(
                sql: "UPDATE smart_collections SET name = ?, canonical_name = ? WHERE id = ?",
                arguments: [own.text, own.canonicalText, id])
        }
    }
}

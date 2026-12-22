import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Schema migrations for `CatalogDatabase`.
extension CatalogDatabase {
    /// The number of the newest migration, such as 7 for `v7_…`. A catalog has
    /// this number once this build has opened it.
    ///
    /// Migrations are numbered from 1 without gaps, so it is how many there are.
    public static var catalogNumber: Int { migrator.migrations.count }

    /// Schema migrations in order. GRDB records each migration identifier in
    /// its own table, so only new migrations run on an existing catalog.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_catalog_schema") { db in
            // All tables are STRICT: SQLite rejects a TEXT or REAL value in an
            // INTEGER column instead of silently storing a mixed storage class,
            // which keeps random-key ordering and Int64 decoding sound.
            //
            // Volumes: stable catalog ID plus normalized logical identity.
            // Mount path, fsid and volumeIdentifier are session-only and are
            // intentionally not persisted (decision 0013). The adapter writes
            // canonical keys from VolumeIdentity; SQLite cannot apply Unicode
            // case folding, but NOCASE catches ASCII case variants and CHECK
            // enforces that kind and key shape agree.
            try db.execute(sql: """
                CREATE TABLE volumes (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    identity_key TEXT NOT NULL COLLATE NOCASE UNIQUE
                        CHECK (length(identity_key) > 0),
                    kind TEXT NOT NULL CHECK (kind IN ('network', 'local')),
                    CHECK (
                        (kind = 'network' AND instr(identity_key, '/') > 0)
                        OR (kind = 'local' AND instr(identity_key, '/') = 0)
                    )
                ) STRICT
                """)

            // Folders form the root-folder tree. The root folder is the single
            // row with parent_id IS NULL; the MVP fixes it to id 1 so every
            // folder and media item can carry root_id = 1 (decisions 0003,
            // 0015). Index state values match ChidoriDomain.IndexState.
            //
            // The composite FK (parent_id, volume_id) -> folders(id, volume_id)
            // makes every subfolder share its parent's volume, so the one root
            // decides the catalog volume. The delete trigger refuses removing
            // the root; a catalog always keeps its single root (D2).
            try db.execute(sql: """
                CREATE TABLE folders (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL DEFAULT 1 REFERENCES folders(id) ON DELETE RESTRICT,
                    volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
                    parent_id INTEGER,
                    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                    display_path TEXT NOT NULL,
                    canonical_key TEXT NOT NULL,
                    index_state TEXT NOT NULL DEFAULT 'notIndexed'
                        CHECK (index_state IN ('notIndexed', 'indexing', 'indexed', 'stale')),
                    UNIQUE (volume_id, canonical_key),
                    UNIQUE (id, volume_id),
                    CHECK ((parent_id IS NULL AND id = 1) OR (parent_id IS NOT NULL AND id <> 1)),
                    CHECK (root_id = 1),
                    FOREIGN KEY (parent_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_folders_single_root
                ON folders((1)) WHERE parent_id IS NULL
                """)
            try db.execute(sql: """
                CREATE TRIGGER prevent_root_folder_delete
                BEFORE DELETE ON folders
                WHEN OLD.parent_id IS NULL
                BEGIN
                    SELECT RAISE(ABORT, 'root folder cannot be deleted');
                END
                """)

            // Media items keep technical metadata only, a nullable non-unique
            // quick fingerprint (decision 0009), a 63-bit non-negative random
            // key (decision 0008), and stable AUTOINCREMENT IDs that are not
            // reused after deletion (domain invariant D5).
            //
            // The two composite FKs tie both the root and the containing folder
            // to the media item's volume, so a cross-volume item is rejected
            // (D1 / decision 0003).
            try db.execute(sql: """
                CREATE TABLE media_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL CHECK (root_id = 1),
                    volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
                    folder_id INTEGER NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('photo', 'video', 'unsupported')),
                    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                    display_path TEXT NOT NULL,
                    canonical_key TEXT NOT NULL,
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
                    quick_hash TEXT,
                    UNIQUE (volume_id, canonical_key),
                    FOREIGN KEY (root_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT,
                    FOREIGN KEY (folder_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT
                ) STRICT
                """)
            // Covering indexes for the two M1 random-order pages: catalog-wide
            // and within one folder. Keeping id in the index lets SQLite answer
            // SELECT id ... ORDER BY random_key, id without reading table rows.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_random_key_id
                ON media_items (random_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_random_key_id
                ON media_items (folder_id, random_key, id)
                """)
        }
        migrator.registerMigration("v2_index_jobs") { db in
            // Persisted resumable indexing jobs (D19 / decision 0015). At most
            // one job may be active at a time; completed jobs stay as history.
            try db.execute(sql: """
                CREATE TABLE index_jobs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL CHECK (root_id = 1)
                        REFERENCES folders(id) ON DELETE RESTRICT,
                    scope_kind TEXT NOT NULL CHECK (scope_kind IN ('everything', 'folders')),
                    status TEXT NOT NULL
                        CHECK (status IN ('queued', 'running', 'interrupted', 'completed'))
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE TABLE index_job_folders (
                    job_id INTEGER NOT NULL REFERENCES index_jobs(id) ON DELETE CASCADE,
                    folder_id INTEGER NOT NULL REFERENCES folders(id) ON DELETE RESTRICT,
                    PRIMARY KEY (job_id, folder_id)
                ) STRICT
                """)
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_index_jobs_single_active
                ON index_jobs((1)) WHERE status IN ('queued', 'running', 'interrupted')
                """)
        }
        migrator.registerMigration("v3_media_item_missing") { db in
            // Existing rows stay present; rescans mark items missing when their
            // file disappears instead of deleting identity (decision 0009).
            try db.execute(sql: """
                ALTER TABLE media_items
                ADD COLUMN is_missing INTEGER NOT NULL DEFAULT 0
                    CHECK (is_missing IN (0, 1))
                """)
        }
        migrator.registerMigration("v4_media_item_provisional") { db in
            // Items created by a folder-open rescan or a failed hash remain
            // eligible for later scheduled rename/move reconciliation.
            try db.execute(sql: """
                ALTER TABLE media_items
                ADD COLUMN is_provisional INTEGER NOT NULL DEFAULT 0
                    CHECK (is_provisional IN (0, 1))
                """)
            // Rescans look up direct child folders by parent; without this
            // index a per-folder rescan would scan the whole folder table.
            try db.execute(sql: """
                CREATE INDEX idx_folders_parent_id_id
                ON folders(parent_id, id)
                """)
        }
        migrator.registerMigration("v5_media_item_folder_canonical_index") { db in
            // Folder ID snapshots read only ids in canonical path order; the
            // covering index avoids table rows and a temporary sort.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_canonical_key_id
                ON media_items (folder_id, canonical_key, id)
                """)
        }
        migrator.registerMigration("v6_color_labels") { db in
            // Folders and media items share the five named color labels;
            // NULL means unlabeled (decision 0004 / D8).
            let check = "color_label IS NULL OR color_label IN ('red', 'yellow', 'green', 'blue', 'purple')"
            try db.execute(sql: """
                ALTER TABLE folders
                ADD COLUMN color_label TEXT CHECK (\(check))
                """)
            try db.execute(sql: """
                ALTER TABLE media_items
                ADD COLUMN color_label TEXT CHECK (\(check))
                """)
        }
        migrator.registerMigration("v7_folder_sort_indexes") { db in
            // Folder grids page by every supported sort order without a
            // temporary B-tree; capture date and date added are newest first
            // with NULL dates last, matching FolderSort in ChidoriDomain.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_capture_date_id
                ON media_items (folder_id, capture_date DESC, canonical_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_date_added_id
                ON media_items (folder_id, date_added DESC, canonical_key, id)
                """)
        }
        // Everything decision 0017 needs, in one migration. Until the first
        // real group is indexed, change it here and give it a new name, so that
        // an older catalog is refused instead of silently differing.
        migrator.registerMigration("v8_folder_states_missing_files_and_names") { db in
            // When the last scheduled rescan finished (#111, #112).
            try db.execute(sql: "ALTER TABLE volumes ADD COLUMN last_rescan_at INTEGER")

            // Facts next to a folder's index state (D19). A `CHECK` may read
            // the row's other columns, so impossible combinations are refused.
            try db.execute(sql: "ALTER TABLE folders ADD COLUMN last_checked_at INTEGER")
            try db.execute(sql: """
                ALTER TABLE folders
                ADD COLUMN failure TEXT CHECK (
                    failure IS NULL
                    OR (failure IN ('permissionDenied', 'unreadable', 'timedOut')
                        AND index_state IN ('notIndexed', 'stale'))
                )
                """)
            try db.execute(sql: """
                ALTER TABLE folders
                ADD COLUMN is_missing INTEGER NOT NULL DEFAULT 0 CHECK (
                    is_missing = 0
                    OR (is_missing = 1
                        AND parent_id IS NOT NULL
                        AND index_state IN ('notIndexed', 'stale'))
                )
                """)
            // Whether the folder's subfolders were ever listed (#158).
            try db.execute(sql: """
                ALTER TABLE folders
                ADD COLUMN subfolders_known INTEGER NOT NULL DEFAULT 0
                    CHECK (subfolders_known IN (0, 1))
                """)
            // The second of two names that differ only by case or Unicode form
            // (#104).
            try db.execute(sql: """
                ALTER TABLE folders
                ADD COLUMN other_name TEXT CHECK (other_name IS NULL OR length(other_name) > 0)
                """)

            // A path may now be shared by missing items and one present item
            // (D4). SQLite can't drop a UNIQUE constraint, so the table is
            // built again: create, copy, drop, rename. The columns, checks and
            // foreign keys are those of v1 to v6, plus `other_name`.
            try db.execute(sql: """
                CREATE TABLE new_media_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    root_id INTEGER NOT NULL CHECK (root_id = 1),
                    volume_id INTEGER NOT NULL REFERENCES volumes(id) ON DELETE RESTRICT,
                    folder_id INTEGER NOT NULL,
                    kind TEXT NOT NULL CHECK (kind IN ('photo', 'video', 'unsupported')),
                    display_name TEXT NOT NULL CHECK (length(display_name) > 0),
                    display_path TEXT NOT NULL,
                    canonical_key TEXT NOT NULL,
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
                    quick_hash TEXT,
                    is_missing INTEGER NOT NULL DEFAULT 0 CHECK (is_missing IN (0, 1)),
                    is_provisional INTEGER NOT NULL DEFAULT 0 CHECK (is_provisional IN (0, 1)),
                    color_label TEXT CHECK (
                        color_label IS NULL
                        OR color_label IN ('red', 'yellow', 'green', 'blue', 'purple')
                    ),
                    other_name TEXT CHECK (other_name IS NULL OR length(other_name) > 0),
                    FOREIGN KEY (root_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT,
                    FOREIGN KEY (folder_id, volume_id)
                        REFERENCES folders(id, volume_id) ON DELETE RESTRICT
                ) STRICT
                """)
            let copied = """
                id, root_id, volume_id, folder_id, kind, display_name, display_path,
                canonical_key, random_key, capture_date, width, height, orientation,
                duration_ms, codec, file_size, modified_at, date_added, quick_hash,
                is_missing, is_provisional, color_label
                """
            try db.execute(sql: """
                INSERT INTO new_media_items (\(copied)) SELECT \(copied) FROM media_items
                """)
            // AUTOINCREMENT keeps the highest ID it ever gave out here. Without
            // copying it, the ID of a deleted item could be used again (D5).
            try db.execute(sql: "DELETE FROM sqlite_sequence WHERE name = 'new_media_items'")
            try db.execute(sql: """
                INSERT INTO sqlite_sequence (name, seq)
                SELECT 'new_media_items', seq FROM sqlite_sequence WHERE name = 'media_items'
                """)
            // Dropping the table drops its indexes too.
            try db.execute(sql: "DROP TABLE media_items")
            try db.execute(sql: "ALTER TABLE new_media_items RENAME TO media_items")

            // The indexes of v1, v5 and v7, unchanged.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_random_key_id
                ON media_items (random_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_random_key_id
                ON media_items (folder_id, random_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_canonical_key_id
                ON media_items (folder_id, canonical_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_capture_date_id
                ON media_items (folder_id, capture_date DESC, canonical_key, id)
                """)
            try db.execute(sql: """
                CREATE INDEX idx_media_items_folder_date_added_id
                ON media_items (folder_id, date_added DESC, canonical_key, id)
                """)
            // A partial index holds only the rows its WHERE matches, so this
            // one makes a path unique among the items that aren't missing.
            try db.execute(sql: """
                CREATE UNIQUE INDEX idx_media_items_present_path
                ON media_items (volume_id, canonical_key) WHERE is_missing = 0
                """)
            // Finds the few items with a second name (#104) without reading all.
            try db.execute(sql: """
                CREATE INDEX idx_media_items_other_name
                ON media_items (canonical_key) WHERE other_name IS NOT NULL
                """)
            // Finds items of the same size when matching moves (#109, #128).
            try db.execute(sql: """
                CREATE INDEX idx_media_items_file_size
                ON media_items (file_size)
                """)
        }
        return migrator
    }
}

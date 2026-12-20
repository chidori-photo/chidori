import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// The local SQLite catalog on the Mac's SSD.
///
/// This adapter owns GRDB so GRDB types stay behind the persistence boundary
/// and never leak into the pure domain or services. `CatalogDatabase` opens a
/// `DatabaseQueue` (one serialized connection) and applies pending schema
/// migrations. The single-writer `CatalogWriter` actor will build on it in M1.
public final class CatalogDatabase: CatalogStore, CatalogWriter, Sendable {
    private let dbQueue: DatabaseQueue

    /// Opens the catalog at `path` and applies pending migrations.
    ///
    /// Use `":memory:"` for an ephemeral test catalog. Opening an existing
    /// file again is idempotent because GRDB records applied migrations.
    public init(path: String) throws {
        var configuration = Configuration()
        // Foreign keys are enabled explicitly so constraint failures are
        // enforced by SQLite, not only by domain checks.
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        self.dbQueue = queue
        try Self.migrator.migrate(queue)
    }

    /// Internal adapter-test hooks. Production callers go through the
    /// `CatalogStore` and `CatalogWriter` ports once those land.
    internal func write<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.write(body)
    }

    internal func read<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.read(body)
    }

    // Stub port conformances; implementation follows failing tests.
    public func rootFolder() throws -> RootFolder? {
        nil
    }

    public func volume(matching identity: VolumeIdentity) throws -> Volume? {
        nil
    }

    public func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        throw CatalogError.storageFailure
    }

    /// Schema migrations in order. GRDB records each migration identifier in
    /// its own table, so only new migrations run on an existing catalog.
    private static var migrator: DatabaseMigrator {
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
        return migrator
    }
}

import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Separate disposable SQLite database for the thumbnail cache index.
///
/// Decision 0010 keeps this cache index outside the catalog and its backups.
/// The schema stores the version fields needed to rebuild a `ThumbnailSpec`
/// and the access time used for LRU eviction.
public final class ThumbnailCacheDatabase: ThumbnailCacheIndex, Sendable {
    private let dbQueue: DatabaseQueue

    public convenience init(path: String) throws {
        try self.init(path: path, configuration: Configuration())
    }

    /// Tests use `configuration` to look at what the connection does.
    init(path: String, configuration: Configuration) throws {
        do {
            var configuration = configuration
            // GRDB fails at once when another copy of the app is writing to
            // this file. Wait instead: its longest write is one small batch.
            configuration.busyMode = .timeout(2)
            let queue = try DatabaseQueue(path: path, configuration: configuration)
            guard try !queue.read(Self.migrator.hasBeenSuperseded) else {
                // A newer version of chidori made it. For this one, it is as good as damaged.
                throw ThumbnailCacheError.damaged
            }
            try Self.migrate(queue)
            self.dbQueue = queue
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    /// Another copy of the app can make the same tables between GRDB's look at what is there
    /// and its first change, which then fails. If more is applied than before, that was it.
    /// Each repeat follows at least one more applied migration, so this ends.
    private static func migrate(_ queue: DatabaseQueue) throws {
        let migrator = Self.migrator
        while true {
            let applied = try queue.read(migrator.appliedIdentifiers)
            do {
                return try migrator.migrate(queue)
            } catch {
                guard try queue.read(migrator.appliedIdentifiers) != applied else {
                    throw error
                }
            }
        }
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("thumbnail_cache_v1") { db in
            try db.create(table: "thumbnail_cache", options: [.strict]) { table in
                table.column("key", .text).notNull().primaryKey()
                    .check { length($0) == 64 }
                table.column("item_id", .integer).notNull().check { $0 > 0 }
                table.column("spec_version", .integer).notNull().check { $0 > 0 }
                table.column("spec_format", .text).notNull()
                    .check { $0 == "jpeg-baseline" }
                table.column("spec_max_pixel_size", .integer).notNull()
                    .check { $0 >= 1 && $0 <= 16_384 }
                table.column("spec_jpeg_quality_bits", .integer).notNull()
                table.column("renderer_version", .integer).notNull().check { $0 > 0 }
                table.column("edit_version", .integer).notNull().check { $0 >= 0 }
                table.column("file_size", .integer).notNull().check { $0 > 0 }
                table.column("last_access", .integer).notNull().check { $0 >= 0 }
            }
            try db.create(indexOn: "thumbnail_cache", columns: ["last_access", "key"])
        }
        // Keep the summed file size in a table with a single row, so checking
        // the limit doesn't read every entry. Triggers run inside the
        // transaction of the change itself, so the total stays right for every
        // connection, including another copy of the app.
        migrator.registerMigration("thumbnail_cache_v2_total") { db in
            try db.execute(sql: """
                CREATE TABLE thumbnail_cache_total (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    total_bytes INTEGER NOT NULL CHECK (total_bytes >= 0)
                ) STRICT;

                INSERT INTO thumbnail_cache_total (id, total_bytes)
                SELECT 1, COALESCE(SUM(file_size), 0) FROM thumbnail_cache;

                CREATE TRIGGER thumbnail_cache_total_insert
                AFTER INSERT ON thumbnail_cache BEGIN
                    UPDATE thumbnail_cache_total
                    SET total_bytes = total_bytes + NEW.file_size;
                END;

                CREATE TRIGGER thumbnail_cache_total_update
                AFTER UPDATE OF file_size ON thumbnail_cache BEGIN
                    UPDATE thumbnail_cache_total
                    SET total_bytes = total_bytes - OLD.file_size + NEW.file_size;
                END;

                CREATE TRIGGER thumbnail_cache_total_delete
                AFTER DELETE ON thumbnail_cache BEGIN
                    UPDATE thumbnail_cache_total
                    SET total_bytes = total_bytes - OLD.file_size;
                END;
                """)
        }
        // Nobody looked at the files of older entries, and a release from before this adds its
        // own without naming the column, so the default is what is true for both.
        migrator.registerMigration("thumbnail_cache_v3_checked") { db in
            try db.alter(table: "thumbnail_cache") { table in
                table.add(column: "is_checked", .integer).notNull().defaults(to: 0)
                    .check { $0 == 0 || $0 == 1 }
            }
        }
        return migrator
    }

    public func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        do {
            let row = try dbQueue.read { db in
                try Row.fetchOne(
                    db,
                    sql: """
                        SELECT key, item_id, spec_version, spec_format,
                               spec_max_pixel_size, spec_jpeg_quality_bits,
                               renderer_version, edit_version, file_size, last_access, is_checked
                        FROM thumbnail_cache
                        WHERE key = ?
                        """,
                    arguments: [key.hex]
                )
            }
            guard let row else {
                return nil
            }
            return try Self.decodeEntry(row)
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    public func upsert(_ entry: ThumbnailCacheEntry) throws {
        do {
            let qualityBits = Int64(bitPattern: entry.spec.jpegQuality.bitPattern)
            try dbQueue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO thumbnail_cache (
                            key, item_id, spec_version, spec_format,
                            spec_max_pixel_size, spec_jpeg_quality_bits,
                            renderer_version, edit_version, file_size, last_access, is_checked
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(key) DO UPDATE SET
                            item_id = excluded.item_id,
                            spec_version = excluded.spec_version,
                            spec_format = excluded.spec_format,
                            spec_max_pixel_size = excluded.spec_max_pixel_size,
                            spec_jpeg_quality_bits = excluded.spec_jpeg_quality_bits,
                            renderer_version = excluded.renderer_version,
                            edit_version = excluded.edit_version,
                            file_size = excluded.file_size,
                            last_access = excluded.last_access,
                            is_checked = excluded.is_checked
                        """,
                    arguments: [
                        entry.key.hex,
                        entry.itemID,
                        entry.spec.version,
                        Self.formatName(entry.spec.format),
                        entry.spec.maxPixelSize,
                        qualityBits,
                        entry.spec.rendererVersion,
                        entry.editVersion,
                        entry.fileSize,
                        entry.lastAccess,
                        entry.isChecked,
                    ]
                )
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    public func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        guard timestamp >= 0 else {
            throw ThumbnailCacheError.invalidEntry
        }
        guard !keys.isEmpty else {
            return
        }
        do {
            try dbQueue.write { db in
                for key in keys {
                    try db.execute(
                        sql: "UPDATE thumbnail_cache SET last_access = ? WHERE key = ?",
                        arguments: [timestamp, key.hex]
                    )
                }
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    public func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        do {
            return try dbQueue.write { db in
                while true {
                    // SQLite gives every row of this table a number, `rowid`.
                    // It identifies a row even if its key is malformed.
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT rowid, key, item_id, spec_version, spec_format,
                                   spec_max_pixel_size, spec_jpeg_quality_bits,
                                   renderer_version, edit_version, file_size, last_access, is_checked
                            FROM thumbnail_cache
                            ORDER BY last_access ASC, key ASC
                            LIMIT ?
                            """,
                        arguments: [limit]
                    )
                    var entries: [ThumbnailCacheEntry] = []
                    entries.reserveCapacity(rows.count)
                    for row in rows {
                        do {
                            entries.append(try Self.decodeEntry(row))
                        } catch {
                            // The cache can be rebuilt, so drop the row. If its
                            // file is still valid, showing it adds a new row.
                            let rowID: Int64 = row["rowid"]
                            try db.execute(
                                sql: "DELETE FROM thumbnail_cache WHERE rowid = ?",
                                arguments: [rowID]
                            )
                        }
                    }
                    // Each repeat follows at least one removal, so this ends.
                    if entries.count == rows.count {
                        return entries
                    }
                }
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    public func totalBytes() throws -> Int64 {
        do {
            let total = try dbQueue.read { db in
                try Int64.fetchOne(db, sql: "SELECT total_bytes FROM thumbnail_cache_total")
            }
            guard let total else {
                throw ThumbnailCacheError.damaged
            }
            return total
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    public func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        guard !keys.isEmpty else {
            return
        }
        do {
            // GRDB's `write` takes SQLite's write lock before running the
            // closure, so no other copy of the app can add a row for a file
            // being deleted. If the app quits halfway, the rows stay and the
            // missing files are cache misses.
            let failure: (any Error)? = try dbQueue.write { db in
                for key in keys {
                    do {
                        try deleteFile(key)
                    } catch {
                        // Throwing in here would bring back the rows of the
                        // files that are already deleted.
                        return error
                    }
                    try db.execute(
                        sql: "DELETE FROM thumbnail_cache WHERE key = ?",
                        arguments: [key.hex]
                    )
                }
                return nil
            }
            if let failure {
                throw failure
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    /// Whether every thumbnail file has an entry here. A new index says no: files from an
    /// index before it may still be on the disk.
    ///
    /// This is kept in `user_version`, a number that SQLite stores for the app and that is 0
    /// in a new file. So an index from before this existed says no as well.
    public func hasOnlyCountedFiles() throws -> Bool {
        do {
            return try dbQueue.read { db in
                try Int.fetchOne(db, sql: "PRAGMA user_version") == 1
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    public func setHasOnlyCountedFiles() throws {
        do {
            try dbQueue.write { db in
                try db.execute(sql: "PRAGMA user_version = 1")
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    /// Calls `deleteFile` for the keys without an entry, while no other user of the index
    /// can add one.
    public func deleteUncountedFiles(
        of keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        do {
            try dbQueue.write { db in
                for key in keys {
                    let isCounted = try Bool.fetchOne(
                        db,
                        sql: "SELECT EXISTS (SELECT 1 FROM thumbnail_cache WHERE key = ?)",
                        arguments: [key.hex]
                    ) ?? false
                    if !isCounted {
                        try deleteFile(key)
                    }
                }
            }
        } catch {
            throw Self.cacheError(for: error)
        }
    }

    /// Ends the connection. Every later call fails.
    func close() throws {
        try dbQueue.close()
    }

    /// Tells damage, which only a new index repairs, from problems that can pass, such as a
    /// locked file or a full disk.
    private static func cacheError(for error: any Error) -> ThumbnailCacheError {
        if let error = error as? ThumbnailCacheError {
            return error
        }
        guard let error = error as? DatabaseError else {
            return .storageFailure
        }
        switch error.resultCode {
        case .SQLITE_CORRUPT, .SQLITE_NOTADB:
            return .damaged
        case .SQLITE_ERROR, .SQLITE_CONSTRAINT:
            // The statements here are fixed and the entries are checked. So a table is
            // missing or different, or the stored total is wrong.
            return .damaged
        default:
            break
        }
        switch error.extendedResultCode {
        case .SQLITE_IOERR_VNODE, .SQLITE_READONLY_DBMOVED:
            // The file was deleted or replaced while it was open. Which of the two comes
            // depends on whether macOS or SQLite notices first.
            return .damaged
        default:
            return .storageFailure
        }
    }

    private static func formatName(_ format: ThumbnailFormat) -> String {
        switch format {
        case .jpegBaseline:
            return "jpeg-baseline"
        }
    }

    private static func decodeEntry(_ row: Row) throws -> ThumbnailCacheEntry {
        guard let keyHex: String = row["key"] else {
            throw ThumbnailCacheError.invalidStoredData
        }
        let key: ThumbnailKey
        do {
            key = try ThumbnailKey(hex: keyHex)
        } catch {
            throw ThumbnailCacheError.invalidStoredData
        }
        guard let itemID: Int64 = row["item_id"],
              let specVersion: Int = row["spec_version"],
              let formatName: String = row["spec_format"],
              formatName == "jpeg-baseline",
              let maxPixelSize: Int = row["spec_max_pixel_size"],
              let qualityBits: Int64 = row["spec_jpeg_quality_bits"],
              let rendererVersion: Int = row["renderer_version"],
              let editVersion: Int64 = row["edit_version"],
              let fileSize: Int64 = row["file_size"],
              let lastAccess: Int64 = row["last_access"],
              let isChecked: Bool = row["is_checked"] else {
            throw ThumbnailCacheError.invalidStoredData
        }
        let quality = Double(bitPattern: UInt64(bitPattern: qualityBits))
        let spec: ThumbnailSpec
        let entry: ThumbnailCacheEntry
        do {
            spec = try ThumbnailSpec(
                version: specVersion,
                format: .jpegBaseline,
                maxPixelSize: maxPixelSize,
                jpegQuality: quality,
                rendererVersion: rendererVersion
            )
            entry = try ThumbnailCacheEntry(
                key: key,
                itemID: itemID,
                spec: spec,
                editVersion: editVersion,
                fileSize: fileSize,
                lastAccess: lastAccess,
                isChecked: isChecked
            )
        } catch {
            throw ThumbnailCacheError.invalidStoredData
        }
        return entry
    }
}

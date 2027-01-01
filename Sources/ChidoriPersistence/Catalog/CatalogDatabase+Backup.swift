import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Copies the open catalog for a backup.
extension CatalogDatabase: CatalogCopier {
    public func copyCatalog(toFileAtPath path: String) throws -> CopiedCatalog {
        try copyCatalog(toFileAtPath: path, beforeCopyEnds: nil)
    }

    /// Test hooks: `preparingCopy` runs when the new file is opened, and
    /// `beforeCopyEnds` while the read that the copy is made in is still open.
    func copyCatalog(
        toFileAtPath path: String,
        preparingCopy: @escaping @Sendable (Database) throws -> Void = { _ in },
        beforeCopyEnds: ((DatabaseBackupProgress) -> Void)? = nil
    ) throws -> CopiedCatalog {
        do {
            var configuration = Self.connectionConfiguration
            configuration.prepareDatabase(preparingCopy)
            let copy = try DatabaseQueue(path: path, configuration: configuration)
            // SQLite's backup function. It runs inside one read of the pool, so
            // it sees the catalog as it was at one moment, while the app goes on
            // writing to it.
            try dbQueue.backup(to: copy, progress: beforeCopyEnds)
            let annotationCount = try copy.writeWithoutTransaction { db in
                try Self.finishCopy(db)
                return try Self.annotationCount(db)
            }
            try copy.close()
            // macOS's SQLite can leave these behind although they no longer mean
            // anything (scripts/release.sh deals with the same).
            for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
                try FileManager.default.removeItem(atPath: path + suffix)
            }
            return CopiedCatalog(catalogNumber: Self.catalogNumber, annotationCount: annotationCount)
        } catch {
            throw Self.backupError(error)
        }
    }

    /// The number that macOS gives a file when it is made. A copy has another one, and it is
    /// never used again.
    public var catalogFileID: UInt64? {
        (dbQueue as? DatabasePool).flatMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.systemFileNumber] as? UInt64
        }
    }

    public func checkCatalog(thoroughly: Bool) throws {
        do {
            try dbQueue.read { try Self.check($0, thoroughly: thoroughly) }
        } catch {
            throw Self.backupError(error)
        }
    }

    private static func backupError(_ error: any Error, in action: StaticString = #function) -> CatalogBackupError {
        log(error, in: action)
        return switch error {
        case let error as CatalogBackupError: error
        case let error as DatabaseError where error.resultCode == .SQLITE_FULL: .macFull
        case _ where meansDamage(error): .catalogDamaged
        default: .catalogNotCopied
        }
    }

    /// Reads the whole file, which takes seconds. The thorough check takes longer
    /// (docs/benchmarks/catalog-check.md). It also compares each index with its table, and looks
    /// for rows that name others that aren't there.
    private static func check(_ db: Database, thoroughly: Bool) throws {
        // An empty database passes the check too, so compare the migrations.
        // The app never has a catalog open that lacks some or has others.
        guard try String.fetchAll(db, sql: thoroughly ? "PRAGMA integrity_check(1)" : "PRAGMA quick_check(1)") == ["ok"],
              try !thoroughly || Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil,
              try migrator.appliedIdentifiers(db) == Set(migrator.migrations) else {
            throw CatalogBackupError.catalogDamaged
        }
    }

    /// How much the user has added, as one number (`CopiedCatalog.annotationCount`). Also reads the
    /// whole table of photos.
    private static func annotationCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT (SELECT COALESCE(SUM((color_label IS NOT NULL) + (rating <> 0)), 0) FROM media_items)
                + (SELECT COUNT(*) FROM folders WHERE color_label IS NOT NULL)
                + (SELECT COUNT(*) FROM keywords)
                + (SELECT COUNT(*) FROM media_item_keywords)
                + (SELECT COUNT(*) FROM smart_collections)
                + (SELECT COUNT(*) FROM collection_folders)
                + (SELECT COUNT(*) FROM label_names)
            """) ?? 0
    }

    /// Makes the copy a single file and checks it.
    private static func finishCopy(_ db: Database) throws {
        // The copy uses the write-ahead log like the catalog, so opening it would
        // create two more files next to it. This also moves everything in there
        // into the file itself. SQLite answers with the mode it really uses.
        guard try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE") == "delete" else {
            throw CatalogBackupError.catalogNotCopied
        }
        // The copy is a file of its own, so nothing waits for this.
        try check(db, thoroughly: true)
    }
}

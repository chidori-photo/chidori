import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Copies the open catalog for a backup.
extension CatalogDatabase: CatalogCopier {
    public func copyCatalog(toFileAtPath path: String) throws -> Int {
        try copyCatalog(toFileAtPath: path, beforeCopyEnds: nil)
    }

    /// Test hooks: `preparingCopy` runs when the new file is opened, and
    /// `beforeCopyEnds` while the read that the copy is made in is still open.
    func copyCatalog(
        toFileAtPath path: String,
        preparingCopy: @escaping @Sendable (Database) throws -> Void = { _ in },
        beforeCopyEnds: ((DatabaseBackupProgress) -> Void)? = nil
    ) throws -> Int {
        do {
            var configuration = Configuration()
            configuration.prepareDatabase(preparingCopy)
            let copy = try DatabaseQueue(path: path, configuration: configuration)
            // SQLite's backup function. It runs inside one read of the pool, so
            // it sees the catalog as it was at one moment, while the app goes on
            // writing to it.
            try dbQueue.backup(to: copy, progress: beforeCopyEnds)
            try copy.writeWithoutTransaction(Self.finishCopy)
            try copy.close()
            // macOS's SQLite can leave these behind although they no longer mean
            // anything (scripts/release.sh deals with the same).
            for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
                try FileManager.default.removeItem(atPath: path + suffix)
            }
            return Self.catalogNumber
        } catch let error as CatalogBackupError {
            throw error
        } catch let error as DatabaseError {
            switch error.resultCode {
            case .SQLITE_FULL: throw CatalogBackupError.macFull
            case .SQLITE_CORRUPT, .SQLITE_NOTADB: throw CatalogBackupError.catalogDamaged
            default: throw CatalogBackupError.catalogNotCopied
            }
        } catch {
            throw CatalogBackupError.catalogNotCopied
        }
    }

    /// Makes the copy a single file and checks it.
    private static func finishCopy(_ db: Database) throws {
        // The copy uses the write-ahead log like the catalog, so opening it would
        // create two more files next to it. This also moves everything in there
        // into the file itself. SQLite answers with the mode it really uses.
        guard try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE") == "delete" else {
            throw CatalogBackupError.catalogNotCopied
        }
        // An empty database passes the check too, so compare the migrations.
        // The app never has a catalog open that lacks some or has others.
        guard try String.fetchAll(db, sql: "PRAGMA quick_check(1)") == ["ok"],
              try migrator.appliedIdentifiers(db) == Set(migrator.migrations) else {
            throw CatalogBackupError.catalogDamaged
        }
    }
}

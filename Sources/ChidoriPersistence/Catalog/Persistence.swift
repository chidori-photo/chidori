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
    // Internal so the extension files that split this adapter by aggregate
    // can share the single serialized connection.
    let dbQueue: DatabaseQueue

    /// Opens the catalog at `path` and applies pending migrations.
    ///
    /// Use `":memory:"` for an ephemeral test catalog. Opening an existing
    /// file again is idempotent because GRDB records applied migrations.
    ///
    /// - Throws: `CatalogError.unknownMigrations` if the catalog has
    ///   migrations this build doesn't know. Its files are then unchanged.
    public init(path: String) throws {
        try Self.refuseUnknownMigrations(inCatalogAt: path)
        var configuration = Configuration()
        // Foreign keys are enabled explicitly so constraint failures are
        // enforced by SQLite, not only by domain checks.
        configuration.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: path, configuration: configuration)
        self.dbQueue = queue
        try Self.migrator.migrate(queue)
    }

    /// Throws `CatalogError.unknownMigrations` if the catalog at `path` has
    /// migrations this build doesn't know, without changing any file there.
    ///
    /// It looks at a temporary copy, because SQLite can write even when it
    /// only reads: after a crash, opening the catalog applies or undoes the
    /// changes left in the files next to it. The copy takes less than a
    /// millisecond whatever the catalog's size, because `copyItem` clones
    /// files on APFS: both share the same blocks on disk until one changes.
    /// The copy goes into `temporaryDirectory` and is always removed again.
    static func refuseUnknownMigrations(
        inCatalogAt path: String,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else {
            return // A new or in-memory catalog.
        }
        let directory = temporaryDirectory
            .appendingPathComponent("chidori-catalog-check-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // `defer` runs when the function ends, also when it throws.
        defer { try? fileManager.removeItem(at: directory) }

        let copy = directory.appendingPathComponent("catalog.sqlite").path
        // SQLite keeps unfinished or not yet merged changes in these files. It
        // rebuilds the third one, `-shm`, on its own.
        for suffix in ["", "-journal", "-wal"] where fileManager.fileExists(atPath: path + suffix) {
            try fileManager.copyItem(atPath: path + suffix, toPath: copy + suffix)
        }
        let queue = try DatabaseQueue(path: copy)
        let isSuperseded = try queue.read(migrator.hasBeenSuperseded)
        try queue.close()
        if isSuperseded {
            throw CatalogError.unknownMigrations
        }
    }

    /// Internal adapter-test hooks. Production callers go through the
    /// `CatalogStore` and `CatalogWriter` ports once those land.
    internal func write<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.write(body)
    }


    internal func read<T>(_ body: (Database) throws -> T) throws -> T {
        try dbQueue.read(body)
    }
}

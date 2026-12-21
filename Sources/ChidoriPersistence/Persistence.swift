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
}

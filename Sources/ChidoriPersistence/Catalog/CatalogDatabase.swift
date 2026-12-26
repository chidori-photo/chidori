import Foundation
import GRDB
import Synchronization
import ChidoriDomain
import ChidoriServices

/// The local SQLite catalog on the Mac's SSD.
///
/// This adapter owns GRDB so GRDB types stay behind the persistence boundary
/// and never leak into the pure domain or services. `CatalogDatabase` opens the
/// file, applies pending schema migrations and implements both catalog ports.
public final class CatalogDatabase: CatalogStore, CatalogWriter, Sendable {
    // Internal so the extension files that split this adapter by aggregate
    // can share it. `any DatabaseWriter` stands for either kind of GRDB
    // connection: a `DatabasePool` for files, a `DatabaseQueue` in memory.
    let dbQueue: any DatabaseWriter
    /// Only read and changed inside write transactions, which happen one at a time. So a
    /// change and a match always see each other in the order in which they were written.
    /// `Mutex` tells the compiler that this is safe. A match whose transaction fails adds
    /// nothing.
    let matches = Mutex(MatchHistory())
    /// Which photos have to be read once more. Labels and keywords change it inside write
    /// transactions, so it has the same order.
    let dueReads = Mutex(DueReads())
    let clock: any CatalogClock

    /// Opens the catalog at `path` and applies pending migrations.
    ///
    /// Use `":memory:"` for an ephemeral test catalog. Opening an existing
    /// file again is idempotent because GRDB records applied migrations.
    ///
    /// - Parameter willUpgrade: Called before the migrations of a catalog from an older
    ///   version, which can take seconds. Not for a new catalog.
    /// - Throws: `CatalogError.unknownMigrations` if the catalog has
    ///   migrations this build doesn't know. Its files are then unchanged.
    public init(
        path: String, clock: any CatalogClock = SystemCatalogClock(), willUpgrade: () -> Void = {}
    ) throws {
        self.clock = clock
        try Self.refuseUnknownMigrations(inCatalogAt: path)
        var configuration = Configuration()
        // Foreign keys are enabled explicitly so constraint failures are
        // enforced by SQLite, not only by domain checks.
        configuration.foreignKeysEnabled = true
        // Wait if another process is writing, such as a second copy of the
        // app, instead of failing at once.
        configuration.busyMode = .timeout(2)
        // A pool turns on SQLite's write-ahead log (WAL): changes go into a
        // file of their own first, so browsing reads the last saved state
        // while the indexer writes. Writes still happen one at a time. Every
        // connection to `:memory:` is a separate database, so a test catalog
        // there needs a queue, which has only one.
        dbQueue = path == ":memory:"
            ? try DatabaseQueue(path: path, configuration: configuration)
            : try DatabasePool(path: path, configuration: configuration)
        // GRDB makes a pool write each change to the disk later, so a power cut
        // could lose a color label that was just set. `FULL` waits for the disk
        // after every write, as without the log.
        try dbQueue.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA synchronous = FULL")
        }
        // A new catalog has no migration yet, and one that is up to date has the last one.
        let newest = try dbQueue.read(Self.migrator.completedMigrations).last
        if let newest, newest != Self.migrator.migrations.last {
            willUpgrade()
        }
        try Self.migrator.migrate(dbQueue)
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

    /// Whether an error of SQLite means that the catalog's file is damaged or no catalog at all.
    /// Others can pass, such as a locked file, a full disk or a missing permission.
    public static func meansDamage(_ error: any Error) -> Bool {
        [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains((error as? DatabaseError)?.resultCode)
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

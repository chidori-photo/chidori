import Foundation
import GRDB
import Synchronization
import os
import ChidoriDomain
import ChidoriServices

private let logger = Logger(subsystem: "photo.chidori", category: "catalog")

/// The local SQLite catalog on the Mac's SSD.
///
/// This adapter owns GRDB so GRDB types stay behind the persistence boundary
/// and never leak into the pure domain or services. `CatalogDatabase` opens the
/// file, applies pending schema migrations and implements both catalog ports.
public final class CatalogDatabase: CatalogStore, MoveMatchingCatalog, CatalogWriter, Sendable {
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
    /// Held while an index job is queued, started, stopped or completed, which takes several
    /// transactions. So no two of these see each other half done. Whoever holds it may wait for the
    /// writer, but never the other way round.
    let jobChanges = Mutex(())
    let clock: any CatalogClock
    /// Gets how many photos the user has changed (`noteWork`).
    private let workNoted: @Sendable (Int) -> Void

    /// Opens the catalog at `path` and applies pending migrations.
    ///
    /// Use `":memory:"` for an ephemeral test catalog. Opening an existing
    /// file again is idempotent because GRDB records applied migrations.
    ///
    /// - Parameters:
    ///   - willUpgrade: Called before the migrations of a catalog from an older
    ///     version, which can take seconds. Not for a new catalog.
    ///   - noteWork: Called after each change by the user to labels, ratings, keywords or
    ///     collections, with the number of photos it was about, or 1 if it was about none
    ///     (`CatalogWork`). The changes that chidori makes itself, such as in an index job, aren't
    ///     work. It is called on the thread that writes the catalog, one change after the other.
    /// - Throws: `CatalogError.unknownMigrations` if the catalog has
    ///   migrations this build doesn't know. Its files are then unchanged.
    public init(
        path: String, clock: any CatalogClock = SystemCatalogClock(),
        willUpgrade: () -> Void = {}, noteWork: @escaping @Sendable (Int) -> Void = { _ in }
    ) throws {
        self.clock = clock
        workNoted = noteWork
        try Self.refuseUnknownMigrations(inCatalogAt: path)
        var configuration = Self.connectionConfiguration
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
        // GRDB gives a pool `synchronous = NORMAL`. A change that SQLite has saved survives a crash
        // of chidori with either setting, because it is in the log file already. `FULL` also has
        // macOS write the log to the drive after each change, but macOS doesn't wait until the drive
        // has stored it: only `fullfsync` would, and chidori leaves it off (#621). So a power cut can
        // cost the last changes, though it shouldn't damage the catalog.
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

    /// What every connection to a catalog file starts with.
    static var connectionConfiguration: Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            // `INSERT OR REPLACE` deletes a row first. SQLite asks the triggers that protect
            // labels, ratings and keywords about that only with this, and each connection has
            // the setting for itself (#1258).
            try db.execute(sql: "PRAGMA recursive_triggers = ON")
        }
        return configuration
    }

    /// Counts a change by the user once it is saved. Call it inside the transaction: if that
    /// fails, GRDB forgets this too.
    func noteWork(_ db: Database, _ photoCount: Int = 1) {
        guard photoCount > 0 else {
            return
        }
        db.afterNextTransaction { [workNoted] _ in workNoted(photoCount) }
    }

    /// Throws `CatalogError.unknownMigrations` if the catalog at `path` has
    /// migrations this build doesn't know, without changing any file there.
    static func refuseUnknownMigrations(
        inCatalogAt path: String,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) throws {
        guard FileManager.default.fileExists(atPath: path) else {
            return // A new or in-memory catalog.
        }
        if try readCopy(ofCatalogAt: path, temporaryDirectory: temporaryDirectory, migrator.hasBeenSuperseded) {
            throw CatalogError.unknownMigrations
        }
    }

    /// Whether an error of SQLite means that the catalog's file is damaged or no catalog at all.
    /// Others can pass, such as a locked file, a full disk or a missing permission.
    public static func meansDamage(_ error: any Error) -> Bool {
        [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains((error as? DatabaseError)?.resultCode)
    }

    /// Runs one read of the catalog. All reads use this, except those that have to pass on an
    /// error that is neither SQLite's nor chidori's own (`readInterruptibly`, `readForShuffle`).
    ///
    /// - Parameter action: The name of the calling method, for the log.
    /// - Throws: Only `CatalogError` (`catalogError(for:in:)`).
    func readCatalog<Value>(
        _ action: StaticString = #function, _ body: (Database) throws -> Value
    ) throws -> Value {
        do {
            return try dbQueue.read(body)
        } catch {
            throw Self.catalogError(for: error, in: action)
        }
    }

    /// Runs one change of the catalog, with the errors of `readCatalog`. If it throws, GRDB undoes
    /// everything that `body` wrote.
    func writeCatalog<Value>(
        _ action: StaticString = #function, _ body: (Database) throws -> Value
    ) throws -> Value {
        do {
            return try dbQueue.write(body)
        } catch {
            throw Self.catalogError(for: error, in: action)
        }
    }

    /// Runs one read that SQLite stops when the task is canceled. Only errors of SQLite become a
    /// `CatalogError`; the `CancellationError` is passed on.
    func readInterruptibly<Value: Sendable>(
        _ action: StaticString = #function, _ body: @escaping @Sendable (Database) throws -> Value
    ) async throws -> Value {
        do {
            return try await dbQueue.read(body)
        } catch let error as DatabaseError {
            throw Self.catalogError(for: error, in: action)
        }
    }

    /// Says in chidori's words what kept a read or a change from working, and logs what SQLite said.
    ///
    /// Only `SQLITE_FULL` means a full disk, and only `meansDamage` a damaged catalog. Other errors
    /// can come from these too, but also from something that passes, so they are a `storageFailure`.
    static func catalogError(for error: any Error, in action: StaticString) -> CatalogError {
        log(error, in: action)
        return switch error {
        case let error as CatalogError: error
        case let error as DatabaseError where error.resultCode == .SQLITE_FULL: .macFull
        case _ where meansDamage(error): .damaged
        default: .storageFailure
        }
    }

    static func log(_ error: any Error, in action: StaticString) {
        if let line = logLine(for: error, in: action) {
            logger.error("\(line, privacy: .public)")
        }
    }

    /// What the log says about an error, or nil if it is one of chidori's own.
    ///
    /// Only the method, which is a `StaticString` so that nothing else can get in here, and the
    /// number that SQLite gives the error or the name of its type. The texts of GRDB's errors have
    /// the SQL in them, and those of files the path.
    static func logLine(for error: any Error, in action: StaticString) -> String? {
        switch error {
        case is CatalogError, is CatalogBackupError: nil
        case let error as DatabaseError: "\(action) failed: SQLite \(error.extendedResultCode.rawValue)"
        default: "\(action) failed: \(type(of: error))"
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

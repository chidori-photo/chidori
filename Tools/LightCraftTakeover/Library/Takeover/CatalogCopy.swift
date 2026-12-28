import ChidoriPersistence
import Foundation
import GRDB

/// Copies a catalog into one new file, with SQLite's backup function.
///
/// It never changes the catalog's file or its log. But SQLite notes in the file ending in `-shm`
/// who reads, also for a connection that can't write. That does no harm while chidori is closed:
/// SQLite makes that file anew from the log when it needs to.
///
/// Two copies of an unchanged catalog have the same bytes. So a later copy shows whether anything was
/// written since this one. chidori notes in the catalog when it has looked for changes on the NAS, so
/// opening it is usually enough.
public func copyCatalog(_ catalog: URL, to copy: URL) throws {
    try copyCatalog(catalog, to: copy, pagesPerStep: -1) {}
}

/// Test hook: `afterStep` runs after each of the steps, while the read that the copy is made in is
/// still open. With -1, everything is one step.
func copyCatalog(_ catalog: URL, to copy: URL, pagesPerStep: CInt, afterStep: @escaping () throws -> Void) throws {
    // SQLite goes to where a link leads, and has its other files there.
    let catalog = catalog.resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: catalog.path) else { throw TakeoverRefusal.notACatalog }
    do {
        var configuration = Configuration()
        // SQLite then can't write to the catalog, nor move changes from its log into it.
        configuration.readonly = true
        let original = try DatabaseQueue(path: catalog.path, configuration: configuration)
        let new = try DatabaseQueue(path: copy.path)
        // In one read, so that the copy is the catalog of one moment, whoever writes to it meanwhile.
        try original.read { original in
            try requireOwnNumber(original)
            try new.writeWithoutTransaction { new in
                try original.backup(to: new, pagesPerStep: pagesPerStep) { _ in try afterStep() }
            }
        }
        // First, because looking for other programs would take away this one's locks.
        try original.close()
        // Only after the copy, because chidori can also have been started since the run began.
        guard try !isOpenElsewhere(catalog) else { throw TakeoverRefusal.catalogOpen }
        try new.writeWithoutTransaction { db in
            // One file instead of three. SQLite answers with the mode that it really uses. The
            // complete check also compares the indexes with their tables, unlike `quick_check`.
            guard try String.fetchOne(db, sql: "PRAGMA journal_mode = DELETE") == "delete",
                  try String.fetchAll(db, sql: "PRAGMA integrity_check(1)") == ["ok"],
                  try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil else {
                throw TakeoverRefusal.catalogDamaged
            }
        }
        try new.close()
        try removeCatalogLogs(copy)
    } catch where CatalogDatabase.meansDamage(error) {
        throw TakeoverRefusal.catalogDamaged
    } catch let error as DatabaseError where error.resultCode == .SQLITE_CANTOPEN && !hasLogs(catalog) {
        throw TakeoverRefusal.catalogWithoutLogs
    }
}

/// Without these two, SQLite can't open a catalog only for reading, because it would have to make them.
private func hasLogs(_ catalog: URL) -> Bool {
    ["-wal", "-shm"].allSatisfy { FileManager.default.fileExists(atPath: catalog.path + $0) }
}

/// macOS's SQLite can leave these behind although they no longer mean anything.
package func removeCatalogLogs(_ catalog: URL) throws {
    for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: catalog.path + suffix) {
        try FileManager.default.removeItem(atPath: catalog.path + suffix)
    }
}

private func requireOwnNumber(_ db: Database) throws {
    guard try db.tableExists("grdb_migrations") else { throw TakeoverRefusal.notACatalog }
    let found = try Int.fetchOne(db, sql: "SELECT count(*) FROM grdb_migrations") ?? 0
    guard found == CatalogDatabase.catalogNumber else {
        throw TakeoverRefusal.otherCatalogNumber(found, expected: CatalogDatabase.catalogNumber)
    }
}

/// Whether another process has the catalog open.
///
/// chidori's catalog has a write-ahead log. Each connection to such a file keeps a lock on one
/// byte of the file ending in `-shm`, as long as it is open. This asks for that lock without
/// taking it (`WAL_WRITE_LOCK` and `UNIX_SHM_DMS` in SQLite's source).
func isOpenElsewhere(_ catalog: URL) throws -> Bool {
    let file = open(catalog.path + "-shm", O_RDONLY | O_CLOEXEC)
    guard file >= 0 else {
        // Without that file, nobody has it open.
        guard errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return false
    }
    defer { close(file) }
    var lock = flock(l_start: 128, l_len: 1, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
    guard fcntl(file, F_GETLK, &lock) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    return lock.l_type != Int16(F_UNLCK)
}

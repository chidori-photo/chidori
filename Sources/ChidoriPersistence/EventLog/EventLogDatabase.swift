import Darwin
import Foundation
import GRDB
import ChidoriServices

/// The event log in a small SQLite file of its own (decision 0030).
///
/// Nothing depends on what is in it, so a damaged file is replaced by an empty one. The catalog must
/// never be treated like that. So this type takes a folder, never a file: it only ever deletes
/// files that have the name of the log.
public final class EventLogDatabase: EventLogStore {
    public static let fileName = "event-log.sqlite"

    /// With SQLite's write-ahead log, so that searching doesn't hold up saving.
    private let pool: DatabasePool

    /// Opens the log in `directory`, which is made if it is missing.
    ///
    /// - Parameter replacing: Whether to delete the file that is there and begin a new one.
    /// - Throws: `EventLogStoreError`. Nothing is deleted without `replacing`.
    public init(directory: URL, replacing: Bool) throws {
        let path = directory.appendingPathComponent(Self.fileName, isDirectory: false).path
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if replacing { try Self.deleteFile(atPath: path) }
            var configuration = Configuration()
            // Another copy of the app can be saving. Its longest change is short.
            configuration.busyMode = .timeout(2)
            pool = try DatabasePool(path: path, configuration: configuration)
            try pool.write(Self.createTable)
        } catch {
            throw Self.storeError(for: error)
        }
    }

    /// The columns are the part that never changes, so there are no migrations. What is new goes
    /// into `contents`, and a new state or severity needs no other table: there is no `CHECK` for them.
    /// `AUTOINCREMENT` never uses an ID again, also not that of a removed entry.
    private static func createTable(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS events (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                started_at INTEGER NOT NULL,
                ended_at INTEGER,
                last_at INTEGER NOT NULL,
                state TEXT NOT NULL,
                kind TEXT NOT NULL,
                severity INTEGER NOT NULL,
                count INTEGER NOT NULL CHECK (count > 0),
                run INTEGER NOT NULL,
                contents TEXT NOT NULL
            ) STRICT
            """)
    }

    /// `unlink` deletes neither folders nor what a link leads to. The file goes first: without it,
    /// SQLite ignores the others.
    private static func deleteFile(atPath path: String) throws {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            guard unlink(path + suffix) == 0 || errno == ENOENT else {
                throw EventLogStoreError.failed(code: "unlink \(errno)")
            }
        }
    }

    // MARK: - EventLogStore

    public func save(_ events: [EventToSave], removing ids: [Int64]) async throws -> [Int64] {
        try await Self.translatingErrors {
            // One transaction.
            try await self.pool.write { db in
                if !ids.isEmpty { try db.execute(literal: "DELETE FROM events WHERE id IN \(ids)") }
                return try events.map { new in
                    let event = new.event
                    let values: StatementArguments = [
                        event.startedAt, event.endedAt, event.lastAt, event.state.rawValue, event.kind,
                        event.severity.rawValue, event.count, event.run, event.contents,
                    ]
                    guard let id = new.id else {
                        try db.cachedStatement(sql: """
                            INSERT INTO events
                                (started_at, ended_at, last_at, state, kind, severity, count, run, contents)
                            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                            """).execute(arguments: values)
                        return db.lastInsertedRowID
                    }
                    try db.cachedStatement(sql: """
                        UPDATE events SET (started_at, ended_at, last_at, state, kind, severity, count, run, contents)
                            = (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        WHERE id = ?
                        """).execute(arguments: values + [id])
                    return id
                }
            }
        }
    }

    public func rows(matching query: EventQuery, before id: Int64?, limit: Int) async throws -> [EventLogRow] {
        // Without a filter there is a condition too, so that `WHERE` is never empty.
        var conditions: [SQL] = ["TRUE"]
        if query.leastSeverity != .routine { conditions.append("severity >= \(query.leastSeverity.rawValue)") }
        if let id { conditions.append("id < \(id)") }
        if !query.categories.isEmpty {
            // The text before the dot, so that a kind of a newer version is found too.
            conditions.append("substr(kind, 1, instr(kind, '.') - 1) IN \(query.categories.map(\.rawValue))")
        }
        if let from = query.from { conditions.append("(last_at >= \(from) OR state = 'running')") }
        if let until = query.until { conditions.append("started_at < \(until)") }
        let request: SQL = """
            SELECT id, started_at, ended_at, last_at, state, kind, severity, count, run, contents FROM events
            WHERE \(conditions.joined(separator: " AND ")) ORDER BY id DESC LIMIT \(limit)
            """
        return try await Self.translatingErrors {
            try await self.pool.read { db in
                try SQLRequest<Row>(literal: request).fetchAll(db).map(Self.entry)
            }
        }
    }

    /// No index: only a failed backup asks, and it reads no more than the entries that are kept.
    public func newest(kind: String, besides id: Int64?) async throws -> EventLogRow? {
        try await Self.translatingErrors {
            try await self.pool.read { db in
                try Row.fetchOne(db, sql: """
                    SELECT id, started_at, ended_at, last_at, state, kind, severity, count, run, contents FROM events
                    WHERE kind = ? AND id IS NOT ? ORDER BY id DESC LIMIT 1
                    """, arguments: [kind, id]).map(Self.entry)
            }
        }
    }

    public func count() async throws -> (entries: Int, newestID: Int64?) {
        try await Self.translatingErrors {
            try await self.pool.read { db in
                let row = try Row.fetchOne(db, sql: "SELECT count(*), max(id) FROM events")
                return (row?[0] ?? 0, row?[1])
            }
        }
    }

    public func interruptRunning(before run: Int64) async throws -> Int {
        try await Self.translatingErrors {
            try await self.pool.write { db in
                try db.execute(
                    sql: "UPDATE events SET state = 'interrupted' WHERE state = 'running' AND run < ?",
                    arguments: [run])
                return db.changesCount
            }
        }
    }

    public func cleanUp(lastBefore time: Int64, limit: Int, target: Int) async throws -> Int {
        try await Self.translatingErrors {
            try await self.pool.write { db in
                try db.execute(sql: "DELETE FROM events WHERE last_at < ?", arguments: [time])
                let count = try Int.fetchOne(db, sql: "SELECT count(*) FROM events") ?? 0
                guard count > limit else { return count }
                try db.execute(sql: """
                    DELETE FROM events WHERE id IN (SELECT id FROM events ORDER BY severity, id LIMIT ?)
                    """, arguments: [count - target])
                return target
            }
        }
    }

    public func close() async {
        try? pool.close()
    }

    // MARK: - Reading

    /// The table is `STRICT`, so each column has a value of its type.
    private static func entry(_ row: Row) -> EventLogRow {
        EventLogRow(id: row["id"], event: StoredEvent(
            startedAt: row["started_at"], endedAt: row["ended_at"], lastAt: row["last_at"],
            state: EventState(rawValue: row["state"]), severity: EventSeverity(rawValue: row["severity"]),
            count: row["count"], run: row["run"], kind: row["kind"], contents: row["contents"]))
    }

    private static func translatingErrors<Value>(_ body: () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw storeError(for: error)
        }
    }

    /// Tells damage, for which the file is replaced, from all other problems, for which it never is.
    /// Above all, `SQLITE_ERROR` isn't damage: a table of another version can still be read by that one.
    private static func storeError(for error: any Error) -> EventLogStoreError {
        if let error = error as? EventLogStoreError { return error }
        guard let error = error as? DatabaseError else {
            let error = error as NSError
            return .failed(code: "\(error.domain) \(error.code)")
        }
        let isDamaged = [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode)
        return isDamaged ? .damaged : .failed(code: "SQLite \(error.extendedResultCode.rawValue)")
    }
}

// GRDB catalog spike.
//
// This executable builds a synthetic 3.5M-row catalog in a temporary SQLite
// database, measures bulk insert and index creation, then times the queries a
// 3.5M-item grid needs. It touches no NAS files and stores no real paths.
//
// Swift notes for readers new to the language:
// - `try` marks calls that can throw; `@main` runs `main()` below.
// - `dbQueue.write { db in ... }` runs the closure in one SQLite transaction
//   and commits when the closure returns normally.
// - `[DatabaseValueConvertible?]`-style argument arrays bind `?` placeholders;
//   `nil` becomes SQL NULL.
import Foundation
import GRDB
import M0Bench

private let rowCount = 3_500_000
private let largeFolderID: Int64 = 1
private let largeFolderRows = 50_000
private let folderCount: Int64 = 50_000
private let pageSize = 5_000

/// SplitMix64: a small deterministic pseudo-random generator used for random
/// sort keys. `inout` passes the state by reference so each call advances it;
/// `&*` and `&+` are wrapping arithmetic (overflow wraps instead of trapping).
private func splitMix64(_ state: inout UInt64) -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
}

private func randomKey(_ state: inout UInt64) -> Int64 {
    // Keep keys positive and inside SQLite/Int64 range. SQLite INTEGER is a
    // signed 64-bit integer, so a full UInt64 would not always fit.
    Int64(splitMix64(&state) & 0x7FFF_FFFF_FFFF_FFFF)
}

private func ms(_ nanoseconds: UInt64) -> String {
    String(format: "%.1f ms", Double(nanoseconds) / 1_000_000)
}

private func printResult(_ timing: TimingResult, extra: String = "") {
    let suffix = extra.isEmpty ? "" : "  \(extra)"
    print("\(timing.label): \(ms(timing.nanoseconds))\(suffix)")
}

/// Executable entry point. `main() throws` lets errors propagate to the runtime,
/// which prints the error and exits non-zero. `CommandLine.arguments` is like
/// Python's `sys.argv` (element 0 is the executable path).
@main
struct GRDBSpike {
    static func main() throws {
        let args = CommandLine.arguments
        let dbPath: String
        if let flagIndex = args.firstIndex(of: "--db"), flagIndex + 1 < args.count {
            dbPath = args[flagIndex + 1]
        } else {
            dbPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("chidori-m0-grdb-\(ProcessInfo.processInfo.processIdentifier).sqlite")
                .path
        }
        let keepDB = args.contains("--keep")

        print("chidori M0 GRDB spike")
        print(EnvironmentInfo.current)
        print("Database: \(dbPath)")
        print("Rows: \(rowCount), folders: \(folderCount), page size: \(pageSize)")

        try? FileManager.default.removeItem(atPath: dbPath)
        for suffix in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: dbPath + suffix)
        }

        // `Configuration` carries SQLite pragmas and callbacks. `prepareDatabase`
        // runs on every new connection; the closure is a trailing closure.
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
            try db.execute(sql: "PRAGMA temp_store = MEMORY")
            try db.execute(sql: "PRAGMA cache_size = -262144") // 256 MiB page cache
        }
        let dbQueue = try DatabaseQueue(path: dbPath, configuration: config)
        try dbQueue.write { db in
            if try String.fetchOne(db, sql: "PRAGMA journal_mode")?.lowercased() != "wal" {
                try db.execute(sql: "PRAGMA journal_mode = WAL")
            }
            try db.execute(sql: """
                CREATE TABLE volumes (
                    id INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    root_path TEXT NOT NULL
                )
                """)
            try db.execute(sql: """
                CREATE TABLE folders (
                    id INTEGER PRIMARY KEY,
                    parent_id INTEGER REFERENCES folders(id),
                    display_name TEXT NOT NULL,
                    path_key TEXT NOT NULL UNIQUE
                )
                """)
            try db.execute(sql: """
                CREATE TABLE media_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    folder_id INTEGER NOT NULL REFERENCES folders(id),
                    kind TEXT NOT NULL,
                    display_name TEXT NOT NULL,
                    path_key TEXT NOT NULL,
                    filename_key TEXT NOT NULL,
                    random_key INTEGER NOT NULL,
                    capture_date INTEGER,
                    date_added INTEGER NOT NULL,
                    file_size INTEGER NOT NULL
                )
                """)
        }

        var rng: UInt64 = 0x2026_1220_0BAD_F00D
        let baseDate: Int64 = 1_700_000_000
        let totalFolderTime = try Bench.measure("insert+folders") { () -> Int in
            try dbQueue.write { db in
                try db.execute(sql: "INSERT INTO volumes (id, name, root_path) VALUES (1, 'nas', '/nas/root')")
                let folderStmt = try db.makeStatement(sql: "INSERT INTO folders (id, parent_id, display_name, path_key) VALUES (?, ?, ?, ?)")
                for folderID in Int64(1)...folderCount {
                    try folderStmt.execute(arguments: [
                        folderID,
                        folderID == 1 ? nil : 1,
                        "folder-\(folderID)",
                        "folder-\(folderID)",
                    ])
                }
                return Int(folderCount)
            }
        }
        printResult(totalFolderTime.timing, extra: "(\(totalFolderTime.value) folders)")

        // Bulk load in separate transactions of 100,000 rows. Each `db.write`
        // is atomic, so a crash never leaves a half-written batch. A prepared
        // statement (`makeStatement`) is reused for every row in the batch;
        // the SQL is parsed once instead of once per row.
        let insertStart = ContinuousClock.now
        let batchSize = 100_000
        var inserted = 0
        var batchTimings: [Double] = []
        while inserted < rowCount {
            let boundary = min(inserted + batchSize, rowCount)
            let batchStart = ContinuousClock.now
            try dbQueue.write { db in
                let stmt = try db.makeStatement(sql: """
                    INSERT INTO media_items
                        (folder_id, kind, display_name, path_key, filename_key, random_key, capture_date, date_added, file_size)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
                for index in inserted..<boundary {
                    // Folder 1 is the large folder; the rest spread the remaining rows.
                    let folderID: Int64
                    if index < largeFolderRows {
                        folderID = largeFolderID
                    } else {
                        let spread = index - largeFolderRows
                        let remaining = rowCount - largeFolderRows
                        let perFolder = max(1, remaining / Int(folderCount - 1))
                        folderID = 2 + Int64(spread / perFolder)
                    }
                    let name = "IMG_\(index).JPG"
                    let capture = Int64(index % 31_536_000) + baseDate
                    try stmt.execute(arguments: [
                        min(folderID, folderCount),
                        index % 23 == 0 ? "video" : "photo",
                        name,
                        "folder-\(min(folderID, folderCount))/\(name.lowercased())",
                        name.lowercased(),
                        randomKey(&rng),
                        capture,
                        baseDate + Int64(index % 86_400),
                        Int64(100_000 + (index * 7919) % 5_000_000),
                    ])
                }
            }
            let elapsed = batchStart.duration(to: ContinuousClock().now)
            let ns = UInt64(max(0, elapsed.components.seconds * 1_000_000_000 + elapsed.components.attoseconds / 1_000_000_000))
            batchTimings.append(Double(ns) / 1_000_000)
            inserted = boundary
        }
        let insertDuration = insertStart.duration(to: ContinuousClock().now)
        let insertNs = UInt64(max(0, insertDuration.components.seconds * 1_000_000_000 + insertDuration.components.attoseconds / 1_000_000_000))
        printResult(TimingResult(label: "insert media_items (\(rowCount) rows, \(batchSize)/batch)", nanoseconds: insertNs),
                    extra: String(format: "(%.1f s, %.0f rows/s, batches: %@)", Double(insertNs) / 1e9, Double(rowCount) / (Double(insertNs) / 1e9), batchTimings.map { String(format: "%.0f", $0) }.joined(separator: ",")))

        let indexStart = ContinuousClock.now
        try dbQueue.write { db in
            try db.execute(sql: "CREATE INDEX idx_media_folder_random ON media_items(folder_id, random_key, id)")
            try db.execute(sql: "CREATE INDEX idx_media_folder_filename ON media_items(folder_id, filename_key, id)")
            try db.execute(sql: "CREATE INDEX idx_media_folder_capture ON media_items(folder_id, capture_date, id)")
            try db.execute(sql: "CREATE INDEX idx_media_random ON media_items(random_key, id)")
            try db.execute(sql: "CREATE INDEX idx_media_filename ON media_items(filename_key, id)")
        }
        let indexDuration = indexStart.duration(to: ContinuousClock().now)
        let indexNs = UInt64(max(0, indexDuration.components.seconds * 1_000_000_000 + indexDuration.components.attoseconds / 1_000_000_000))
        printResult(TimingResult(label: "create secondary indexes", nanoseconds: indexNs))
        let analyze = try Bench.measure("ANALYZE") { try dbQueue.write { db in try db.execute(sql: "ANALYZE") } }
        printResult(analyze.timing)

        let dbSize = (try? FileManager.default.attributesOfItem(atPath: dbPath)[.size] as? NSNumber)?.int64Value ?? 0
        print("database size after indexes: \(String(format: "%.1f MB", Double(dbSize) / 1_000_000))")

        // `EXPLAIN QUERY PLAN` returns SQLite's chosen strategy for a query.
        // A covering index means SQLite answers from the index alone without
        // reading the full table row. `StatementArguments` is a variadic-ish
        // collection; the default `[]` makes `arguments` optional.
        func explain(_ label: String, _ sql: String, arguments: StatementArguments = []) throws {
            let rows = try dbQueue.read { db in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
            }
            print("PLAN \(label): " + rows.map { "\($0["detail"] ?? "")" }.joined(separator: " | "))
        }

        let randomPageSQL = "SELECT id FROM media_items ORDER BY random_key, id LIMIT ?"
        let folderFilenameSQL = "SELECT id FROM media_items WHERE folder_id = ? ORDER BY filename_key, id LIMIT ?"
        let folderRandomSQL = "SELECT id FROM media_items WHERE folder_id = ? ORDER BY random_key, id LIMIT ?"
        let folderCaptureSQL = "SELECT id FROM media_items WHERE folder_id = ? ORDER BY capture_date, id LIMIT ?"
        try explain("global random page", randomPageSQL, arguments: [pageSize])
        try explain("folder filename page", folderFilenameSQL, arguments: [largeFolderID, pageSize])
        try explain("folder random page", folderRandomSQL, arguments: [largeFolderID, pageSize])
        try explain("folder capture page", folderCaptureSQL, arguments: [largeFolderID, pageSize])

        // Timed queries. Each query runs three times; the median reduces noise
        // from OS scheduling. `dbQueue.read { ... }` opens a read transaction.
        // `@discardableResult` lets callers ignore the returned row count.
        @discardableResult
        func timedRows(_ label: String, _ sql: String, arguments: StatementArguments = []) throws -> Int {
            var timings: [TimingResult] = []
            var count = 0
            for _ in 0..<3 {
                let (rows, timing) = try Bench.measure(label) {
                    try dbQueue.read { db in
                        try Int64.fetchAll(db, sql: sql, arguments: arguments).count
                    }
                }
                count = rows
                timings.append(timing)
            }
            let sorted = timings.map(\.nanoseconds).sorted()
            printResult(TimingResult(label: label, nanoseconds: sorted[sorted.count / 2]), extra: "(median of 3, rows=\(count))")
            return count
        }

        try timedRows("global random page (LIMIT 5000)", randomPageSQL, arguments: [pageSize])
        try timedRows("big folder filename page (LIMIT 5000)", folderFilenameSQL, arguments: [largeFolderID, pageSize])
        try timedRows("big folder random page (LIMIT 5000)", folderRandomSQL, arguments: [largeFolderID, pageSize])
        try timedRows("big folder capture page (LIMIT 5000)", folderCaptureSQL, arguments: [largeFolderID, pageSize])
        try timedRows("typical folder filename page (LIMIT 5000)", folderFilenameSQL, arguments: [Int64(12345), pageSize])
        try timedRows("typical folder full snapshot", "SELECT id FROM media_items WHERE folder_id = ? ORDER BY filename_key, id", arguments: [Int64(12345)])
        try timedRows("big folder full snapshot (50k ids)", "SELECT id FROM media_items WHERE folder_id = ? ORDER BY random_key, id", arguments: [largeFolderID])

        // Jump-to-position: a deep OFFSET makes SQLite walk and discard every
        // earlier index entry. A keyset cursor remembers the last (random_key, id)
        // and resumes directly after it via the row-value comparison below.
        let offsetSQL = "SELECT id FROM media_items ORDER BY random_key, id LIMIT ? OFFSET ?"
        let deepOffset = 1_750_000
        try timedRows("deep OFFSET page (offset 1.75M, LIMIT 5000)", offsetSQL, arguments: [pageSize, deepOffset])
        let cursorRow = try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT random_key, id FROM media_items ORDER BY random_key, id LIMIT 1 OFFSET ?", arguments: [deepOffset])
        }
        if let cursorRow {
            let cursorKey: Int64 = cursorRow["random_key"]
            let cursorID: Int64 = cursorRow["id"]
            let keysetSQL = "SELECT id FROM media_items WHERE (random_key, id) > (?, ?) ORDER BY random_key, id LIMIT ?"
            try explain("keyset jump", keysetSQL, arguments: [cursorKey, cursorID, pageSize])
            try timedRows("keyset jump page (after 1.75M, LIMIT 5000)", keysetSQL, arguments: [cursorKey, cursorID, pageSize])
        }

        let countCheck = try dbQueue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM media_items") ?? 0 }
        print("row count check: \(countCheck)")

        if !keepDB {
            try? FileManager.default.removeItem(atPath: dbPath)
            for suffix in ["-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: dbPath + suffix)
            }
        } else {
            print("kept database at \(dbPath)")
        }
    }
}

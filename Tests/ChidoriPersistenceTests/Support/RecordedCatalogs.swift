import Foundation
import GRDB

/// Empty catalogs as each catalog number has them, recorded as SQL scripts in
/// `Catalog/RecordedCatalogs/catalog-v<number>.sql`.
///
/// They show when a migration that a release contains was edited by mistake: the
/// maintainer's catalog already ran the original, so it would silently differ
/// from what the code expects. A new migration adds a file. Once a release has
/// that catalog number, the file never changes again.
enum RecordedCatalogs {
    /// `Bundle.module` is the folder in which SwiftPM puts a target's resources.
    static func sql(catalogNumber: Int) throws -> String {
        let url = Bundle.module.resourceURL!
            .appendingPathComponent("RecordedCatalogs/catalog-v\(catalogNumber).sql")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The rows that a released migration left behind, as `rows` writes them, recorded as
    /// `Catalog/RecordedCatalogs/catalog-v<number>-rows.txt`.
    static func rows(catalogNumber: Int) throws -> String {
        let url = Bundle.module.resourceURL!
            .appendingPathComponent("RecordedCatalogs/catalog-v\(catalogNumber)-rows.txt")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Writes down the content of a catalog: every row of every table on a line of its
    /// own, with every column, as SQL would write the value. So `NULL` isn't `''`, and
    /// bytes are `X'…'`.
    ///
    /// Text that isn't printable ASCII is written as its bytes. Swift finds "é" equal to
    /// "e" with a combining accent, and an invisible character can't be seen in a file.
    static func rows(_ db: Database) throws -> String {
        let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
        return try tables.flatMap { table in
            let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_table_info(?) ORDER BY cid", arguments: [table])
            let values = columns.map { "quote(\($0)), iif(typeof(\($0)) = 'text', CAST(\($0) AS BLOB), NULL)" }
            // The key of each table is in its first one or two columns.
            let key = columns.prefix(2).joined(separator: ", ")
            let sql = "SELECT \(values.joined(separator: ", ")) FROM \(table) ORDER BY \(key)"
            return try Row.fetchAll(db, sql: sql).map { row in
                let fields = columns.enumerated().map { index, column in
                    if let text = row[2 * index + 1] as Data?, !text.allSatisfy((0x20...0x7E).contains) {
                        return "\(column)=text X'\(text.map { String(format: "%02X", $0) }.joined())'"
                    }
                    return "\(column)=\(row[2 * index] as String)"
                }
                return "\(table): \(fields.joined(separator: ", "))\n"
            }
        }.joined()
    }

    /// Writes down a catalog without its content: all tables, indexes and
    /// triggers in the order they were made, then the migrations it ran.
    static func record(_ db: Database) throws -> String {
        // SQLite makes the objects without SQL, and those called sqlite_, itself.
        let objects = try String.fetchAll(db, sql: """
            SELECT sql FROM sqlite_master
            WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
            ORDER BY rowid
            """)
        let migrations = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY rowid")
        let inserts = migrations.map { "INSERT INTO grdb_migrations (identifier) VALUES ('\($0)')" }
        return (objects + inserts).map { $0 + ";\n" }.joined(separator: "\n")
    }
}

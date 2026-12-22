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

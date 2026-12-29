import Foundation

/// Damage to a catalog that SQLite's `quick_check` doesn't notice. The catalog still opens, and
/// most of it works.
public enum HiddenDamage: String, CaseIterable, Sendable {
    /// Browsing reads the labels of photos from an index alone. This one has none of some new labels.
    case indexWithoutNewLabels
    case keywordOfAPhotoThatIsNotThere

    private static let index = "idx_media_items_shuffle"

    /// - Parameter path: Where the catalog is. It needs a photo, and may be open.
    public func happen(toCatalogAt path: String) throws {
        switch self {
        case .indexWithoutNewLabels:
            // `sqlite_schema` lists everything in the file and where it begins. SQLite doesn't keep
            // up an index that isn't in the list. `RESET` makes it read the list again.
            try Self.run("""
                CREATE TEMP TABLE left_out AS SELECT * FROM sqlite_schema WHERE name = '\(Self.index)';
                PRAGMA writable_schema = ON;
                DELETE FROM sqlite_schema WHERE name = '\(Self.index)';
                PRAGMA writable_schema = RESET;
                UPDATE media_items SET color_label = 'yellow' WHERE id <= 10;
                PRAGMA writable_schema = ON;
                INSERT INTO sqlite_schema SELECT * FROM left_out;
                PRAGMA writable_schema = RESET
                """, inCatalogAt: path)
        case .keywordOfAPhotoThatIsNotThere:
            // SQLite checks foreign keys only for those who ask for it, as chidori does.
            try Self.run("""
                PRAGMA foreign_keys = OFF;
                INSERT INTO keywords (id, name, canonical_name) VALUES (1000, 'Sea', 'sea');
                INSERT INTO media_item_keywords (item_id, keyword_id) VALUES (1000000, 1000)
                """, inCatalogAt: path)
        }
    }

    /// As somebody can by hand, in the same file.
    public func repair(catalogAt path: String) throws {
        let repair = switch self {
        case .indexWithoutNewLabels: "REINDEX \(Self.index)"
        case .keywordOfAPhotoThatIsNotThere: "DELETE FROM media_item_keywords WHERE item_id = 1000000"
        }
        try Self.run(repair, inCatalogAt: path)
    }

    /// With the `sqlite3` of macOS: within an app, its SQLite refuses changes to `sqlite_schema`, and
    /// Swift can't call the function that allows them.
    private static func run(_ sql: String, inCatalogAt path: String) throws {
        let (sqlite, input, output) = (Process(), Pipe(), Pipe())
        sqlite.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        sqlite.arguments = ["-init", "/dev/null", "-batch", "-bail", path]
        (sqlite.standardInput, sqlite.standardOutput, sqlite.standardError) = (input, output, output)
        try sqlite.run()
        try input.fileHandleForWriting.write(contentsOf: Data(".dbconfig defensive off\n\(sql);\n".utf8))
        try input.fileHandleForWriting.close()
        let said = try output.fileHandleForReading.readToEnd() ?? Data()
        sqlite.waitUntilExit()
        guard sqlite.terminationStatus == 0 else {
            throw Failure(message: String(decoding: said, as: UTF8.self))
        }
    }

    private struct Failure: Error {
        let message: String
    }
}

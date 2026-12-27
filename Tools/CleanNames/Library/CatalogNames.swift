import ChidoriDomain
import Foundation
import GRDB

/// What new names change in a catalog, besides the names.
struct ChangedCatalog: Codable, Equatable {
    /// A smart collection with a text that is looked for in paths, which finds other photos now.
    struct Collection: Codable, Equatable {
        let name: String
        let text: String
        let gained: Int
        let lost: Int
    }

    var items = 0
    var folders = 0
    /// Items whose path is another one now, with all in folders that got a new name. The path is a part of the key of a
    /// thumbnail, so theirs are made again.
    var itemsWithNewPath = 0
    var collections: [Collection] = []
}

/// Gives items and folders their new names. The caller begins and ends the transaction.
///
/// An item only has its own name, and the path of its folder comes from the folder. So a folder's new name changes the
/// paths of the folders in it, and no item. Nothing else in the catalog has a name of a file in it: labels, keywords,
/// index jobs and the rules about folders have numbers, and those stay.
func rename(_ changes: [CatalogChange], in db: Database) throws -> ChangedCatalog {
    var result = ChangedCatalog()
    // Only in this connection, so it doesn't get into the file.
    try db.execute(sql: """
        CREATE TEMP TABLE changed_folders (id INTEGER PRIMARY KEY);
        CREATE TEMP TABLE changed_items (id INTEGER PRIMARY KEY);
        """)
    defer { try? db.execute(sql: "DROP TABLE temp.changed_folders; DROP TABLE temp.changed_items; DROP TABLE IF EXISTS temp.moved") }
    for change in changes {
        switch change.target {
        case .item(let id): try db.execute(sql: "INSERT INTO temp.changed_items VALUES (?)", arguments: [id])
        case .folder(let id): try db.execute(sql: "INSERT INTO temp.changed_folders VALUES (?)", arguments: [id])
        }
    }
    // Rules look at the path below the root folder, with a slash before each name (`SmartCollectionQuery`).
    try db.execute(sql: """
        CREATE TEMP TABLE moved AS
        WITH RECURSIVE inside(id) AS (
            SELECT id FROM temp.changed_folders
            UNION SELECT folders.id FROM inside JOIN main.folders ON folders.parent_id = inside.id
        )
        SELECT id, NULL AS old, NULL AS new FROM main.media_items WHERE folder_id IN (SELECT id FROM inside)
        UNION SELECT id, NULL, NULL FROM temp.changed_items;
        CREATE UNIQUE INDEX temp.moved_id ON moved (id);
        """)
    func notePaths(as column: String) throws {
        try db.execute(sql: """
            UPDATE temp.moved SET \(column) = (
                SELECT substr(folders.canonical_key, (SELECT length(canonical_key) + 1 FROM main.folders WHERE parent_id IS NULL))
                    || '/' || media_items.canonical_name
                FROM main.media_items JOIN main.folders ON folders.id = media_items.folder_id WHERE media_items.id = moved.id
            )
            """)
    }

    try notePaths(as: "old")
    for change in changes {
        let name = try RelativePath(change.new)
        switch change.target {
        case .item(let id):
            try db.execute(
                sql: "UPDATE media_items SET display_name = ?, canonical_name = ? WHERE id = ? AND display_name = ?",
                arguments: [name.displayPath, name.canonicalKey, id, change.old])
            result.items += 1
        case .folder(let id):
            try db.execute(sql: "UPDATE folders SET display_name = ? WHERE id = ? AND display_name = ?", arguments: [name.displayPath, id, change.old])
            result.folders += 1
        }
        // Such as after somebody has changed the copy.
        guard db.changesCount == 1 else { throw NamesRefusal.catalogDiffers }
    }
    let paths = try Row.fetchAll(db, sql: """
        WITH RECURSIVE below(id, path, is_changed) AS (
            SELECT id, display_path, 0 FROM folders WHERE parent_id IS NULL
            UNION ALL
            SELECT folders.id, below.path || '/' || folders.display_name, below.is_changed OR folders.id IN (SELECT id FROM temp.changed_folders)
            FROM folders JOIN below ON folders.parent_id = below.id
        )
        SELECT id, path FROM below WHERE is_changed
        """)
    for row in paths {
        let path = try RelativePath(row["path"])
        try db.execute(
            sql: "UPDATE folders SET display_path = ?, canonical_key = ? WHERE id = ?",
            arguments: [path.displayPath, path.canonicalKey, row["id"] as Int64])
    }
    try notePaths(as: "new")

    result.itemsWithNewPath = try Int.fetchOne(db, sql: "SELECT count(*) FROM temp.moved WHERE old <> new") ?? 0
    // One rule can be in a collection more than once.
    for row in try Row.fetchAll(db, sql: """
        SELECT DISTINCT collections.id, collections.name, rules.atom FROM smart_collections AS collections, json_tree(collections.rules) AS rules
        WHERE rules.key = 'pathContains' ORDER BY collections.id, rules.atom
        """) {
        guard let text = PathText(row[2]) else { continue }
        let (gained, lost) = try Row.fetchOne(db, sql: """
            SELECT ifnull(sum(instr(new, ?1) > 0 AND instr(old, ?1) = 0), 0), ifnull(sum(instr(old, ?1) > 0 AND instr(new, ?1) = 0), 0) FROM temp.moved
            """, arguments: [text.canonicalText]).map { ($0[0] as Int, $0[1] as Int) } ?? (0, 0)
        if gained + lost > 0 { result.collections.append(.init(name: row[1], text: text.text, gained: gained, lost: lost)) }
    }
    return result
}

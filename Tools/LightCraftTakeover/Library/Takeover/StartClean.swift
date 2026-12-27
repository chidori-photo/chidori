import ChidoriDomain
import ChidoriPersistence
import GRDB

/// Removes from the copy of the catalog what the maintainer added while he tried things out, and
/// returns what that was (#470). Only if he asks for it, because it would also remove real work.
///
/// What indexing found stays, and so do his names for the color labels. The IDs of what is removed
/// aren't used again, so nothing in chidori's settings can mean something else afterwards.
func startClean(_ catalog: CatalogDatabase, _ copy: DatabaseQueue) throws -> TakeoverReport.Removed {
    var removed = TakeoverReport.Removed()
    let keywords = try catalog.keywordTree(), collections = try catalog.collectionTree()
    func path(of folderID: Int64?) -> [String] {
        guard let folder = collections.folders.first(where: { $0.id == folderID }) else { return [] }
        return path(of: folder.parentID) + [folder.name?.text ?? "?"]
    }
    removed.collections = collections.collections.map { path(of: $0.folderID) + [$0.name?.text ?? "?"] }
    removed.collectionFolders = collections.folders.map { path(of: $0.id) }
    try copy.write { db in
        let photos = try Row.fetchAll(db, sql: "SELECT keyword_id, count(*) FROM media_item_keywords GROUP BY 1")
            .reduce(into: [Int64: Int]()) { $0[$1[0]] = $1[1] }
        removed.keywords = keywords.keywords.map { .init(path: keywords.path(of: $0.id).map(\.name.text), photos: photos[$0.id] ?? 0) }
            .sorted { $0.path.lexicographicallyPrecedes($1.path) }
        removed.folderLabels = try Row.fetchAll(
            db, sql: "SELECT display_path, color_label FROM folders WHERE color_label IS NOT NULL ORDER BY canonical_key")
            .map { .init(path: $0[0], label: $0[1]) }
        removed.labels = try Row.fetchAll(
            db, sql: "SELECT color_label, count(*) FROM media_items WHERE color_label IS NOT NULL GROUP BY 1")
            .reduce(into: [:]) { $0[$1[0]] = $1[1] }
        removed.rejected = try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE rating < 0") ?? 0
        removed.starred = try Int.fetchOne(db, sql: "SELECT count(*) FROM media_items WHERE rating > 0") ?? 0

        /// Again and again, because the catalog refuses to delete one that another still needs.
        func deleteAll(_ sql: String) throws {
            repeat { try db.execute(sql: sql) } while db.changesCount > 0
        }
        try deleteAll("DELETE FROM smart_collections WHERE id NOT IN (SELECT used_id FROM smart_collection_uses)")
        try deleteAll("DELETE FROM collection_folders WHERE id NOT IN (SELECT parent_id FROM collection_folders WHERE parent_id IS NOT NULL)")
        try db.execute(sql: "DELETE FROM media_item_keywords")
        try deleteAll("DELETE FROM keywords WHERE id NOT IN (SELECT parent_id FROM keywords WHERE parent_id IS NOT NULL)")
        try db.execute(sql: """
            UPDATE media_items SET color_label = NULL WHERE color_label IS NOT NULL;
            UPDATE media_items SET rating = 0 WHERE rating <> 0;
            UPDATE folders SET color_label = NULL WHERE color_label IS NOT NULL
            """)
    }
    return removed
}

/// Makes the date of import Date Added. chidori itself never changes that date, so it has no function
/// for it, and nothing is lost if a later run does it again.
///
/// - Returns: How many photos had another date.
func setDatesAdded(
    _ dates: [(itemID: Int64, imported: Int64)], _ copy: DatabaseQueue, _ progress: () throws -> Void
) throws -> Int {
    var changed = 0
    for start in stride(from: 0, to: dates.count, by: 50_000) {
        try copy.write { db in
            let update = try db.makeStatement(sql: "UPDATE media_items SET date_added = ?1 WHERE id = ?2 AND date_added <> ?1")
            for date in dates[start..<min(start + 50_000, dates.count)] {
                // chidori has milliseconds.
                try update.execute(arguments: [date.imported * 1_000, date.itemID])
                changed += db.changesCount
            }
        }
        try progress()
    }
    return changed
}

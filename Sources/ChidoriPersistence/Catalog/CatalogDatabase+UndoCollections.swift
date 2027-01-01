import GRDB
import ChidoriDomain
import ChidoriServices

/// Undoing changes to smart collections and their folders (decision 0023, section 5).
/// `CollectionTree.checkUndo` decides whether that fits.
extension CatalogDatabase {
    /// Undoes all of it, or says why not (`UndoneChange.refusal`). Then nothing is written.
    static func undo(_ db: Database, _ change: CollectionChange) throws -> UndoneChange {
        let (tree, uses) = (try fetchCollectionTree(db), try fetchUses(db))
        let current = try change.records.compactMap { try findRecord(db, of: $0.entry) }
        do {
            try tree.checkUndo(of: change, current: current, uses: uses)
        } catch let refusal as CatalogError {
            let record = change.record
            return UndoneChange(
                change: .collections(.changed(from: record, to: record)), leftOutCount: 0, refusal: refusal)
        }
        switch change {
        case .added: try delete(db, change.records)
        case .changed(let before, _): try restore(db, before)
        case .deleted: try change.records.forEach { try insert(db, $0) }
        }
        return UndoneChange(change: .collections(change.inverse), leftOutCount: 0)
    }

    private static func findRecord(_ db: Database, of entry: CollectionEntry) throws -> CollectionRecord? {
        do {
            return entry.isFolder ? try fetchFolderRecord(db, id: entry.id) : try fetchCollectionRecord(db, id: entry.id)
        } catch CatalogError.collectionFolderNotFound, CatalogError.smartCollectionNotFound {
            return nil
        }
    }

    // `CAST` makes text of the bytes again without looking at them.

    private static func restore(_ db: Database, _ record: CollectionRecord) throws {
        let entry = record.entry
        if entry.isFolder {
            try db.execute(sql: """
                UPDATE collection_folders SET parent_id = ?, name = CAST(? AS TEXT), canonical_name = CAST(? AS TEXT) WHERE id = ?
                """, arguments: [entry.folderID, record.storedName, record.storedComparedName, entry.id])
        } else {
            try db.execute(sql: """
                UPDATE smart_collections
                SET folder_id = ?, name = CAST(? AS TEXT), canonical_name = CAST(? AS TEXT), rules = CAST(? AS TEXT) WHERE id = ?
                """, arguments: [
                    entry.folderID, record.storedName, record.storedComparedName, record.storedRules, entry.id,
                ])
        }
    }

    private static func insert(_ db: Database, _ record: CollectionRecord) throws {
        let entry = record.entry
        if entry.isFolder {
            try db.execute(sql: """
                INSERT INTO collection_folders (id, parent_id, name, canonical_name) VALUES (?, ?, CAST(? AS TEXT), CAST(? AS TEXT))
                """, arguments: [entry.id, entry.folderID, record.storedName, record.storedComparedName])
        } else {
            try db.execute(sql: """
                INSERT INTO smart_collections (id, folder_id, name, canonical_name, rules)
                VALUES (?, ?, CAST(? AS TEXT), CAST(? AS TEXT), CAST(? AS TEXT))
                """, arguments: [
                    entry.id, entry.folderID, record.storedName, record.storedComparedName, record.storedRules,
                ])
        }
    }
}

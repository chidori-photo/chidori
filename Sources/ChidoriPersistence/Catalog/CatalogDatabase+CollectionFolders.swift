import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folders for smart collections (decision 0023, section 7). `CollectionTree` decides what is
/// allowed. Each change reads it in its own transaction, so nothing can come in between.
extension CatalogDatabase {
    public func collectionTree() throws -> CollectionTree {
        try readCatalog { try Self.fetchCollectionTree($0) }
    }

    public func createCollectionFolder(
        named name: CollectionName, inFolder parentID: Int64?
    ) throws -> CollectionFolder {
        try writeSmartCollections { db in
            try Self.fetchCollectionTree(db).checkNew(name, inFolder: parentID)
            try db.execute(
                sql: "INSERT INTO collection_folders (parent_id, name, canonical_name) VALUES (?, ?, ?)",
                arguments: [parentID, name.text, name.canonicalText])
            return CollectionFolder(id: db.lastInsertedRowID, parentID: parentID, name: name)
        }
    }

    public func renameCollectionFolder(_ id: Int64, to name: CollectionName) throws {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            try tree.checkRename(of: .folder(tree.folder(id: id)), to: name)
            try db.execute(
                sql: "UPDATE collection_folders SET name = ?, canonical_name = ? WHERE id = ?",
                arguments: [name.text, name.canonicalText, id])
        }
    }

    public func moveCollectionFolder(_ id: Int64, toFolder parentID: Int64?) throws {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            try tree.checkMove(of: .folder(tree.folder(id: id)), toFolder: parentID)
            try db.execute(sql: "UPDATE collection_folders SET parent_id = ? WHERE id = ?", arguments: [parentID, id])
        }
    }

    public func deleteCollectionFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws {
        try writeSmartCollections { db in
            let order = try Self.fetchCollectionTree(db)
                .deletionOrder(of: id, expecting: contents, uses: Self.fetchUses(db))
            // One after the other: SQLite refuses to delete what something left still needs,
            // also within one statement.
            for id in order.collectionIDs {
                try db.execute(sql: "DELETE FROM smart_collections WHERE id = ?", arguments: [id])
            }
            for id in order.folderIDs {
                try db.execute(sql: "DELETE FROM collection_folders WHERE id = ?", arguments: [id])
            }
        }
    }

    static func fetchCollectionTree(_ db: Database) throws -> CollectionTree {
        var comparedNames: [CollectionEntry: String] = [:]
        let folders = try Row.fetchAll(
            db, sql: "SELECT id, parent_id, CAST(name AS BLOB), canonical_name FROM collection_folders ORDER BY id"
        ).map { row in
            let folder = CollectionFolder(id: row[0], parentID: row[1], name: decodeCollectionName(row[2]))
            comparedNames[.folder(folder)] = row[3]
            return folder
        }
        let collections = try Row.fetchAll(
            db, sql: "SELECT \(referenceColumns), canonical_name FROM smart_collections ORDER BY id"
        ).map { row in
            let collection = decodeReference(row)
            comparedNames[.collection(collection)] = row[3]
            return collection
        }
        return try CollectionTree(folders: folders, collections: collections, comparedNames: comparedNames)
    }
}

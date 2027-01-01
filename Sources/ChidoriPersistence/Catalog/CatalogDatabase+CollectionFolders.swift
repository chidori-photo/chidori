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
    ) throws -> CollectionChange {
        try writeSmartCollections { db in
            try Self.fetchCollectionTree(db).checkNew(name, inFolder: parentID)
            try db.execute(
                sql: "INSERT INTO collection_folders (parent_id, name, canonical_name) VALUES (?, ?, ?)",
                arguments: [parentID, name.text, name.canonicalText])
            return .added(try Self.fetchFolderRecord(db, id: db.lastInsertedRowID))
        }
    }

    @discardableResult
    public func renameCollectionFolder(_ id: Int64, to name: CollectionName) throws -> CollectionChange {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            let before = try Self.fetchFolderRecord(db, id: id)
            try tree.checkRename(of: before.entry, to: name)
            try db.execute(
                sql: "UPDATE collection_folders SET name = ?, canonical_name = ? WHERE id = ?",
                arguments: [name.text, name.canonicalText, id])
            return .changed(from: before, to: try Self.fetchFolderRecord(db, id: id))
        }
    }

    @discardableResult
    public func moveCollectionFolder(_ id: Int64, toFolder parentID: Int64?) throws -> CollectionChange {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            let before = try Self.fetchFolderRecord(db, id: id)
            try tree.checkMove(of: before.entry, toFolder: parentID)
            try db.execute(sql: "UPDATE collection_folders SET parent_id = ? WHERE id = ?", arguments: [parentID, id])
            return .changed(from: before, to: try Self.fetchFolderRecord(db, id: id))
        }
    }

    @discardableResult
    public func deleteCollectionFolder(
        _ id: Int64, expecting contents: CollectionFolderContents
    ) throws -> CollectionChange {
        try writeSmartCollections { db in
            let order = try Self.fetchCollectionTree(db)
                .deletionOrder(of: id, expecting: contents, uses: Self.fetchUses(db))
            // The folder itself is the last one to go.
            let inside = try order.folderIDs.dropLast().reversed().map { try Self.fetchFolderRecord(db, id: $0) }
                + order.collectionIDs.reversed().map { try Self.fetchCollectionRecord(db, id: $0) }
            let folder = try Self.fetchFolderRecord(db, id: id)
            try Self.delete(db, [folder] + inside)
            return .deleted(folder, inside: inside)
        }
    }

    /// Deletes these from the last one to the first.
    ///
    /// One after the other: SQLite refuses to delete what something left still needs, also within
    /// one statement.
    static func delete(_ db: Database, _ records: [CollectionRecord]) throws {
        for entry in records.reversed().map(\.entry) {
            try db.execute(
                sql: "DELETE FROM \(entry.isFolder ? "collection_folders" : "smart_collections") WHERE id = ?",
                arguments: [entry.id])
        }
    }

    /// - Throws: `CatalogError.collectionFolderNotFound`.
    static func fetchFolderRecord(_ db: Database, id: Int64) throws -> CollectionRecord {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT id, parent_id, CAST(name AS BLOB), CAST(canonical_name AS BLOB)
            FROM collection_folders WHERE id = ?
            """, arguments: [id]
        ) else { throw CatalogError.collectionFolderNotFound(id) }
        return CollectionRecord(
            .folder(CollectionFolder(id: id, parentID: row[1], name: decodeCollectionName(row[2]))),
            storedName: row[2], storedComparedName: row[3])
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

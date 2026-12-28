import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Saving and reading smart collections (decision 0023).
extension CatalogDatabase: SmartCollectionCatalog {
    public func smartCollections() throws -> [CollectionReference] {
        try readSmartCollections { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.referenceColumns) FROM smart_collections ORDER BY id")
                .map(Self.decodeReference)
        }
    }

    public func smartCollection(id: Int64) throws -> SmartCollection {
        try readSmartCollections { try Self.fetchSmartCollection($0, id: id) }
    }

    public func collectionUses() throws -> CollectionUses {
        try readSmartCollections(Self.fetchUses)
    }

    public func createSmartCollection(
        named name: CollectionName, rules: RuleTree, inFolder folderID: Int64?
    ) throws -> SmartCollection {
        try writeSmartCollections { db in
            // Nothing can use a collection that isn't there yet, so there is no loop.
            try Self.requireTargets(db, of: rules)
            try Self.fetchCollectionTree(db).checkNew(name, inFolder: folderID)
            try db.execute(
                sql: "INSERT INTO smart_collections (folder_id, name, canonical_name, rules) VALUES (?, ?, ?, ?)",
                arguments: [folderID, name.text, name.canonicalText, try StoredRule.text(of: rules)])
            return SmartCollection(id: db.lastInsertedRowID, folderID: folderID, name: name, rules: rules)
        }
    }

    public func moveSmartCollection(_ id: Int64, toFolder folderID: Int64?) throws {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            try tree.checkMove(of: .collection(tree.collection(id: id)), toFolder: folderID)
            try db.execute(sql: "UPDATE smart_collections SET folder_id = ? WHERE id = ?", arguments: [folderID, id])
        }
    }

    public func renameSmartCollection(_ id: Int64, to name: CollectionName) throws {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            try tree.checkRename(of: .collection(tree.collection(id: id)), to: name)
            try db.execute(
                sql: "UPDATE smart_collections SET name = ?, canonical_name = ? WHERE id = ?",
                arguments: [name.text, name.canonicalText, id])
        }
    }

    public func setRules(_ rules: RuleTree, ofSmartCollection id: Int64) throws {
        try writeSmartCollections { try Self.setRules($0, rules, of: id) }
    }

    private static func setRules(_ db: Database, _ rules: RuleTree, of id: Int64) throws {
        _ = try fetchReference(db, id: id)
        try requireTargets(db, of: rules)
        // The trigger `check_new_smart_collection_use` refuses it too, but can't say
        // which collections are on the way.
        try requireNoLoop(db, of: rules, for: id, in: fetchUses(db))
        try db.execute(
            sql: "UPDATE smart_collections SET rules = ? WHERE id = ?",
            arguments: [try StoredRule.text(of: rules), id])
    }

    public func changeSmartCollection(
        _ id: Int64, to name: CollectionName, movingTo destination: CollectionDestination?, rules: RuleTree
    ) throws -> SmartCollection {
        try writeSmartCollections { db in
            let tree = try Self.fetchCollectionTree(db)
            let collection = try tree.collection(id: id)
            let folderID = destination.map(\.folderID) ?? collection.folderID
            try tree.checkChange(of: .collection(collection), to: name, inFolder: folderID)
            // Both at once, because the new name can be taken in the old folder.
            try db.execute(
                sql: "UPDATE smart_collections SET folder_id = ?, name = ?, canonical_name = ? WHERE id = ?",
                arguments: [folderID, name.text, name.canonicalText, id])
            try Self.setRules(db, rules, of: id)
            return try Self.fetchSmartCollection(db, id: id)
        }
    }

    public func deleteSmartCollection(_ id: Int64) throws {
        try writeSmartCollections { db in
            _ = try Self.fetchReference(db, id: id)
            let users = try Row.fetchAll(db, sql: """
                SELECT \(Self.referenceColumns)
                FROM smart_collection_uses AS uses
                JOIN smart_collections AS collections ON collections.id = uses.collection_id
                WHERE uses.used_id = ? ORDER BY collections.id
                """, arguments: [id]).map(Self.decodeReference)
            guard users.isEmpty else { throw CatalogError.smartCollectionInUse(by: users) }
            try db.execute(sql: "DELETE FROM smart_collections WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Helpers

    static func fetchSmartCollection(_ db: Database, id: Int64) throws -> SmartCollection {
        // `octet_length` counts the bytes without reading them, unlike `length`. So a text that
        // is too long never gets into memory, and is NULL here.
        guard let row = try Row.fetchOne(db, sql: """
            SELECT \(referenceColumns), iif(octet_length(rules) <= ?, rules, NULL)
            FROM smart_collections WHERE id = ?
            """, arguments: [StoredRule.maxTextLength, id]
        ) else { throw CatalogError.smartCollectionNotFound(id) }
        let reference = decodeReference(row)
        guard let name = reference.name, let text: String = row[3],
              let rules = try? StoredRule.rules(in: text) else {
            throw CatalogError.unreadableSmartCollection(reference)
        }
        // Triggers keep both the same. If they aren't, something else wrote the catalog.
        let used = try Set(Int64.fetchAll(
            db, sql: "SELECT used_id FROM smart_collection_uses WHERE collection_id = ?", arguments: [id]))
        guard used == rules.usedCollectionIDs else { throw CatalogError.invalidStoredData }
        return SmartCollection(id: id, folderID: reference.folderID, name: name, rules: rules)
    }

    static func fetchReference(_ db: Database, id: Int64) throws -> CollectionReference {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT \(referenceColumns) FROM smart_collections WHERE id = ?", arguments: [id]
        ) else { throw CatalogError.smartCollectionNotFound(id) }
        return decodeReference(row)
    }

    static func fetchUses(_ db: Database) throws -> CollectionUses {
        var usedIDs: [Int64: Set<Int64>] = [:]
        let rows = try Row.fetchCursor(db, sql: "SELECT collection_id, used_id FROM smart_collection_uses")
        while let row = try rows.next() {
            usedIDs[row[0], default: []].insert(row[1])
        }
        return CollectionUses(usedIDs)
    }

    /// What `decodeReference` reads. The name comes as bytes, because GRDB replaces those that
    /// aren't valid UTF-8 when it makes a `String`, and nobody would notice.
    static let referenceColumns = "id, folder_id, CAST(name AS BLOB)"

    /// Reads a row that starts with `referenceColumns`.
    static func decodeReference(_ row: Row) -> CollectionReference {
        CollectionReference(id: row[0], folderID: row[1], name: decodeCollectionName(row[2]))
    }

    /// Nil instead of an error for a name that chidori didn't write, because that would hide
    /// everything else in the list.
    static func decodeCollectionName(_ stored: Data) -> CollectionName? {
        let name = try? CollectionName(String(decoding: stored, as: UTF8.self))
        return name?.text.utf8.elementsEqual(stored) == true ? name : nil
    }

    static func requireNoLoop(_ db: Database, of rules: RuleTree, for id: Int64, in uses: CollectionUses) throws {
        if let loop = uses.loop(from: id, using: rules.usedCollectionIDs) {
            throw CatalogError.smartCollectionLoop(try loop.map { try fetchReference(db, id: $0) })
        }
    }

    static func requireTargets(_ db: Database, of rules: RuleTree) throws {
        for target in rules.targets {
            switch target {
            case .keyword(let id): try requireKeyword(db, id)
            case .folder(let id): try requireFolder(db, id)
            case .collection(let id): _ = try fetchReference(db, id: id)
            }
        }
    }

    func readSmartCollections<Value>(_ body: (Database) throws -> Value) throws -> Value {
        do {
            return try dbQueue.read(body)
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Runs one change by the user. If it throws, GRDB undoes everything it wrote.
    func writeSmartCollections<Value>(_ body: (Database) throws -> Value) throws -> Value {
        do {
            return try dbQueue.write { db in
                noteWork(db)
                return try body(db)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}

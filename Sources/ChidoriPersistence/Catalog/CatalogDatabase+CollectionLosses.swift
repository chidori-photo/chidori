import GRDB
import ChidoriDomain
import ChidoriServices

/// Which smart collections find fewer photos because folders have new names. Only rules about the path can
/// tell, so only the renamed folders are counted, and only for collections with a text that a new name can
/// matter to. Each of the others finds the same before and after (decision 0017 says what counting costs).
extension CatalogDatabase: CollectionLossCatalog {
    public func collectionLosses(of renames: [FolderRenames]) async throws -> CollectionLosses {
        guard renames.contains(where: { !$0.changes.isEmpty }) else { return CollectionLosses() }
        // As for `itemIDs(inSmartCollection:)`: canceling the task interrupts SQLite.
        return try await readInterruptibly { db in
            // Rules look at the part of a path after the root folder's.
            let root = try String.fetchOne(db, sql: "SELECT canonical_key FROM folders WHERE parent_id IS NULL") ?? ""
            func belowRoot(_ path: RelativePath) -> String {
                String(Substring(path.canonicalKey.utf8.dropFirst(root.utf8.count)))
            }
            // Mostly all collections have the same names to be counted with.
            var known: [[FolderPathChange]: [RenamedFolder]] = [:]
            var count = CollectionLossCount()
            let ids = try Int64.fetchAll(db, sql: "SELECT id FROM smart_collections ORDER BY canonical_name, id")
            for id in ids {
                guard let changes = renames.changes(for: id) else { continue }
                let folders = try known[changes] ?? Self.renamedFolders(db, changes)
                known[changes] = folders
                do {
                    let collections = try Self.queryAndCollections(db, forSmartCollection: id).collections
                    guard let opened = collections.last else { continue }
                    for folder in folders {
                        // One step ends with the path that the next one starts with.
                        var numbers: [RelativePath: Int] = [:]
                        func found(at path: RelativePath) throws -> Int {
                            if let number = numbers[path] { return number }
                            let query = SmartCollectionQuery(collections, renamedFolder: (folder.id, path))
                            let (sql, arguments) = query.statement(
                                selecting: "COUNT(*) FILTER (WHERE items.is_missing = 0 "
                                    + "AND items.kind <> 'unsupported')",
                                columns: ["is_missing", "kind"], inFolders: folder.withInside)
                            let number = try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0
                            numbers[path] = number
                            return number
                        }
                        // A step whose new name no text can be about finds the same before and after it.
                        for step in folder.steps {
                            let names = [belowRoot(step.name.from), belowRoot(step.name.to)]
                            guard collections.contains(where: { $0.rules.hasPathRule(aboutFoldersAt: names) }) else {
                                continue
                            }
                            count.add(
                                opened.reference, in: step.name.folderID,
                                before: try found(at: step.from), after: try found(at: step.to))
                        }
                    }
                } catch is CatalogError {
                    // Opening it says what is wrong with it.
                }
            }
            return count.losses
        }
    }

    /// A renamed folder whose photos are counted.
    private struct RenamedFolder {
        let id: Int64
        /// It and the folders inside it, without those that have a new name of their own.
        let withInside: [Int64]
        let steps: [FolderRenameStep]
    }

    private static func renamedFolders(_ db: Database, _ changes: [FolderPathChange]) throws -> [RenamedFolder] {
        // A name that only differs in case or Unicode form changes no rule.
        let changes = changes.filter { $0.from.canonicalKey != $0.to.canonicalKey }
        let renamed = "[\(changes.map { String($0.folderID) }.joined(separator: ","))]"
        return try changes.map { change in
            let withInside = try Int64.fetchAll(db, sql: """
                WITH RECURSIVE inside(id) AS (
                    SELECT id FROM folders WHERE id = ?1
                    UNION
                    SELECT folders.id FROM inside CROSS JOIN folders ON folders.parent_id = inside.id
                    WHERE folders.id NOT IN (SELECT value FROM json_each(?2))
                )
                SELECT id FROM inside
                """, arguments: [change.folderID, renamed])
            return RenamedFolder(id: change.folderID, withInside: withInside, steps: changes.steps(to: change))
        }
    }
}

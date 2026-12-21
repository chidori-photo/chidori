import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Folder sort reads and random-key reshuffle writes for `CatalogDatabase`.
extension CatalogDatabase {
    /// Replaces every item's random key in one folder atomically.
    ///
    /// Assignments must cover exactly the folder's current items once each;
    /// otherwise the transaction throws `CatalogError.invalidRandomKeyAssignment`
    /// and leaves every key unchanged.
    public func applyRandomKeys(folderID: Int64, assignments: [RandomKeyAssignment]) throws {
        do {
            try dbQueue.write { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    throw CatalogError.folderNotFound(folderID)
                }
                _ = try Self.decodeFolder(folderRow)
                let currentIDs = try Int64.fetchAll(
                    db,
                    sql: "SELECT id FROM media_items WHERE folder_id = ?",
                    arguments: [folderID]
                )
                let currentSet = Set(currentIDs)
                var assigned = Set<Int64>()
                for assignment in assignments {
                    guard assignment.itemID > 0,
                          currentSet.contains(assignment.itemID),
                          assigned.insert(assignment.itemID).inserted else {
                        throw CatalogError.invalidRandomKeyAssignment
                    }
                }
                guard assigned.count == currentSet.count else {
                    throw CatalogError.invalidRandomKeyAssignment
                }
                for assignment in assignments {
                    try db.execute(
                        sql: "UPDATE media_items SET random_key = ? WHERE id = ? AND folder_id = ?",
                        arguments: [assignment.randomKey.rawValue, assignment.itemID, folderID]
                    )
                    guard db.changesCount == 1 else {
                        throw CatalogError.invalidRandomKeyAssignment
                    }
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}

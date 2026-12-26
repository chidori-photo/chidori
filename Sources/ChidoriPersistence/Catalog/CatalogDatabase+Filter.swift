import GRDB
import ChidoriDomain
import ChidoriServices

/// Finding the items of the open view that match a filter (decision 0021, section 9).
extension CatalogDatabase: FilterCatalog {
    public func itemIDs(matching filter: MediaFilter, in population: Population) async throws -> Set<Int64> {
        do {
            // The asynchronous `read` interrupts SQLite when the task is canceled. A
            // check between two rows, as for a shuffle, would never run while nothing
            // matches. It also waits for SQLite without blocking one of Swift's threads.
            return try await dbQueue.read { db in
                let (folderID, includesSubfolders) = try Self.folders(db, of: population)
                let query = Self.matchingItemIDs(
                    filter, inFolder: folderID, includesSubfolders: includesSubfolders)
                return try Int64.fetchSet(db, sql: query.sql, arguments: query.arguments)
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// Goes through the items of each folder and looks at the keywords of each item.
    ///
    /// Everything the user chose is an argument; only their number changes the SQL.
    static func matchingItemIDs(
        _ filter: MediaFilter, inFolder folderID: Int64, includesSubfolders: Bool
    ) -> (sql: String, arguments: StatementArguments) {
        // `insideSQL` uses the first two.
        var values: [any DatabaseValueConvertible] = [folderID, includesSubfolders]
        /// Adds an argument and returns its name in the SQL.
        func argument(_ value: any DatabaseValueConvertible) -> String {
            values.append(value)
            return "?\(values.count)"
        }

        var lists = [insideSQL]
        var conditions: [String] = []
        for (number, keywordID) in filter.keywordIDs.enumerated() {
            // The keyword and everything nested in it. A keyword that was deleted has no
            // links anymore, so it needs no rule of its own: nothing matches.
            let wanted = "wanted\(number)"
            lists.append("""
                \(wanted)(id) AS (
                    SELECT \(argument(keywordID))
                    UNION
                    SELECT keywords.id FROM \(wanted) JOIN keywords ON keywords.parent_id = \(wanted).id
                )
                """)
            // The `+` keeps SQLite from looking up every nested keyword for every item.
            // Instead it reads the few keywords that the item has.
            conditions.append("""
                EXISTS (
                    SELECT 1 FROM media_item_keywords AS links
                    WHERE links.item_id = items.id AND +links.keyword_id IN (SELECT id FROM \(wanted))
                )
                """)
        }
        if !filter.labels.isEmpty {
            // NULL is never IN a list, so items without a label need their own test.
            // `compactMap` leaves out the nil that stands for them.
            let names = filter.labels.compactMap { $0.map { argument($0.rawValue) } }
            let isLabeled = "items.color_label IN (\(names.joined(separator: ", ")))"
            conditions.append(filter.labels.contains(nil) ? "(\(isLabeled) OR items.color_label IS NULL)" : isLabeled)
        }
        switch filter.rating {
        case nil: break
        // The numbers for rejected and unrated are smaller than any for stars.
        case .atLeast(let stars): conditions.append("items.rating >= \(argument(Rating.stars(stars).stored))")
        case .unrated: conditions.append("items.rating = \(argument(Rating.unrated.stored))")
        case .rejected: conditions.append("items.rating = \(argument(Rating.rejected.stored))")
        case .notRejected: conditions.append("items.rating <> \(argument(Rating.rejected.stored))")
        }
        let sql = """
            \(lists.joined(separator: ", "))
            SELECT items.id
            FROM inside CROSS JOIN media_items AS items ON items.folder_id = inside.folder_id
            \(conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND "))
            """
        return (sql, StatementArguments(values))
    }
}

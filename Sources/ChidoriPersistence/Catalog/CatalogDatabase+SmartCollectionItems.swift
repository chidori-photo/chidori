import GRDB
import ChidoriDomain

/// Finding the items of a smart collection (decision 0023, section 6).
extension CatalogDatabase {
    /// SQLite limits the length of a query and how much can be inside each other. It could
    /// do a few times as much.
    static let maxNeededCollections = 100
    static let maxNeededRules = 1_000
    /// How many shared collections can be in a row, each used by the next one more than once.
    /// The time grows faster than their number. The benchmark confirms or changes this limit.
    static let maxLayers = 10

    public func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] {
        do {
            // As for a filter, the asynchronous `read` interrupts SQLite when the task is
            // canceled. All reads in it see the catalog at one moment.
            return try await dbQueue.read { db in
                let collections = try Self.fetchNeededCollections(db, for: id)
                let query = SmartCollectionQuery(collections)
                guard query.layerCount <= Self.maxLayers else {
                    throw CatalogError.smartCollectionTooLarge(try Self.fetchReference(db, id: id))
                }
                let (sql, arguments) = query.statement
                return try Int64.fetchAll(db, sql: sql, arguments: arguments)
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// The collection and all that it uses, each after those that it uses itself.
    ///
    /// Nothing in a damaged catalog keeps this busy: it reads each collection once and stops
    /// at the limits.
    private static func fetchNeededCollections(_ db: Database, for id: Int64) throws -> [SmartCollection] {
        let reference = try fetchReference(db, id: id)
        let uses = try fetchUses(db)
        let needed = uses.needed(for: id)
        guard needed.count <= maxNeededCollections else {
            throw CatalogError.smartCollectionTooLarge(reference)
        }
        guard let order = uses.order(of: needed) else { throw CatalogError.invalidStoredData }
        let collections = try order.map { try fetchSmartCollection(db, id: $0) }
        guard collections.reduce(0, { $0 + $1.rules.ruleCount }) <= maxNeededRules else {
            throw CatalogError.smartCollectionTooLarge(reference)
        }
        for collection in collections {
            let deleted = try collection.rules.targets.filter { target in
                switch target {
                case .keyword(let id): try !exists(db, id, in: "keywords")
                case .folder(let id): try !exists(db, id, in: "folders")
                // `fetchSmartCollection` has just read it.
                case .collection: false
                }
            }
            guard deleted.isEmpty else { throw CatalogError.deletedTargets(deleted, of: collection.reference) }
        }
        return collections
    }

    private static func exists(_ db: Database, _ id: Int64, in table: StaticString) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM \(table) WHERE id = ?)", arguments: [id]) ?? false
    }
}

import GRDB
import ChidoriDomain

/// Finding the items of a smart collection (decision 0023, section 6).
extension CatalogDatabase {
    /// SQLite limits the length of a query and how much can be inside each other. It could
    /// do a few times as much.
    static let maxNeededCollections = 100
    static let maxNeededRules = 1_000
    /// How many shared collections can be in a row, each used by the next one more than once.
    /// 10 take 1.6 seconds with 3,500,000 photos (docs/benchmarks/smart-collections.md).
    static let maxLayers = 10

    public func itemIDs(inSmartCollection id: Int64) async throws -> [Int64] {
        do {
            // As for a filter, the asynchronous `read` interrupts SQLite when the task is
            // canceled. All reads in it see the catalog at one moment.
            return try await dbQueue.read { db in
                let (sql, arguments) = try Self.query(db, forSmartCollection: id).statement
                return try Int64.fetchAll(db, sql: sql, arguments: arguments)
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    // Only a stub so far.
    public func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        throw CatalogError.storageFailure
    }

    /// The query for a smart collection as it is now. Throws what `itemIDs(inSmartCollection:)`
    /// does, before it looks at any item.
    static func query(_ db: Database, forSmartCollection id: Int64) throws -> SmartCollectionQuery {
        let query = SmartCollectionQuery(try fetchNeededCollections(db, for: id))
        guard query.layerCount <= maxLayers else {
            throw CatalogError.smartCollectionTooLarge(try fetchReference(db, id: id))
        }
        return query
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

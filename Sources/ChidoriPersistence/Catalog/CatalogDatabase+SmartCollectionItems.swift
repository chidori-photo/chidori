import GRDB
import ChidoriDomain

/// Finding the items of a smart collection (decision 0023, section 6).
extension CatalogDatabase {
    /// SQLite limits the length of a query and how much can be inside each other. It could
    /// do a few times as much.
    static let maxNeededCollections = 100
    static let maxNeededRules = 1_000
    /// How many shared collections can be in a row, each used by the next one more than once.
    /// 10 take 1.6 to 2.1 seconds with 3,500,000 photos (docs/benchmarks/smart-collections.md).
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

    /// The query for a smart collection as it is now. Throws what `itemIDs(inSmartCollection:)`
    /// does, before it looks at any item.
    static func query(_ db: Database, forSmartCollection id: Int64) throws -> SmartCollectionQuery {
        try queryAndCollections(db, forSmartCollection: id).query
    }

    /// The same, and the collections that it is made of: this one and all that it uses.
    private static func queryAndCollections(
        _ db: Database, forSmartCollection id: Int64
    ) throws -> (query: SmartCollectionQuery, collections: [SmartCollection]) {
        let reference = try fetchReference(db, id: id)
        let uses = try fetchUses(db)
        let collections = try fetchCollections(db, uses.needed(for: id), uses, for: reference)
        let query = SmartCollectionQuery(collections)
        guard query.layerCount <= maxLayers else { throw CatalogError.smartCollectionTooLarge(reference) }
        return (query, collections)
    }

    public func photoCount(inSmartCollection id: Int64) async throws -> CollectionPhotoCount {
        do {
            // As in `itemIDs(inSmartCollection:)`.
            return try await dbQueue.read { db in
                let (query, collections) = try Self.queryAndCollections(db, forSmartCollection: id)
                let (sql, arguments) = query.statement(
                    selecting: "COUNT(*) FILTER (WHERE items.is_missing = 0 AND items.kind <> 'unsupported')",
                    columns: ["is_missing", "kind"])
                let rules = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0.rules) })
                return CollectionPhotoCount(
                    photoCount: try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0,
                    basis: CollectionCountBasis(rules: rules, keywordIDs: try Self.keywordIDs(db, namedIn: rules.values)))
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    public func matchCount(of rules: RuleTree, editing id: Int64?) async throws -> RuleMatchCount {
        do {
            // As in `itemIDs(inSmartCollection:)`.
            return try await dbQueue.read { db in
                let (sql, arguments) = try Self.query(db, for: rules, editing: id)
                    .statement(selecting: "COUNT(*), COUNT(*) FILTER (WHERE items.kind = 'unsupported')", columns: ["kind"])
                guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else {
                    throw CatalogError.storageFailure
                }
                return RuleMatchCount(total: row[0], unsupportedCount: row[1])
            }
        } catch is DatabaseError {
            throw CatalogError.storageFailure
        }
    }

    /// The query for rules that needn't be saved. Throws what `matchCount(of:editing:)` does,
    /// before it looks at any item.
    private static func query(_ db: Database, for rules: RuleTree, editing id: Int64?) throws -> SmartCollectionQuery {
        try requireTargets(db, of: rules)
        let uses = try fetchUses(db)
        // Otherwise the rules from before would count wherever the collection uses itself.
        if let id { try requireNoLoop(db, of: rules, for: id, in: uses) }
        let needed = rules.usedCollectionIDs.reduce(into: Set()) { $0.formUnion(uses.needed(for: $1)) }
        let query = SmartCollectionQuery(
            rules, using: try fetchCollections(db, needed, uses, for: nil, besides: rules))
        guard query.layerCount <= maxLayers else { throw CatalogError.smartCollectionTooLarge(nil) }
        return query
    }

    /// Smart collections that are needed for one query, each after those that it uses itself.
    ///
    /// Nothing in a damaged catalog keeps this busy: it reads each collection once and stops
    /// at the limits.
    ///
    /// - Parameters:
    ///   - reference: The one whose items are wanted, or nil if its rules aren't saved.
    ///   - unsaved: These rules then, which count for the limits too.
    private static func fetchCollections(
        _ db: Database, _ needed: Set<Int64>, _ uses: CollectionUses, for reference: CollectionReference?,
        besides unsaved: RuleTree? = nil
    ) throws -> [SmartCollection] {
        guard needed.count + (unsaved == nil ? 0 : 1) <= maxNeededCollections else {
            throw CatalogError.smartCollectionTooLarge(reference)
        }
        guard let order = uses.order(of: needed) else { throw CatalogError.invalidStoredData }
        let collections = try order.map { try fetchSmartCollection(db, id: $0) }
        guard collections.reduce(unsaved?.ruleCount ?? 0, { $0 + $1.rules.ruleCount }) <= maxNeededRules else {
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

    /// The keywords that these rules name, and all inside them, also where a rule leaves those out.
    private static func keywordIDs(_ db: Database, namedIn rules: some Sequence<RuleTree>) throws -> Set<Int64> {
        let named = rules.flatMap(\.targets).compactMap { target -> Int64? in
            if case .keyword(let id) = target { id } else { nil }
        }
        guard !named.isEmpty else { return [] }
        return try Int64.fetchSet(db, sql: """
            WITH RECURSIVE inside(id) AS (
                SELECT value FROM json_each(?)
                UNION
                SELECT keywords.id FROM inside CROSS JOIN keywords ON keywords.parent_id = inside.id
            )
            SELECT id FROM inside
            """, arguments: [try json(named)])
    }

    private static func exists(_ db: Database, _ id: Int64, in table: StaticString) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM \(table) WHERE id = ?)", arguments: [id]) ?? false
    }
}

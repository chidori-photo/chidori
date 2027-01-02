import GRDB
import ChidoriDomain

/// Turns the rules of a smart collection, and of all that it uses, into one query for its
/// items (decision 0023, section 6).
///
/// SQLite goes through the items by ID and tests each one. What the user chose becomes
/// arguments; only the number and the kinds of the rules change the SQL.
struct SmartCollectionQuery {
    /// SQL that is 1 or 0 for an item, never NULL. Otherwise "not" would lose items.
    private struct Condition {
        let sql: String
        /// How much work it is for one item. See `cost` in `condition(_:)`.
        var cost = 0
        /// How many layers must come before it.
        var layer = 0
        /// How many operators are inside each other, at most.
        var depth = 1
        /// The columns of the items that it reads, apart from the ID.
        var columns: Set<String> = []
    }

    /// Whether an item is in a collection, worked out by a layer.
    private struct Column {
        let name: String
        let condition: Condition
    }

    /// SQLite refuses more than 1000. The rules of one collection add at most
    /// `RuleTree.maxRuleCount` to this.
    private static let maxInlinedDepth = 400

    private var arguments: [(any DatabaseValueConvertible)?] = []
    /// Lists of nested keywords and of folders, each worked out once.
    private var lists: [String] = []
    /// Each layer adds the answers of some collections as columns to the items.
    private var layers: [[Column]] = []
    private var collections: [Int64: Condition] = [:]
    /// A folder whose path, and that of all inside it, is read as this instead of as the catalog has it.
    private var renamedFolder: (id: Int64, path: RelativePath)?
    private let result: Condition

    /// - Parameter ordered: The collection whose items are wanted comes last, and each one
    ///   after those that it uses. It is a programming error if one of them is missing.
    /// - Parameter renamedFolder: A folder whose path counts as this one, in it and in all folders inside it.
    ///   Other folders' paths are then wrong, so the items have to be restricted to those (`inFolders`).
    init(_ ordered: [SmartCollection], renamedFolder: (id: Int64, path: RelativePath)? = nil) {
        guard let opened = ordered.last else { preconditionFailure("There is always one to open") }
        self.init(opened.rules, using: ordered.dropLast(), renamedFolder: renamedFolder)
    }

    /// - Parameters:
    ///   - rules: Those whose items are wanted.
    ///   - used: The collections that they need, each one after those that it uses. It is a
    ///     programming error if one of them is missing.
    init(
        _ rules: RuleTree, using used: some Collection<SmartCollection>,
        renamedFolder: (id: Int64, path: RelativePath)? = nil
    ) {
        // An initializer can't call methods before all properties have values, so the work
        // happens on a second one.
        var builder = SmartCollectionQuery()
        builder.renamedFolder = renamedFolder
        var useCounts: [Int64: Int] = [:]
        for collection in used { Self.countUses(collection.rules.root, in: &useCounts) }
        Self.countUses(rules.root, in: &useCounts)
        for collection in used {
            let condition = builder.condition(collection.rules.root)
            // One that is used once is simply put in its place, so that SQLite can skip it
            // like any other rule. Copying one that is used more often would double the
            // work with each level.
            let isShared = useCounts[collection.id, default: 0] > 1
            builder.collections[collection.id] = isShared || condition.depth > Self.maxInlinedDepth
                ? builder.column(condition) : condition
        }
        // Nothing else uses these rules, so they need no column.
        let result = builder.condition(rules.root)
        self = SmartCollectionQuery(
            arguments: builder.arguments, lists: builder.lists, layers: builder.layers, result: result)
    }

    private init(
        arguments: [(any DatabaseValueConvertible)?] = [], lists: [String] = [], layers: [[Column]] = [],
        result: Condition = Condition(sql: "0")
    ) {
        self.arguments = arguments
        self.lists = lists
        self.layers = layers
        self.result = result
    }

    var layerCount: Int { layers.count }

    /// Finds the IDs of the items, in the order of the table.
    var statement: (sql: String, arguments: StatementArguments) {
        statement(selecting: "items.id")
    }

    /// Finds the items and reads something about each.
    ///
    /// - Parameters:
    ///   - result: What to select, from `items` and whatever `joined` adds.
    ///   - columns: The columns of the items that the other parameters read, apart from the
    ///     ID. A layer passes on only those that it knows of.
    ///   - joined: Other tables, each with `CROSS JOIN`, so that the items stay first.
    ///   - order: What to sort by.
    ///   - newerThan: Only items with a higher ID.
    ///   - folderIDs: Only items directly in one of these folders, which are read folder by folder.
    func statement(
        selecting selected: String, columns: Set<String> = [], joining joined: String = "",
        orderedBy order: String? = nil, newerThan itemID: Int64? = nil, inFolders folderIDs: [Int64]? = nil
    ) -> (sql: String, arguments: StatementArguments) {
        // Each layer passes on only what those after it still read. From the last one back,
        // because that is where it is known.
        var passedOn: [[String]] = []
        var needed = result.columns.union(columns)
        for layer in layers.reversed() {
            needed.subtract(layer.map(\.name))
            // Sorted, because a set has no order of its own, and the same rules should
            // always give the same SQL.
            passedOn.insert(["id"] + needed.sorted(), at: 0)
            for column in layer { needed.formUnion(column.condition.columns) }
        }
        var lists = lists
        // By ID, which is the order of the table and of the keywords' primary key. The
        // smaller index for shuffling has all these columns too, but is in the order of the
        // folders, where looking up keywords took several times as long.
        var source = "media_items AS items NOT INDEXED"
        var arguments = arguments + (itemID.map { [$0] } ?? [])
        if let folderIDs {
            arguments.append("[\(folderIDs.map(String.init).joined(separator: ","))]")
            // Only their items are read, however large the library is.
            source = """
                json_each(?\(arguments.count)) AS chosen
                CROSS JOIN media_items AS items INDEXED BY idx_media_items_shuffle ON items.folder_id = chosen.value
                """
        }
        for (number, layer) in layers.enumerated() {
            // `iif` stops at the first rule that decides, as `WHERE` does. For an AND that is
            // only a value, SQLite 3.54 skips subqueries, but works out all other parts.
            let columns = passedOn[number].map { "items.\($0)" }
                + layer.map { "iif(\($0.condition.sql), 1, 0) AS \($0.name)" }
            // The limit changes nothing about the result. But without it, SQLite would copy
            // each column's SQL to wherever the column is used.
            lists.append("""
                layer\(number) AS (SELECT \(columns.joined(separator: ", ")) FROM \(source) LIMIT -1)
                """)
            source = "layer\(number) AS items"
        }
        let isNewer = itemID == nil ? "" : "items.id > ?\(self.arguments.count + 1) AND "
        let sql = """
            \(lists.isEmpty ? "" : "WITH RECURSIVE \(lists.joined(separator: ",\n"))")
            SELECT \(selected) FROM \(source) \(joined) WHERE \(isNewer)\(result.sql)
            \(order.map { "ORDER BY \($0)" } ?? "")
            """
        return (sql, StatementArguments(arguments))
    }

    private static func countUses(_ rule: CollectionRule, in counts: inout [Int64: Int]) {
        switch rule {
        case .all(let rules), .any(let rules): for rule in rules { countUses(rule, in: &counts) }
        case .not(let rule): countUses(rule, in: &counts)
        case .collection(let id): counts[id, default: 0] += 1
        case .label, .rejected, .stars, .keyword, .noKeyword, .numberOfKeywords, .captured, .kind, .folder,
             .pathContains: break
        }
    }

    /// Adds an argument and returns its name in the SQL.
    private mutating func argument(_ value: (any DatabaseValueConvertible)?) -> String {
        arguments.append(value)
        return "?\(arguments.count)"
    }

    /// Adds a list of IDs that starts with `ids` and goes on with what `step` finds. Returns
    /// its name. `UNION` leaves out what is there already, so it always ends.
    private mutating func list(from ids: [Int64], step: (_ list: String) -> String) -> String {
        let name = "list\(lists.count)"
        let selects = ids.map { "SELECT \(argument($0))" } + [step(name)]
        lists.append("\(name)(id) AS (\(selects.joined(separator: " UNION ")))")
        return name
    }

    /// Lets a layer work out `condition` once for each item, and returns the column.
    private mutating func column(_ condition: Condition) -> Condition {
        while layers.count <= condition.layer { layers.append([]) }
        let name = "in\(collections.count)"
        layers[condition.layer].append(Column(name: name, condition: condition))
        return Condition(sql: "items.\(name)", layer: condition.layer + 1, columns: [name])
    }

    /// Joins the conditions of a group, the cheapest first: SQLite stops at the first one
    /// that decides. So it doesn't matter for the speed in which order the user added the
    /// rules, and the saved rules keep that order. Every rule is only true or false and
    /// there are no loops, so the order can't change the result.
    private mutating func group(_ rules: [CollectionRule], _ separator: String) -> Condition {
        joined(rules.map { condition($0) }, separator)
    }

    private func joined(_ conditions: [Condition], _ separator: String) -> Condition {
        let parts = conditions.enumerated()
            // Swift doesn't promise to keep equal elements in their order.
            .sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }
            .map(\.element)
        return Condition(
            sql: "(\(parts.map(\.sql).joined(separator: separator)))",
            cost: parts.map(\.cost).max() ?? 0, layer: parts.map(\.layer).max() ?? 0,
            depth: (parts.map(\.depth).max() ?? 0) + parts.count,
            columns: parts.reduce(into: []) { $0.formUnion($1.columns) })
    }

    /// Looks for all keywords of the group at once, and for all texts in the path. One search
    /// for each keyword would take as long as all of them together, and people often choose many.
    private mutating func any(_ rules: [CollectionRule]) -> Condition {
        var nested: [Int64] = [], single: [Int64] = [], texts: [PathText] = [], others: [CollectionRule] = []
        for rule in rules {
            switch rule {
            case .keyword(let id, includesNested: true): nested.append(id)
            case .keyword(let id, includesNested: false): single.append(id)
            case .pathContains(let text): texts.append(text)
            default: others.append(rule)
            }
        }
        var parts = others.map { condition($0) }
        if !texts.isEmpty { parts.append(path(containsAnyOf: texts)) }
        if !nested.isEmpty || !single.isEmpty { parts.append(keywords(nested: nested, single: single)) }
        return joined(parts, " OR ")
    }

    /// Items with any of these keywords: `nested` with those inside them, `single` without.
    private mutating func keywords(nested: [Int64], single: [Int64]) -> Condition {
        if nested.isEmpty, single.count == 1 {
            return Condition(sql: """
                (items.id IN (SELECT item_id FROM media_item_keywords WHERE keyword_id = \(argument(single[0]))))
                """, cost: 3)
        }
        // The single ones come into a list of their own, where nothing nested is added to them.
        var all = nested.isEmpty ? "" : list(from: nested) { list in
            "SELECT keywords.id FROM \(list) CROSS JOIN keywords ON keywords.parent_id = \(list).id"
        }
        if !single.isEmpty {
            let selects = (all.isEmpty ? [] : ["SELECT id FROM \(all)"]) + single.map { "SELECT \(argument($0))" }
            all = "list\(lists.count)"
            lists.append("\(all)(id) AS (\(selects.joined(separator: " UNION ")))")
        }
        // `GROUP BY` sorts the items, and SQLite builds a sorted list much faster.
        return Condition(sql: """
            (items.id IN (
                SELECT links.item_id
                FROM \(all) CROSS JOIN media_item_keywords AS links ON links.keyword_id = \(all).id
                GROUP BY links.item_id
            ))
            """, cost: 3)
    }

    /// Items with one of these texts in their path, which is `/`, the folders below the root
    /// folder, and the filename.
    ///
    /// Many items share a folder. So this looks for the texts once in the path of each folder,
    /// with the slash after it, and tests the filename only in the other folders. `CASE` keeps
    /// that order. In an `OR` or `AND`, SQLite 3.54 tests what has no subquery first, which
    /// would be the filename.
    private mutating func path(containsAnyOf texts: [PathText]) -> Condition {
        let texts = texts.map { (text: $0.canonicalText, argument: argument($0.canonicalText)) }
        let whole = isInFolder { path in texts.map { "instr(\(path), \($0.argument)) > 0" } }
        var tests: [String] = []
        // Texts that reach into the filename: the end of the folder's path, and the start of the filename.
        var borders: [(end: (_ path: String) -> String, start: String)] = []
        for (text, wanted) in texts {
            // Only a slash as a byte separates names, also if an accent follows it.
            let scalars = text.unicodeScalars
            guard let slash = scalars.lastIndex(of: "/") else {
                // Without a slash, the text is in one name.
                tests.append("WHEN instr(items.canonical_name, \(wanted)) > 0 THEN 1")
                continue
            }
            // No slash comes after the filename.
            let start = String(scalars[scalars.index(after: slash)...])
            guard !start.isEmpty else { continue }
            // The last slash is the one before the filename.
            let end = String(scalars[...slash])
            let wantedEnd = argument(end), wantedStart = argument(start)
            borders.append((
                end: { path in "substr(\(path), -\(end.unicodeScalars.count)) = \(wantedEnd)" },
                start: "substr(items.canonical_name, 1, \(start.unicodeScalars.count)) = \(wantedStart)"))
        }
        if !borders.isEmpty {
            // Most items are in none of these folders, and one look into a list shows that.
            let isAtAnyEnd = isInFolder { path in borders.map { $0.end(path) } }
            // Only in the others does it matter which start belongs to which folder.
            let pairs = borders.count == 1 ? [borders[0].start] : borders.map { border in
                "(\(isInFolder { [border.end($0)] }) AND \(border.start))"
            }
            tests.append("WHEN \(isAtAnyEnd) THEN \(pairs.joined(separator: " OR "))")
        }
        guard !tests.isEmpty else { return Condition(sql: "(\(whole))", cost: 1, columns: ["folder_id"]) }
        return Condition(
            sql: "(CASE WHEN \(whole) THEN 1 \(tests.joined(separator: " ")) ELSE 0 END)", cost: 2,
            depth: 3 + borders.count, columns: ["folder_id", "canonical_name"])
    }

    /// Adds a list of the folders for which one of the `conditions` is true, and returns the
    /// test whether an item is in one of them. `conditions` gets the SQL of the folder's path,
    /// such as `/winter/day/`. For the root folder, that is only a slash.
    private mutating func isInFolder(where conditions: (_ path: String) -> [String]) -> String {
        let name = "list\(lists.count)"
        var key = "folders.canonical_key"
        if let renamedFolder {
            key = """
                (\(argument(renamedFolder.path.canonicalKey)) || substr(folders.canonical_key,
                    (SELECT length(canonical_key) + 1 FROM folders WHERE id = \(argument(renamedFolder.id)))))
                """
        }
        // `substr` counts from 1, so this starts right after the path of the root folder.
        let path = """
            (substr(\(key),
                (SELECT length(root.canonical_key) + 1 FROM folders AS root WHERE root.parent_id IS NULL)) || '/')
            """
        lists.append("\(name)(id) AS (SELECT folders.id FROM folders WHERE \(conditions(path).joined(separator: " OR ")))")
        return "items.folder_id IN (SELECT id FROM \(name))"
    }

    /// The costs: 0 compares a column of the item, 1 looks into a list that is mostly
    /// short, 2 searches the filename too, 3 looks into a list with maybe millions of items,
    /// and 4 into the keywords' table for every item. A group costs as much as its dearest rule.
    private mutating func condition(_ rule: CollectionRule) -> Condition {
        switch rule {
        case .all(let rules): return group(rules, " AND ")
        case .any(let rules): return any(rules)
        case .not(let rule):
            let inner = condition(rule)
            return Condition(
                sql: "NOT \(inner.sql)", cost: inner.cost, layer: inner.layer, depth: inner.depth + 1,
                columns: inner.columns)
        case .label(let label):
            // `IS` also compares with NULL, which stands for no label.
            return Condition(sql: "(items.color_label IS \(argument(label?.rawValue)))", columns: ["color_label"])
        case .rejected:
            return Condition(sql: "(items.rating = \(argument(Rating.rejected.stored)))", columns: ["rating"])
        case .stars(let stars):
            // The numbers for rejected and unrated are smaller.
            return Condition(sql: "(items.rating >= \(argument(Rating.stars(stars).stored)))", columns: ["rating"])
        case .kind(let kind):
            return Condition(sql: "(items.kind = \(argument(kind.rawValue)))", columns: ["kind"])
        case .captured(let range):
            // Without the first test, an item without a date would give NULL.
            var parts = ["items.capture_date IS NOT NULL"]
            if let from = range.from { parts.append("items.capture_date >= \(argument(from))") }
            if let before = range.before { parts.append("items.capture_date < \(argument(before))") }
            return Condition(sql: "(\(parts.joined(separator: " AND ")))", depth: 3, columns: ["capture_date"])
        case .folder(let id, includesSubfolders: false):
            return Condition(sql: "(items.folder_id = \(argument(id)))", columns: ["folder_id"])
        case .folder(let id, includesSubfolders: true):
            let folders = list(from: [id]) { list in
                "SELECT folders.id FROM \(list) CROSS JOIN folders ON folders.parent_id = \(list).id"
            }
            return Condition(sql: "(items.folder_id IN (SELECT id FROM \(folders)))", cost: 1, columns: ["folder_id"])
        case .pathContains(let text): return path(containsAnyOf: [text])
        case .keyword(let id, let includesNested):
            return includesNested ? keywords(nested: [id], single: []) : keywords(nested: [], single: [id])
        case .noKeyword:
            return Condition(sql: """
                (NOT EXISTS (SELECT 1 FROM media_item_keywords AS links WHERE links.item_id = items.id))
                """, cost: 4)
        case .numberOfKeywords(let condition):
            let comparison = switch condition {
            case .exactly(let number): "= \(argument(number.value))"
            case .lessThan(let number): "< \(argument(number.value))"
            case .atMost(let number): "<= \(argument(number.value))"
            case .atLeast(let number): ">= \(argument(number.value))"
            case .moreThan(let number): "> \(argument(number.value))"
            case .between(let numbers):
                "BETWEEN \(argument(numbers.lowerBound.value)) AND \(argument(numbers.upperBound.value))"
            }
            // Never NULL: without any keyword, `count` is 0.
            return Condition(sql: """
                ((SELECT count(*) FROM media_item_keywords AS links WHERE links.item_id = items.id) \(comparison))
                """, cost: 4)
        case .collection(let id):
            // "Not in" a missing one would find everything, so ending the app is better.
            guard let used = collections[id] else {
                preconditionFailure("Each collection comes after those that it uses")
            }
            return used
        }
    }
}

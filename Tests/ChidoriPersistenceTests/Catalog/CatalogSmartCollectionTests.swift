// Covers features/collections/smart-collections.feature.
import Foundation
import GRDB
import SQLite3
import Testing
import ChidoriDomain
@testable import ChidoriPersistence

private func insert(_ db: Database, _ name: String, _ rules: String) throws {
    try db.execute(sql: "INSERT INTO smart_collections (name, rules) VALUES (?, ?)", arguments: [name, rules])
}

private func setRules(_ db: Database, _ id: Int64, _ rules: String) throws {
    try db.execute(sql: "UPDATE smart_collections SET rules = ? WHERE id = ?", arguments: [rules, id])
}

/// Which collection uses which, as the table has it.
private func uses(_ db: Database) throws -> [[Int64]] {
    try Row.fetchAll(db, sql: "SELECT collection_id, used_id FROM smart_collection_uses ORDER BY 1, 2")
        .map { [$0[0], $0[1]] }
}

private let red = #"{"label":"red"}"#

private func number(_ value: Int) throws -> NumberOfKeywords { try #require(NumberOfKeywords(value)) }

private func pathText(_ typed: String) throws -> PathText {
    try #require(PathText(typed))
}

/// Collections 1 to 4, each using the one before.
private func makeChain() throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insert(db, "1", red)
        for id in 1...3 { try insert(db, "\(id + 1)", #"{"not":{"collection":\#(id)}}"#) }
    }
    return catalog
}

/// Catalogs have these texts, so an app that reads or writes something else for one of
/// them would change or lose the user's rules. Only ever add to this list.
@Test func theStoredFormOfEveryRuleStaysTheSame() throws {
    let stored: [(CollectionRule, String)] = [
        (.all([.label(.red), .noKeyword]), #"{"all":[{"label":"red"},{"keyword":null}]}"#),
        (.any([.not(.label(nil))]), #"{"any":[{"not":{"label":null}}]}"#),
        (.label(.yellow), #"{"label":"yellow"}"#), (.label(.green), #"{"label":"green"}"#),
        (.label(.blue), #"{"label":"blue"}"#), (.label(.purple), #"{"label":"purple"}"#),
        (.keyword(.max, includesNested: true), #"{"keyword":9223372036854775807,"nested":true}"#),
        (.keyword(12, includesNested: false), #"{"keyword":12,"nested":false}"#),
        (.captured(try #require(CaptureDateRange(from: -5, before: 1_700_000_000_000))),
         #"{"capturedBefore":1700000000000,"capturedFrom":-5}"#),
        (.captured(try #require(CaptureDateRange(from: 5, before: nil))), #"{"capturedFrom":5}"#),
        (.captured(try #require(CaptureDateRange(from: nil, before: 5))), #"{"capturedBefore":5}"#),
        (.kind(.photo), #"{"kind":"photo"}"#), (.kind(.video), #"{"kind":"video"}"#),
        (.kind(.unsupported), #"{"kind":"unsupported"}"#),
        (.folder(3, includesSubfolders: true), #"{"folder":3,"subfolders":true}"#),
        (.folder(3, includesSubfolders: false), #"{"folder":3,"subfolders":false}"#),
        (.pathContains(try pathText("/Winter/")), #"{"pathContains":"/Winter/"}"#),
        // What looks like a rule inside the text is only text.
        (.pathContains(try pathText(#"É 5%_\{"collection":5}"#)), #"{"pathContains":"É 5%_\\{\"collection\":5}"}"#),
        (.collection(5), #"{"collection":5}"#), (.rejected, #"{"rejected":true}"#),
        (.numberOfKeywords(.exactly(try number(3))), #"{"keywordCount":3}"#),
        (.numberOfKeywords(.lessThan(try number(3))), #"{"keywordCountBelow":3}"#),
        (.numberOfKeywords(.atMost(try number(0))), #"{"keywordCountTo":0}"#),
        (.numberOfKeywords(.atLeast(try number(3))), #"{"keywordCountFrom":3}"#),
        (.numberOfKeywords(.moreThan(try number(9_999))), #"{"keywordCountAbove":9999}"#),
        (.numberOfKeywords(.between(try number(2), and: try number(5))), #"{"keywordCountFrom":2,"keywordCountTo":5}"#),
        (.stars(atLeast: .one), #"{"minStars":1}"#), (.stars(atLeast: .five), #"{"minStars":5}"#),
    ]
    for (rule, text) in stored {
        let tree = try RuleTree(rule)
        #expect(try StoredRule.text(of: tree) == text)
        #expect(try StoredRule.rules(in: text) == tree)
    }
}

/// The largest trees that can be saved can be read again, too. JSON writes a quotation mark
/// as two bytes.
@Test(arguments: [
    CollectionRule.keyword(.max, includesNested: false),
    .pathContains(try pathText(String(repeating: "\"", count: PathText.maxLength))),
])
func theLargestRuleTreesCanBeStored(longest: CollectionRule) throws {
    let wide = CollectionRule.any(Array(repeating: longest, count: RuleTree.maxRuleCount - RuleTree.maxDepth + 1))
    let deep = (2..<RuleTree.maxDepth).reduce(wide) { rule, _ in .all([rule]) }
    let tree = try RuleTree(deep)
    let text = try StoredRule.text(of: tree)
    #expect(text.utf8.count <= StoredRule.maxTextLength)
    #expect(try StoredRule.rules(in: text) == tree)
}

private let unknownRules: [String] = [
    #"{"minStars":0}"#, #"{"minStars":6}"#, #"{"minStars":-1}"#, #"{"minStars":null}"#, #"{"minStars":"3"}"#,
    #"{"rejected":false}"#, #"{"rejected":1}"#, #"{"rejected":null}"#,
    #"{"rating":3}"#, #"{"label":"orange"}"#, #"{"label":"red","orKeyword":1}"#, #"{"keyword":1}"#,
    #"{"keyword":1,"nested":1}"#, #"{"keyword":null,"nested":true}"#, #"{"all":[]}"#,
    #"{"all":[{"label":"red"},{}]}"#, #"{"any":{"label":"red"}}"#, #"{"capturedFrom":5,"capturedBefore":5}"#,
    #"{"capturedFrom":null}"#, #"{"kind":"photo","label":"red"}"#, "[]", "null", "7",
    #"{"pathContains":""}"#, #"{"pathContains":"//"}"#, #"{"pathContains":"a\u0000"}"#, #"{"pathContains":null}"#,
    #"{"pathContains":"a","from":1}"#,
    #"{"keywordCount":-1}"#, #"{"keywordCount":10000}"#, #"{"keywordCount":2.5}"#, #"{"keywordCount":null}"#,
    #"{"keywordCountBelow":-1}"#, #"{"keywordCountTo":10000}"#, #"{"keywordCountFrom":-1,"keywordCountTo":2}"#,
    #"{"keywordCount":1,"keywordCountTo":2}"#, #"{"keywordCountBelow":3,"keywordCountAbove":1}"#,
]

/// `count` rules around "red".
private func nested(_ count: Int, start: String, end: String) -> String {
    String(repeating: start, count: count) + red + String(repeating: end, count: count)
}

/// A group of `count` rules.
private func group(_ count: Int) -> String {
    let rules = Array(repeating: red, count: count).joined(separator: ",")
    return #"{"any":[\#(rules)]}"#
}

/// Just more than allowed, and enough to use up the stack or the memory. Without a limit
/// while reading, 500 levels end the app: a test's thread has as little stack as those
/// that read the catalog.
private let tooLargeRules: [String] = [
    nested(RuleTree.maxDepth, start: #"{"not":"#, end: "}"), nested(200, start: #"{"all":["#, end: "]}"),
    nested(500, start: #"{"not":"#, end: "}"), group(RuleTree.maxRuleCount), group(100_000),
]

/// Leaving out what this version doesn't know would find other photos than the user
/// asked for. The collection is still in the list, and can be renamed and deleted.
@Test(arguments: unknownRules + tooLargeRules)
func rulesThatThisVersionDoesNotKnowAreRefused(rules: String) throws {
    let catalog = try makeDatabase()
    try catalog.write { try insert($0, "New", rules) }
    let reference = CollectionReference(id: 1, name: try CollectionName("New"))
    #expect(try catalog.smartCollections() == [reference])
    #expect(throws: CatalogError.unreadableSmartCollection(reference)) { try catalog.smartCollection(id: 1) }
    try catalog.renameSmartCollection(1, to: CollectionName("Old"))
    try catalog.deleteSmartCollection(1)
    #expect(try catalog.smartCollections().isEmpty)
}

/// JSON may have any number of spaces between its parts, so no other limit refuses these.
@Test func rulesWithATooLongTextAreRefusedWithoutReadingIt() throws {
    let catalog = try makeDatabase()
    func save(length: Int) throws {
        let spaces = String(repeating: " ", count: length - red.utf8.count)
        try catalog.write { try setRules($0, 1, red + spaces) }
    }
    _ = try catalog.createSmartCollection(named: CollectionName("Long"), rules: RuleTree(.label(.red)))
    let collection = try catalog.smartCollection(id: 1)
    let unreadable = CatalogError.unreadableSmartCollection(collection.reference)
    try save(length: 200_000)
    #expect(try catalog.smartCollection(id: 1) == collection)
    try save(length: 200_001)
    #expect(throws: unreadable) { try catalog.smartCollection(id: 1) }

    // From now on, SQLite itself gives another error if a query reads such a long text.
    try save(length: 2_000_000)
    try catalog.write { _ = sqlite3_limit($0.sqliteConnection, SQLITE_LIMIT_LENGTH, 1_000_000) }
    #expect(throws: DatabaseError.self) {
        try catalog.read { try String.fetchOne($0, sql: "SELECT rules FROM smart_collections") }
    }
    #expect(throws: unreadable) { try catalog.smartCollection(id: 1) }
}

/// A newer version may save a kind of rule beside the one that names another collection.
/// That one is protected all the same.
@Test func aCollectionWithAnUnknownRuleStillProtectsTheOneItUses() throws {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insert(db, "Used", red)
        try insert(db, "New", #"{"all":[{"rating":3},{"near":{"collection":1}}]}"#)
    }
    let used = CollectionReference(id: 1, name: try CollectionName("Used"))
    let new = CollectionReference(id: 2, name: try CollectionName("New"))
    #expect(throws: CatalogError.unreadableSmartCollection(new)) { try catalog.smartCollection(id: 2) }
    #expect(throws: CatalogError.smartCollectionInUse(by: [new])) { try catalog.deleteSmartCollection(1) }
    #expect(throws: CatalogError.smartCollectionLoop([used, new])) {
        try catalog.setRules(RuleTree(.collection(2)), ofSmartCollection: 1)
    }
    #expect(try catalog.smartCollections() == [used, new])
}

/// Something else wrote these names, or another version of Unicode cleans them differently.
/// They are written in SQL, because a Swift string can't hold the last one: the byte FF is
/// never part of UTF-8.
@Test(arguments: ["'Rome '", "char(0x200B)", "CAST(x'526F6D65FF' AS TEXT)"])
func aNameThatCannotBeReadHidesNoOtherCollection(name: String) throws {
    let catalog = try makeChain()
    try catalog.write { try $0.execute(sql: "UPDATE smart_collections SET name = \(name) WHERE id = 2") }
    let unreadable = CollectionReference(id: 2, name: nil)
    #expect(try catalog.smartCollections().map(\.name?.text) == ["1", nil, "3", "4"])
    #expect(throws: CatalogError.unreadableSmartCollection(unreadable)) { try catalog.smartCollection(id: 2) }
    #expect(throws: CatalogError.smartCollectionInUse(by: [unreadable])) { try catalog.deleteSmartCollection(1) }
    #expect(try catalog.smartCollection(id: 3).rules.usedCollectionIDs == [2])
    // A new name is all it needs.
    try catalog.renameSmartCollection(2, to: CollectionName("Rome"))
    #expect(try catalog.smartCollection(id: 2).rules.usedCollectionIDs == [1])
}

/// Whoever writes the rules, the table follows, so foreign keys and the check for loops
/// always see what the rules say.
@Test func theTableOfUsesFollowsTheRules() throws {
    let catalog = try makeChain()
    #expect(try catalog.read(uses) == [[2, 1], [3, 2], [4, 3]])
    try catalog.write { db in
        try setRules(db, 4, #"{"all":[{"collection":2},{"not":{"any":[{"collection":1},{"collection":2}]}}]}"#)
    }
    #expect(try catalog.read(uses) == [[2, 1], [3, 2], [4, 1], [4, 2]])
    // One that they still name stays.
    try catalog.write { try setRules($0, 4, #"{"any":[{"collection":3},{"collection":2}]}"#) }
    #expect(try catalog.read(uses) == [[2, 1], [3, 2], [4, 2], [4, 3]])
    try catalog.write { try setRules($0, 4, red) }
    try catalog.write { try $0.execute(sql: "DELETE FROM smart_collections WHERE id = 3") }
    #expect(try catalog.read(uses) == [[2, 1]])
}

/// Without its row, SQLite would neither refuse a loop nor deleting the one that is used.
@Test func sqliteKeepsTheUsesThatTheRulesName() throws {
    let catalog = try makeChain()
    let before = try catalog.read(uses)
    for condition in ["TRUE", "collection_id = 2"] {
        let error = #expect(throws: DatabaseError.self) {
            try catalog.write { try $0.execute(sql: "DELETE FROM smart_collection_uses WHERE \(condition)") }
        }
        #expect(error?.message == "change the rules instead")
    }
    #expect(try catalog.read(uses) == before)
}

/// Such a row would protect a collection that nobody uses, and make the other one unreadable.
@Test func sqliteRefusesAUseThatNoRuleNames() throws {
    let catalog = try makeChain()
    let before = try catalog.read(uses)
    // Collection 4 names only 3, and there is no collection 99.
    for (collection, used) in [(4, 1), (4, 2), (99, 1)] {
        let error = #expect(throws: DatabaseError.self) {
            try catalog.write { db in
                try db.execute(sql: "INSERT INTO smart_collection_uses VALUES (?, ?)", arguments: [collection, used])
            }
        }
        #expect(error?.message == "change the rules instead")
    }
    #expect(try catalog.read(uses) == before)
}

/// Replacing a row deletes it first. SQLite runs the triggers for that only if
/// `recursive_triggers` is on.
@Test(arguments: [false, true])
func aCollectionThatUsesOthersCanBeReplacedAndDeleted(recursiveTriggers: Bool) throws {
    let catalog = try makeChain()
    try catalog.write { try $0.execute(sql: "PRAGMA recursive_triggers = \(recursiveTriggers)") }
    try catalog.write { db in
        try db.execute(sql: """
            REPLACE INTO smart_collections (id, name, rules)
            VALUES (4, 'New', '{"any":[{"collection":3},{"collection":1}]}')
            """)
    }
    #expect(try catalog.read(uses) == [[2, 1], [3, 2], [4, 1], [4, 3]])
    try catalog.write { try setRules($0, 4, #"{"not":{"collection":3}}"#) }
    #expect(try catalog.read(uses) == [[2, 1], [3, 2], [4, 3]])
    try catalog.deleteSmartCollection(4)
    #expect(try catalog.read(uses) == [[2, 1], [3, 2]])
}

@Test func sqliteRefusesLoops() throws {
    let catalog = try makeChain()
    let before = try catalog.read(uses)
    for used in 1...4 {
        // Through the rules, and directly in the table: loops of one, two, three and four.
        let error = #expect(throws: DatabaseError.self) {
            try catalog.write { try setRules($0, 1, #"{"any":[{"label":null},{"collection":\#(used)}]}"#) }
        }
        #expect(error?.message == "a smart collection cannot use itself")
        let direct = #expect(throws: DatabaseError.self) {
            try catalog.write { db in
                try db.execute(sql: "INSERT INTO smart_collection_uses VALUES (1, ?)", arguments: [used])
            }
        }
        #expect(direct?.message == "a smart collection cannot use itself")
    }
    #expect(throws: DatabaseError.self) {
        try catalog.write { try $0.execute(sql: "UPDATE smart_collection_uses SET used_id = 4 WHERE collection_id = 2") }
    }
    // A new one can guess its own ID.
    #expect(throws: DatabaseError.self) { try catalog.write { try insert($0, "5", #"{"collection":5}"#) } }
    #expect(try catalog.read(uses) == before)
    // Two ways to the same one are no loop.
    try catalog.write { try insert($0, "5", #"{"any":[{"collection":1},{"collection":4}]}"#) }
}

@Test func sqliteRefusesRulesAndDeletionsThatLeaveNothingBehind() throws {
    let catalog = try makeChain()
    for rules in [#"{"collection":99}"#, #"{"collection":null}"#, #"{"collection":"x"}"#, "{", ""] {
        #expect(throws: DatabaseError.self, "\(rules)") { try catalog.write { try setRules($0, 4, rules) } }
    }
    #expect(throws: DatabaseError.self) {
        try catalog.write { try $0.execute(sql: "DELETE FROM smart_collections WHERE id = 1") }
    }
    #expect(try catalog.smartCollections().count == 4)
}

/// SQLite would turn these into the ID of a collection, but not find them in the rules later.
@Test(arguments: [#""2""#, "2.0", "true"])
func sqliteRefusesACollectionThatIsNotNamedByANumber(id: String) throws {
    let catalog = try makeChain()
    let before = try catalog.read(uses)
    let rules = #"{"collection":\#(id)}"#
    #expect(throws: DatabaseError.self) { try catalog.write { try insert($0, "5", rules) } }
    // `OR IGNORE` skips a row with a missing value instead of refusing it.
    #expect(throws: DatabaseError.self) {
        try catalog.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO smart_collections (name, rules) VALUES ('5', ?)", arguments: [rules])
        }
    }
    // The second one uses that collection already.
    for collection: Int64 in [3, 4] {
        #expect(throws: DatabaseError.self) { try catalog.write { try setRules($0, collection, rules) } }
    }
    #expect(try catalog.read(uses) == before)
}

/// Only a program that also changes the triggers can do this.
@Test func rulesThatDoNotFitTheTableAreAnError() throws {
    let catalog = try makeChain()
    try catalog.write { db in
        try db.execute(sql: """
            DROP TRIGGER prevent_smart_collection_uses_delete;
            DELETE FROM smart_collection_uses WHERE collection_id = 2;
            """)
    }
    #expect(throws: CatalogError.invalidStoredData) { try catalog.smartCollection(id: 2) }
    #expect(try catalog.smartCollection(id: 3).rules.usedCollectionIDs == [2])
}

// MARK: - Finding the items

private func makeLibrary(_ rules: [CollectionRule]) throws -> CatalogDatabase {
    let catalog = try makeDatabase()
    try catalog.write { db in
        try insertVolume(db)
        try insertRootFolder(db)
        for name in 1...3 { try insertMediaItem(db, displayName: "\(name)", canonicalName: "\(name)") }
        try db.execute(sql: """
            UPDATE media_items SET color_label = 'red' WHERE id = 2;
            INSERT INTO keywords (id, name, canonical_name) VALUES (1, 'a', 'a'), (2, 'b', 'b');
            INSERT INTO media_item_keywords VALUES (1, 1), (2, 1), (2, 2);
            """)
    }
    for (number, rule) in rules.enumerated() {
        _ = try catalog.createSmartCollection(named: CollectionName("\(number + 1)"), rules: RuleTree(rule))
    }
    return catalog
}

private func query(_ catalog: CatalogDatabase, _ ids: ClosedRange<Int64>) throws -> (sql: String, plan: [String]) {
    let query = SmartCollectionQuery(try ids.map { try catalog.smartCollection(id: $0) }).statement
    return (query.sql, try catalog.read { try queryPlan($0, query.sql, arguments: query.arguments) })
}

/// Every rung uses the one before twice, so each needs a layer of its own.
private let ladder = [.keyword(1, includesNested: false)] + (1...30).map { id in
    CollectionRule.any([.all([.collection(id), .label(.red)]), .all([.collection(id), .noKeyword])])
}

/// Copying a collection to both places would look up the keyword a thousand times here.
@Test func aCollectionThatIsUsedOftenIsWorkedOutOnce() async throws {
    let catalog = try makeLibrary(ladder)
    let (_, plan) = try query(catalog, 1...11)
    #expect(plan.filter { $0.contains("CO-ROUTINE layer") }.count == 10, "\(plan)")
    #expect(plan.filter { $0.contains("(keyword_id=?)") }.count == 1, "\(plan)")
    #expect(plan.filter { $0.hasPrefix("SCAN items") || $0.hasPrefix("SCAN media_items") }.count <= 11, "\(plan)")
}

/// The time grows faster than the number of layers, so there is a limit. It counts when the
/// photos are searched for: the collections themselves can be saved and read.
@Test func aCollectionCanNeedLayersUpToALimit() async throws {
    let catalog = try makeLibrary(ladder)
    let limit = Int64(CatalogDatabase.maxLayers)
    #expect(try await catalog.itemIDs(inSmartCollection: limit + 1) == [2])
    for id in [limit + 2, 31] {
        let tooMany = try catalog.smartCollection(id: id).reference
        await #expect(throws: CatalogError.smartCollectionTooLarge(tooMany)) {
            _ = try await catalog.itemIDs(inSmartCollection: id)
        }
    }
}

/// A layer that passed on everything from the ones before would make each one dearer.
@Test func eachLayerAddsEquallyMuchWork() throws {
    let catalog = try makeLibrary(ladder)
    let lengths = try (3...11 as ClosedRange<Int64>).map { id in
        let (sql, arguments) = SmartCollectionQuery(try (1...id).map { try catalog.smartCollection(id: $0) }).statement
        // `EXPLAIN` returns one row for each instruction of the program that SQLite runs.
        return try catalog.read { try Row.fetchAll($0, sql: "EXPLAIN " + sql, arguments: arguments).count }
    }
    let added = zip(lengths.dropFirst(), lengths).map { $0 - $1 }
    #expect(Set(added).count == 1, "\(added)")
}

/// Rules very deep inside each other are worked out in a layer, because SQLite refuses
/// more than 1000 levels. Nothing reads such a column of the collection that is opened, and
/// its rules would be tested twice.
@Test func theOpenedCollectionGetsNoColumn() throws {
    let deepest = 51 as Int64
    let chain = (1...deepest).map { id in (1...8).reduce(CollectionRule.collection(id)) { rule, _ in .not(rule) } }
    let catalog = try makeLibrary([.label(.red)] + chain)
    func layers(_ last: Int64) throws -> Int {
        try query(catalog, 1...last).plan.count { $0.contains("CO-ROUTINE layer") }
    }
    #expect(try layers(deepest) == 0)
    // Used by another one, it does need the column.
    #expect(try layers(deepest + 1) == 1)
}

/// "Not in" a collection that was forgotten would find everything, and nobody would notice.
/// Only a mistake in chidori can cause that, so it ends the app. The test runs the closure
/// in a process of its own.
@Test func aQueryWithoutACollectionThatItNeedsIsAProgrammingError() async {
    await #expect(processExitsWith: .failure) {
        _ = SmartCollectionQuery([
            SmartCollection(id: 2, name: try CollectionName("Some"), rules: try RuleTree(.not(.collection(1)))),
        ])
    }
    await #expect(processExitsWith: .failure) { _ = SmartCollectionQuery([]) }
}

/// Each search takes time for itself, and people often choose many keywords.
@Test func anyOfManyKeywordsIsOneSearch() async throws {
    let catalog = try makeLibrary([.any([
        .keyword(1, includesNested: false), .keyword(2, includesNested: true), .label(.blue),
        .keyword(2, includesNested: false), .keyword(1, includesNested: true),
    ])])
    let (_, plan) = try query(catalog, 1...1)
    #expect(plan.filter { $0.contains("(keyword_id=?)") }.count == 1, "\(plan)")
    #expect(try await catalog.itemIDs(inSmartCollection: 1) == [1, 2])
}

/// The items come in the order of the keywords' index. With another index, looking up
/// keywords took several times as long.
@Test func theItemsAreReadByID() throws {
    let catalog = try makeLibrary([
        .all([.label(nil), .not(.keyword(1, includesNested: true)), .noKeyword, .folder(1, includesSubfolders: true)]),
    ])
    let (_, plan) = try query(catalog, 1...1)
    #expect(plan.contains("SCAN items"), "\(plan)")
    #expect(plan.contains { $0.contains("links USING COVERING INDEX idx_media_item_keywords_keyword (keyword_id=?)") })
    #expect(plan.contains { $0.contains("links") && $0.contains("USING PRIMARY KEY (item_id=?)") }, "\(plan)")
}

/// How many steps SQLite takes to find the items of a rule. The same query on the same
/// catalog always takes equally many, unlike the time.
private func steps(_ catalog: CatalogDatabase, _ rule: CollectionRule) throws -> Int32 {
    let rules = try RuleTree(rule)
    let used = try rules.usedCollectionIDs.map { try catalog.smartCollection(id: $0) }
    let opened = SmartCollection(id: 99, name: try CollectionName("Opened"), rules: rules)
    let query = SmartCollectionQuery(used + [opened]).statement
    return try catalog.read { db in
        let statement = try db.makeStatement(sql: query.sql)
        _ = try Int64.fetchAll(statement, arguments: query.arguments)
        return sqlite3_stmt_status(statement.sqliteStatement, SQLITE_STMTSTATUS_VM_STEP, 0)
    }
}

/// 200 photos in the folder Trip, half of them in its subfolder Day.
private func makeTrip() throws -> CatalogDatabase {
    let catalog = try makeLibrary([])
    try catalog.write { db in
        try db.execute(sql: """
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (1, 1, 'Trip', 'Library/Trip', 'library/trip', 'indexed'),
                (1, 2, 'Day', 'Library/Trip/Day', 'library/trip/day', 'indexed');
            """)
        for number in 1...100 {
            for folder in [2, 3] as [Int64] {
                try insertMediaItem(db, folderID: folder, displayName: "IMG\(number)", canonicalName: "img\(number)")
            }
        }
    }
    return catalog
}

/// Many photos share a folder. So SQLite makes the list of folders once, and not for each
/// photo, also if another collection uses the rule twice.
@Test func thePathsOfTheFoldersAreSearchedOnce() throws {
    let trip = CollectionRule.pathContains(try pathText("trip")), day = CollectionRule.pathContains(try pathText("/Day/"))
    let border = CollectionRule.pathContains(try pathText("trip/img1"))
    // The number of lists: a text with something after its last slash can also end in the filename.
    // The texts of an "any of" group share one.
    for (rule, lists) in [
        (trip, 1), (day, 1), (border, 2), (.not(trip), 1), (.any([trip, .not(day), border]), 3), (.any([trip, day]), 1),
    ] {
        let catalog = try makeLibrary([rule, .any([.all([.collection(1), .label(.red)]), .not(.collection(1))])])
        for ids in [1...1, 1...2] as [ClosedRange<Int64>] {
            let (_, plan) = try query(catalog, ids)
            #expect(plan.filter { $0.hasPrefix("SCAN folders") }.count == lists, "\(plan)")
            #expect(plan.contains("SCAN items"), "\(plan)")
            // SQLite says so if it works out something for each row again.
            #expect(!plan.contains { $0.contains("CORRELATED") }, "\(plan)")
        }
    }
}

/// Both rules find the same 200 photos. Where the folder decides, the filename isn't searched.
@Test func aFilenameIsSearchedOnlyIfTheFolderDoesNotDecide() async throws {
    let catalog = try makeTrip()
    let byFolder = CollectionRule.pathContains(try pathText("TRIP"))
    let byFilename = CollectionRule.pathContains(try pathText("IMG"))
    for (number, rule) in [byFolder, byFilename].enumerated() {
        _ = try catalog.createSmartCollection(named: CollectionName("Some \(number)"), rules: RuleTree(rule))
        #expect(try await catalog.itemIDs(inSmartCollection: Int64(number + 1)) == Array(4...203))
    }
    // The other way around, the filenames would find theirs first and take fewer steps.
    #expect(try steps(catalog, byFolder) < steps(catalog, byFilename))
}

/// Most photos are in none of the folders where one of the texts reaches into the filename.
/// One look into a list shows that, however many texts the group has.
@Test func moreTextsThatReachIntoTheFilenameAreNoMoreWorkForEachPhoto() throws {
    let catalog = try makeTrip()
    func steps(textCount: Int) throws -> Int32 {
        try ChidoriPersistenceTests.steps(catalog, .any((1...textCount).map { .pathContains(try pathText("Winter\($0)/IMG")) }))
    }
    let photoCount: Int32 = 203, added: Int32 = 10
    #expect(try steps(textCount: 2 + Int(added)) - steps(textCount: 2) < photoCount * added)
}

/// The user can add the rules in any order. If a cheap rule decides for every item, SQLite
/// never gets to the dear one beside it, also in groups and in a collection that is used.
@Test func theOrderOfTheRulesDoesNotChangeTheWork() throws {
    let keyword = CollectionRule.keyword(1, includesNested: false)
    let catalog = try makeLibrary([.any([.noKeyword, keyword])])
    // With only three items, looking for keywords is as cheap as anything else.
    try catalog.write { db in
        for name in 4...100 { try insertMediaItem(db, displayName: "\(name)", canonicalName: "\(name)") }
        try db.execute(sql: "INSERT INTO media_item_keywords SELECT id, 1 FROM media_items WHERE id > 3")
    }
    let inFolder = CollectionRule.folder(1, includesSubfolders: true)
    let dear: [CollectionRule] = [
        .not(keyword), .noKeyword, .numberOfKeywords(.moreThan(try number(0))), .not(.any([keyword, .keyword(2, includesNested: true)])), .not(.collection(1)),
    ]
    func expectCheapFirst(_ group: ([CollectionRule]) -> CollectionRule, _ cheap: CollectionRule, _ dear: CollectionRule) throws {
        let both = try steps(catalog, group([cheap, dear]))
        #expect(try steps(catalog, group([dear, cheap])) == both, "\(cheap), \(dear)")
        #expect(try both < steps(catalog, dear), "\(cheap), \(dear)")
    }
    for dear in dear {
        for nothing in [CollectionRule.label(.green), .not(inFolder)] {
            try expectCheapFirst(CollectionRule.all, nothing, dear)
        }
        for everything in [CollectionRule.kind(.photo), inFolder] {
            try expectCheapFirst(CollectionRule.any, everything, dear)
            try expectCheapFirst({ .not(.any($0)) }, everything, dear)
        }
    }
    // Searching filenames comes between the folders and the keywords.
    let inNoPath = CollectionRule.pathContains(try pathText("x"))
    for nothing in [CollectionRule.label(.green), .not(inFolder)] {
        try expectCheapFirst(CollectionRule.all, nothing, inNoPath)
    }
    // For so few photos, looking for any keyword takes no more steps than making the list of folders.
    for dear in dear where dear != .noKeyword { try expectCheapFirst(CollectionRule.all, inNoPath, dear) }
    // Only one item has the second keyword, but asking for any keyword looks at each item.
    try expectCheapFirst(CollectionRule.any, .not(.keyword(2, includesNested: false)), .noKeyword)
    // Several keywords of a group are looked up at once, and that comes last too.
    for others in [CollectionRule.kind(.photo), inFolder] {
        let keywords = [keyword, .keyword(2, includesNested: false)]
        #expect(try steps(catalog, .any(keywords + [others])) < steps(catalog, .any(keywords)))
    }
}

/// A shared collection is a value that SQLite works out, not a condition in `WHERE`. For a
/// plain `AND` or `OR` between columns, it would work out all parts for every item. These
/// rules are equally cheap, so they stay in this order.
@Test func aSharedCollectionStopsAtTheFirstRuleThatDecides() throws {
    let never = CollectionRule.label(.green), always = CollectionRule.kind(.photo)
    let manyTrue = Array(repeating: always, count: 20), manyFalse = Array(repeating: never, count: 20)
    let catalog = try makeLibrary([
        .all([never] + manyTrue), .all(manyTrue + [never]), .any([always] + manyFalse), .any(manyFalse + [always]),
    ])
    func shared(_ id: Int64) throws -> Int32 {
        try steps(catalog, .any([.collection(id), .not(.collection(id))]))
    }
    #expect(try shared(1) < shared(2))
    #expect(try shared(3) < shared(4))
}

@Test func theSavedOrderOfTheRulesStays() async throws {
    let keyword = CollectionRule.keyword(1, includesNested: false)
    let rule = CollectionRule.all([.noKeyword, .not(.any([keyword, .kind(.video)])), .label(nil)])
    let catalog = try makeLibrary([rule])
    #expect(try await catalog.itemIDs(inSmartCollection: 1) == [3])
    #expect(try catalog.smartCollection(id: 1).rules.root == rule)
}

/// The most that is allowed still works, and one more is an error of its own.
@Test func aCollectionCanUseManyOthersUpToALimit() async throws {
    let limit = Int64(CatalogDatabase.maxNeededCollections)
    // Nine levels in each of a hundred collections, all put into one another.
    let chain = (1...limit).map { id in (1...8).reduce(CollectionRule.collection(id)) { rule, _ in .not(rule) } }
    let catalog = try makeLibrary([.label(.red)] + chain)
    #expect(try await catalog.itemIDs(inSmartCollection: limit) == [2])
    let tooMany = try catalog.smartCollection(id: limit + 1).reference
    await #expect(throws: CatalogError.smartCollectionTooLarge(tooMany)) {
        _ = try await catalog.itemIDs(inSmartCollection: limit + 1)
    }
}

/// A text that can end in the filename needs two lists of folders, more SQL than any other rule.
@Test(arguments: [
    (CollectionRule.keyword(1, includesNested: true), [1, 2]), (.pathContains(try pathText("/1")), [1]),
] as [(CollectionRule, [Int64])])
func moreRulesThanSQLiteCanDoAreAnErrorOfTheirOwn(rule: CollectionRule, found: [Int64]) async throws {
    let widest = CollectionRule.any(Array(repeating: rule, count: RuleTree.maxRuleCount - 1))
    let catalog = try makeLibrary(
        Array(repeating: widest, count: 5) + [.any((1...4).map { .collection($0) }), .any((1...5).map { .collection($0) })])
    #expect(try await catalog.itemIDs(inSmartCollection: 6) == found)
    let tooMany = try catalog.smartCollection(id: 7).reference
    await #expect(throws: CatalogError.smartCollectionTooLarge(tooMany)) {
        _ = try await catalog.itemIDs(inSmartCollection: 7)
    }
}

/// Without its triggers, a catalog can have a loop. chidori never makes one.
@Test func aLoopInADamagedCatalogIsAnError() async throws {
    let catalog = try makeLibrary([.label(.red), .collection(1), .not(.collection(2)), .collection(2)])
    try await catalog.dbQueue.write { db in
        try db.execute(sql: "DROP TRIGGER check_new_smart_collection_use")
        try setRules(db, 1, #"{"collection":3}"#)
    }
    for id in 1...4 as ClosedRange<Int64> {
        await #expect(throws: CatalogError.invalidStoredData) { _ = try await catalog.itemIDs(inSmartCollection: id) }
    }
}

/// chidori never deletes a folder, but something else can. "Not in" it would find everything.
@Test func aSmartCollectionSaysWhichFolderIsGone() async throws {
    let catalog = try makeLibrary([])
    try await catalog.dbQueue.write { db in
        try db.execute(sql: """
            INSERT INTO folders (volume_id, parent_id, display_name, display_path, canonical_key, index_state)
            VALUES (1, 1, 'Trip', 'Library/Trip', 'library/trip', 'indexed')
            """)
    }
    let notTrip = try catalog.createSmartCollection(
        named: CollectionName("Not Trip"), rules: RuleTree(.not(.folder(2, includesSubfolders: true))))
    let reference = try catalog.collectionTree().collection(id: notTrip.id)
    let user = try catalog.createSmartCollection(
        named: CollectionName("Photos"), rules: RuleTree(.all([.kind(.photo), .collection(notTrip.id)])))
    #expect(try await catalog.itemIDs(inSmartCollection: user.id) == [1, 2, 3])

    try await catalog.dbQueue.write { try $0.execute(sql: "DELETE FROM folders WHERE id = 2") }
    for id in [notTrip.id, user.id] {
        await #expect(throws: CatalogError.deletedTargets([.folder(2)], of: reference)) {
            _ = try await catalog.itemIDs(inSmartCollection: id)
        }
    }
}

/// A used collection is as important as the one that is opened.
@Test func aUsedCollectionWithUnknownRulesIsNamed() async throws {
    let catalog = try makeLibrary([.label(.red), .not(.collection(1)), .label(.red)])
    try await catalog.dbQueue.write { try setRules($0, 1, #"{"rating":3}"#) }
    let reference = CollectionReference(id: 1, name: try CollectionName("1"))
    await #expect(throws: CatalogError.unreadableSmartCollection(reference)) {
        _ = try await catalog.itemIDs(inSmartCollection: 2)
    }
    #expect(try await catalog.itemIDs(inSmartCollection: 3) == [2])
}

/// The last change of the rules cancels the count of those before.
@Test(arguments: ["items", "count"])
func aCanceledSmartCollectionStopsInTheMiddleOfTheSearch(search: String) async throws {
    let catalog = try makeLibrary([.label(.red)])
    try await catalog.dbQueue.write { db in
        // As in `aCanceledFilterStopsInTheMiddleOfTheSearch`.
        db.trace { event in
            guard "\(event)".contains("media_items") else { return }
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    let read = Task {
        if search == "items" {
            _ = try await catalog.itemIDs(inSmartCollection: 1)
        } else {
            _ = try await catalog.matchCount(of: RuleTree(.label(.red)), editing: 1)
        }
    }
    await #expect(throws: CancellationError.self) { try await read.value }
}

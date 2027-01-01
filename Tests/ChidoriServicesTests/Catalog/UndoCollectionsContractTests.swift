// Covers features/collections/undo-collections.feature.
import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Smart collections beside the photos of `UndoTest`. `change` goes into the history, and what `catalog`
/// changes itself doesn't.
private struct UndoCollections {
    let test: UndoTest
    let service: SmartCollections
    let red = CollectionRule.label(.red)

    var catalog: CatalogDatabase { test.catalog }
    var changes: UndoableChanges { test.changes }

    init() throws {
        test = try UndoTest()
        service = SmartCollections(catalog: test.catalog, writer: test.catalog)
    }

    @discardableResult
    func change(
        _ action: UndoHistory.CollectionAction, _ change: @escaping @Sendable (SmartCollections) throws -> CollectionChange
    ) async throws -> Int64 {
        let service = service
        return try await changes.make { try $0.changeCollections(action) { try change(service) } }.id
    }

    func collection(_ name: String, _ rule: CollectionRule? = nil, in folderID: Int64? = nil) throws -> Int64 {
        try catalog.createSmartCollection(
            named: CollectionName(name), rules: RuleTree(rule ?? red), inFolder: folderID).id
    }

    func folder(_ name: String, in parentID: Int64? = nil) throws -> Int64 {
        try catalog.createCollectionFolder(named: CollectionName(name), inFolder: parentID).id
    }

    /// Everything that the three tables have, byte for byte, by what it is about.
    func tables() throws -> [String: String] {
        try catalog.read { db in
            try Row.fetchAll(db, sql: """
                SELECT 'folder ' || id, quote(parent_id) || quote(CAST(name AS BLOB)) || quote(CAST(canonical_name AS BLOB))
                FROM collection_folders
                UNION ALL SELECT 'collection ' || id, quote(folder_id) || quote(CAST(name AS BLOB))
                    || quote(CAST(canonical_name AS BLOB)) || quote(CAST(rules AS BLOB))
                FROM smart_collections
                UNION ALL SELECT 'use ' || collection_id || ' ' || used_id, '' FROM smart_collection_uses
                """).reduce(into: [:]) { $0[$1[0]] = $1[1] }
        }
    }

    func entry(_ id: Int64, isFolder: Bool = false) throws -> CollectionEntry {
        let tree = try service.tree()
        return isFolder ? .folder(try tree.folder(id: id)) : .collection(try tree.collection(id: id))
    }
}

/// Alps uses Italy, and Italy uses Printed. So the order matters in which they come back.
@Test func aDeletedFolderComesBackWithEverythingInIt() async throws {
    let world = try UndoCollections()
    let outside = try world.folder("Archive")
    let trips = try world.folder("Trips", in: outside)
    let europe = try world.folder("Europe", in: trips)
    let printed = try world.collection("Printed", in: europe)
    let italy = try world.collection("Italy", .not(.collection(printed)), in: trips)
    let alps = try world.collection("Alps", .any([.collection(italy), .collection(printed)]), in: europe)
    let before = try world.tables()
    let contents = try world.service.tree().contents(of: trips)
    try await world.change(.delete) { try $0.deleteFolder(trips, expecting: contents) }
    let after = try world.tables()
    #expect(after.keys.sorted() == ["folder \(outside)"])
    for _ in 1...2 {
        let undone = try #require(try await world.changes.undo())
        #expect(undone.action == .collections(.delete, isFolder: true) && undone.undone.refusal == nil)
        #expect(try world.tables() == before)
        #expect(try world.service.collection(alps).rules.usedCollectionIDs == [italy, printed])
        _ = try #require(try await world.changes.redo())
        #expect(try world.tables() == after)
    }
}

/// Rules may name a keyword that is gone (decision 0023, section 4), so that is no reason to refuse.
@Test func aCollectionWithADeletedKeywordComesBack() async throws {
    let world = try UndoCollections()
    let rome = try #require(try await world.test.add("Rome", to: 1).newKeywords.first).id
    let id = try world.collection("Rome", .keyword(rome, includesNested: true))
    _ = try await world.changes.deleteKeyword(rome)
    try await world.change(.delete) { try $0.delete(id) }
    #expect(try await world.changes.undo()?.undone.refusal == nil)
    await #expect(throws: CatalogError.self) { try await world.catalog.itemIDs(inSmartCollection: id) }
    _ = try await world.changes.undo()
    #expect(try await world.catalog.itemIDs(inSmartCollection: id) == [1])
}

/// The same for what it compares of a folder's name, and of one in it.
@Test func aNameThatIsComparedInBrokenTextComesBackAsItWas() async throws {
    let world = try UndoCollections()
    let trips = try world.folder("Trips")
    let italy = try world.folder("Italy", in: trips)
    try world.catalog.write {
        try $0.execute(sql: "UPDATE collection_folders SET canonical_name = CAST(x'74FF' AS TEXT)")
    }
    let before = try world.tables()
    let contents = CollectionFolderContents(folderIDs: [trips, italy], collectionIDs: [])
    try await world.change(.delete) { try $0.deleteFolder(trips, expecting: contents) }
    #expect(try await world.changes.undo()?.undone.refusal == nil)
    #expect(try world.tables() == before)
}

/// As if a newer version had written it, or something that knows nothing of UTF-8.
@Test(arguments: [
    #"rules = '{"stamp":1}'"#, "name = CAST(x'52FF6F' AS TEXT)", "canonical_name = CAST(x'6974FF' AS TEXT)",
    #"rules = '{"stamp":{"collection":2}}'"#,
])
func whatThisVersionCannotReadComesBackAsItWas(change: String) async throws {
    let world = try UndoCollections()
    let id = try world.collection("Italy")
    _ = try world.collection("Used")
    try world.catalog.write { try $0.execute(sql: "UPDATE smart_collections SET \(change) WHERE id = 1") }
    let before = try world.tables()
    try await world.change(.delete) { try $0.delete(id) }
    #expect(try await world.changes.undo()?.undone.refusal == nil)
    #expect(try world.tables() == before)
    let (name, rules) = (try CollectionName("New"), try RuleTree(world.red))
    try await world.change(.edit) { try $0.change(id, to: name, movingTo: nil, rules: rules) }
    #expect(try await world.changes.undo()?.undone.refusal == nil)
    #expect(try world.tables() == before)
}

// MARK: - Undo that no longer fits

private enum Since: CaseIterable {
    case newIsUsed, newHasOtherRules, newIsGone, newFolderHasSomething, newFolderHasOtherName
    case renamedHasOtherRules, oldNameIsTaken, oldPlaceIsGone, oldPlaceIsInside, usedIsGone, loop
    case deletedNameIsTaken, deletedPlaceIsGone, deletedUsedIsGone, deletedFolderNameIsTaken

    /// Makes a change, and then another one that the history doesn't know. Returns why undo refuses.
    func make(in world: UndoCollections) async throws -> CatalogError {
        let catalog = world.catalog
        let (rome, red) = (try CollectionName("Rome"), try RuleTree(world.red))
        switch self {
        case .newIsUsed, .newHasOtherRules, .newIsGone:
            let id = try await world.change(.create) { try $0.save(red, as: rome) }
            switch self {
            case .newIsUsed:
                let user = try world.collection("User", .collection(id))
                return .smartCollectionInUse(by: [try catalog.collectionTree().collection(id: user)])
            case .newIsGone:
                try catalog.deleteSmartCollection(id)
                return .smartCollectionNotFound(id)
            default:
                try catalog.setRules(RuleTree(.noKeyword), ofSmartCollection: id)
                return .collectionEntryChanged(try world.entry(id))
            }
        case .newFolderHasSomething, .newFolderHasOtherName:
            let id = try await world.change(.create) { try $0.createFolder(named: rome, inFolder: nil) }
            if self == .newFolderHasOtherName {
                let old = try world.entry(id, isFolder: true)
                try catalog.renameCollectionFolder(id, to: CollectionName("Roma"))
                return .collectionEntryChanged(old)
            }
            return .collectionFolderChanged(
                .init(folderIDs: [id], collectionIDs: [try world.collection("Inside", in: id)]))
        case .renamedHasOtherRules, .oldNameIsTaken:
            let italy = try world.entry(world.collection("Italy"))
            try await world.change(.rename) { try $0.rename(italy, to: rome) }
            if self == .renamedHasOtherRules {
                try catalog.setRules(RuleTree(.noKeyword), ofSmartCollection: italy.id)
                return .collectionEntryChanged(try world.entry(italy.id))
            }
            return .collectionNameTaken(by: try world.entry(world.folder("ITALY"), isFolder: true))
        case .oldPlaceIsGone:
            let trips = try world.folder("Trips")
            let italy = try world.entry(world.collection("Italy", in: trips))
            try await world.change(.move) { try $0.move(italy, toFolder: nil) }
            try catalog.deleteCollectionFolder(trips, expecting: catalog.collectionTree().contents(of: trips))
            return .collectionFolderNotFound(trips)
        case .oldPlaceIsInside:
            let trips = try world.folder("Trips")
            let europe = try world.entry(world.folder("Europe", in: trips), isFolder: true)
            try await world.change(.move) { try $0.move(europe, toFolder: nil) }
            try catalog.moveCollectionFolder(trips, toFolder: europe.id)
            return .collectionFolderInsideItself(europe.id)
        case .usedIsGone, .loop:
            let used = try world.collection("Used")
            let id = try world.collection("Italy", .collection(used))
            try await world.change(.edit) { try $0.change(id, to: rome, movingTo: nil, rules: red) }
            if self == .usedIsGone {
                try catalog.deleteSmartCollection(used)
                return .smartCollectionNotFound(used)
            }
            try catalog.setRules(RuleTree(.collection(id)), ofSmartCollection: used)
            let tree = try catalog.collectionTree()
            return .smartCollectionLoop([try tree.collection(id: id), try tree.collection(id: used)])
        case .deletedNameIsTaken, .deletedPlaceIsGone, .deletedUsedIsGone:
            let used = try world.collection("Used")
            let trips = try world.folder("Trips")
            let id = try world.collection("Italy", .not(.collection(used)), in: trips)
            try await world.change(.delete) { try $0.delete(id) }
            switch self {
            case .deletedNameIsTaken:
                return .collectionNameTaken(by: try world.entry(world.collection("italy", in: trips)))
            case .deletedPlaceIsGone:
                try catalog.deleteCollectionFolder(trips, expecting: catalog.collectionTree().contents(of: trips))
                return .collectionFolderNotFound(trips)
            default:
                try catalog.deleteSmartCollection(used)
                return .smartCollectionNotFound(used)
            }
        case .deletedFolderNameIsTaken:
            let trips = try world.folder("Trips")
            _ = try world.collection("Italy", in: trips)
            let contents = try catalog.collectionTree().contents(of: trips)
            try await world.change(.delete) { try $0.deleteFolder(trips, expecting: contents) }
            return .collectionNameTaken(by: try world.entry(world.collection("Trips")))
        }
    }
}

@Test(arguments: Since.allCases)
private func undoThatNoLongerFitsChangesNothing(since: Since) async throws {
    let world = try UndoCollections()
    try await world.test.label(.red, 1)
    let reason = try await since.make(in: world)
    let before = try world.tables()
    let result = try #require(try await world.changes.undo())
    #expect(result.undone.refusal == reason)
    #expect(result.undone.change.isEmpty)
    #expect(try world.tables() == before)
    // It is used up, so that those before it can still be undone (decision 0021, section 4).
    #expect(await world.changes.state == .init(undo: .setLabel(.red)))
}

/// IDs are never used again, so only something else can have put it back.
@Test func aDeletedCollectionThatIsThereAgainStaysAsItIs() async throws {
    let world = try UndoCollections()
    let id = try world.collection("Italy")
    try await world.change(.delete) { try $0.delete(id) }
    try world.catalog.write {
        try $0.execute(sql: """
            INSERT INTO smart_collections (id, name, canonical_name, rules) VALUES (1, 'Rome', 'rome', '{"keyword":null}')
            """)
    }
    let before = try world.tables()
    #expect(try await world.changes.undo()?.undone.refusal == .collectionEntryChanged(world.entry(id)))
    #expect(try world.tables() == before)
}

@Test func anUndoThatCannotBeWrittenCanBeTriedAgain() async throws {
    let world = try UndoCollections()
    let trips = try world.folder("Trips")
    _ = try world.collection("Italy", in: trips)
    let before = try world.tables()
    let contents = try world.service.tree().contents(of: trips)
    try await world.change(.delete) { try $0.deleteFolder(trips, expecting: contents) }
    // The folder can be saved, and then what is in it can't.
    try world.catalog.write { try $0.execute(sql: """
        CREATE TRIGGER fail BEFORE INSERT ON smart_collections BEGIN SELECT RAISE(ABORT, 'test'); END
        """) }
    await #expect(throws: CatalogError.storageFailure) { try await world.changes.undo() }
    #expect(try world.tables().isEmpty)
    try world.catalog.write { try $0.execute(sql: "DROP TRIGGER fail") }
    _ = try await world.changes.undo()
    #expect(try world.tables() == before)
}

// MARK: - Random changes

/// Makes random changes. Few names, so that many are taken.
private struct RandomChanges {
    let world: UndoCollections
    /// Library, Trip and Day in it, and Gone, which is missing.
    let folderIDs: [Int64]
    var random: SplitMix64

    init(seed: UInt64) throws {
        world = try UndoCollections()
        let (catalog, root) = (world.catalog, world.test.root)
        func folder(_ path: String, in parentID: Int64) throws -> Int64 {
            try catalog.upsertFolder(
                volumeID: root.volumeID, parentID: parentID, path: RelativePath(path), foundBy: .indexJob).id
        }
        let trip = try folder("Library/Trip", in: root.id)
        let gone = try folder("Library/Gone", in: root.id)
        folderIDs = [root.id, trip, try folder("Library/Trip/Day", in: trip), gone]
        _ = try catalog.setFolderColorLabel(folderID: gone, label: .green)
        _ = try catalog.markFolderMissing(folderID: gone)
        random = SplitMix64(seed: seed)
    }

    private mutating func name() throws -> String { ["Rome", "Italy", "Trips", "Alps", "Day"].randomElement(using: &random) ?? "" }

    private mutating func rules(_ collectionIDs: [Int64], _ keywordIDs: [Int64]) throws -> RuleTree {
        var rules: [CollectionRule] = [.label([.red, .blue, nil].randomElement(using: &random) ?? nil)]
        if let id = collectionIDs.randomElement(using: &random) { rules.append(.not(.collection(id))) }
        if let id = keywordIDs.randomElement(using: &random) { rules.append(.keyword(id, includesNested: true)) }
        return try RuleTree(.any(Array(rules.shuffled(using: &random).prefix(2))))
    }

    /// One change to smart collections or their folders. The closure can run anywhere.
    mutating func collectionChange() throws
        -> (action: UndoHistory.CollectionAction, make: @Sendable (SmartCollections) throws -> CollectionChange) {
        let tree = try world.service.tree()
        let keywordIDs = try world.test.keywords.all().keywords.map(\.id)
        let name = try CollectionName(name())
        let rules = try rules(tree.collections.map(\.id), keywordIDs)
        let place = (tree.folders.map(\.id) + [nil, nil]).randomElement(using: &random) ?? nil
        let collection = tree.collections.randomElement(using: &random)
        let folder = tree.folders.randomElement(using: &random)
        let entry = Bool.random(using: &random) ? folder.map(CollectionEntry.folder) : collection.map(CollectionEntry.collection)
        switch (Int.random(in: 0..<10, using: &random), entry, collection, folder) {
        case (0...1, _, _, _): return (.create, { try $0.createFolder(named: name, inFolder: place) })
        case (2, _, let collection?, _): return (.duplicate, { try $0.duplicate(collection.id) })
        case (3, let entry?, _, _): return (.rename, { try $0.rename(entry, to: name) })
        case (4, let entry?, _, _): return (.move, { try $0.move(entry, toFolder: place) })
        case (5...6, _, let collection?, _):
            return (.edit, { try $0.change(collection.id, to: name, movingTo: .init(folderID: place), rules: rules) })
        case (7, _, let collection?, _): return (.delete, { try $0.delete(collection.id) })
        case (8, _, _, let folder?):
            let contents = try tree.contents(of: folder.id)
            return (.delete, { try $0.deleteFolder(folder.id, expecting: contents) })
        default: return (.create, { try $0.save(rules, as: name, inFolder: place) })
        }
    }

    /// One change to photos, folders or keywords.
    mutating func photoChange() async throws {
        let ids = Set((0..<2).map { _ in Int64.random(in: 1...4, using: &random) }).sorted()
        let photos = try world.catalog.mediaItems(ids: ids)
        let keywords = try world.test.keywords.all().keywords
        let (keyword, other) = (keywords.randomElement(using: &random), keywords.randomElement(using: &random))
        let changes = world.changes
        switch (Int.random(in: 0..<10, using: &random), keyword) {
        case (0...1, _):
            _ = try await changes.setColorLabels(photos, label: [.red, .blue, nil].randomElement(using: &random) ?? nil)
        case (2, _): _ = try await changes.setRatings(photos, rating: .stars(.three))
        case (3, let keyword?): _ = try await changes.removeKeyword(keyword.id, from: photos)
        case (4, let keyword?): _ = try await changes.renameKeyword(keyword.id, to: name())
        case (5, let keyword?): _ = try await changes.moveKeyword(keyword.id, into: other?.id)
        case (6, let keyword?): _ = try await changes.deleteKeyword(keyword.id)
        case (8...9, _):
            // Now and then one is gone from the catalog, which ends the change there.
            let some = (folderIDs + [999]).shuffled(using: &random).prefix(Int.random(in: 1...3, using: &random))
            _ = try await changes.setFolderLabels(
                Array(some), label: [.red, .blue, nil].randomElement(using: &random) ?? nil)
        default:
            let choices = try KeywordPath.list(in: "\(name()) > \(name())").map { KeywordChoice.new($0, inside: nil) }
            _ = try await changes.addKeywords(choices, to: photos)
        }
    }

    /// Everything that the user can change, in one place.
    func state() throws -> [String: String] {
        try world.tables().merging(["photos": "\(world.test.state())"]) { first, _ in first }
            .merging(try world.catalog.mediaItems(ids: [1, 2, 3, 4]).map { ("rating \($0.id)", "\($0.rating)") }) { $1 }
            .merging(try folderIDs.map { ("label of \($0)", "\(try world.catalog.folder(id: $0)?.colorLabel as Any)") }) { $1 }
    }
}

/// Without changes from elsewhere, each undo and redo leads to exactly what was there, and none is refused.
@Test(arguments: 1...12)
private func changesOfAllKindsAreUndoneAndRedoneInAnyOrder(seed: UInt64) async throws {
    var changes = try RandomChanges(seed: seed)
    let history = changes.world.changes
    var undoSteps: [(before: [String: String], after: [String: String])] = []
    var redoSteps = undoSteps
    var (refusedCount, undoneCount) = (0, 0)
    // The history has room for 100.
    for number in 1...90 {
        let before = try changes.state()
        do {
            if Bool.random(using: &changes.random) {
                let (action, make) = try changes.collectionChange()
                try await changes.world.change(action, make)
            } else {
                try await changes.photoChange()
            }
        } catch is CatalogError {
            refusedCount += 1
            #expect(try changes.state() == before)
        }
        let after = try changes.state()
        if after != before {
            undoSteps.append((before, after))
            redoSteps = []
        }
        guard Int.random(in: 0..<4, using: &changes.random) == 0 || number == 90 else { continue }
        for _ in 0..<(number == 90 ? undoSteps.count : Int.random(in: 1...6, using: &changes.random)) {
            let isRedo = number < 90 && Int.random(in: 0..<3, using: &changes.random) == 0
            let step = isRedo ? redoSteps.popLast() : undoSteps.popLast()
            let result = try await isRedo ? history.redo() : history.undo()
            try #require((result == nil) == (step == nil), "step \(number)")
            guard let result, let step else { continue }
            #expect(result.undone.refusal == nil && result.undone.leftOutCount == 0, "step \(number): \(result.action)")
            try #require(try changes.state() == (isRedo ? step.after : step.before), "step \(number): \(result.action)")
            if isRedo { undoSteps.append(step) } else { redoSteps.append(step) }
            undoneCount += 1
        }
    }
    #expect(await history.state.undo == nil)
    #expect(refusedCount > 0 && undoneCount > 30)
}

/// Something else changes the same smart collections and folders all the time. Undo and redo then do
/// all of their step or nothing, and never touch what isn't as the step left it.
@Test func undoNeverTouchesWhatSomethingElseHasChanged() async throws {
    var (refusedCount, undoneCount) = (0, 0)
    for seed in 1...25 as ClosedRange<UInt64> {
        var changes = try RandomChanges(seed: seed)
        let world = changes.world
        typealias Step = [String: (before: String?, after: String?)]
        func difference(_ old: [String: String], _ new: [String: String]) -> Step {
            Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.reduce(into: [:]) { $0[$1] = (old[$1], new[$1]) }
        }
        var (undoSteps, redoSteps): ([Step], [Step]) = ([], [])
        for _ in 1...60 {
            let before = try world.tables()
            let isUndo = Int.random(in: 0..<3, using: &changes.random) == 0
            guard isUndo else {
                let (action, make) = try changes.collectionChange()
                let isElsewhere = Int.random(in: 0..<4, using: &changes.random) == 0
                do {
                    if isElsewhere { _ = try make(world.service) } else { try await world.change(action, make) }
                } catch is CatalogError { continue }
                let step = difference(before, try world.tables())
                if !isElsewhere, !step.isEmpty {
                    undoSteps.append(step)
                    redoSteps = []
                }
                continue
            }
            let isRedo = Bool.random(using: &changes.random)
            let step = isRedo ? redoSteps.popLast() : undoSteps.popLast()
            guard let result = try await isRedo ? world.changes.redo() : world.changes.undo() else {
                #expect(step == nil)
                continue
            }
            let expected = try #require(step)
            let done = difference(before, try world.tables())
            guard result.undone.refusal == nil else {
                #expect(done.isEmpty, "seed \(seed): refused, but something changed")
                refusedCount += 1
                continue
            }
            // What is `after` a step is there before its undo, and the other way around.
            #expect(done.mapValues(\.before) == expected.mapValues(\.after), "seed \(seed): \(result.action)")
            #expect(done.mapValues(\.after) == expected.mapValues(\.before), "seed \(seed): \(result.action)")
            if isRedo { undoSteps.append(done) } else { redoSteps.append(done) }
            undoneCount += 1
        }
    }
    #expect(refusedCount > 20 && undoneCount > 100, "\(refusedCount) refused, \(undoneCount) done")
}

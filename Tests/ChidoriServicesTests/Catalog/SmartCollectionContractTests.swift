// Covers features/collections/smart-collections.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogStore & CatalogWriter & KeywordCatalog & SmartCollectionCatalog

private struct Library {
    let catalog: any Catalog
    let root: Int64
    let red = CollectionRule.label(.red)

    init(_ kind: CatalogKind) throws {
        catalog = try #require(try kind.make() as? any Catalog)
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")
        )).id
    }

    @discardableResult
    func create(_ name: String, _ rule: CollectionRule) throws -> SmartCollection {
        try catalog.createSmartCollection(named: CollectionName(name), rules: RuleTree(rule))
    }

    func setRule(_ rule: CollectionRule, of collection: SmartCollection) throws {
        try catalog.setRules(RuleTree(rule), ofSmartCollection: collection.id)
    }

    /// Everything about all collections.
    func state() throws -> [SmartCollection] {
        try catalog.smartCollections().map { try catalog.smartCollection(id: $0.id) }
    }

    /// Gives a keyword to a new photo.
    func addKeyword(_ name: String) throws -> Int64 {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: 1, folderID: root, kind: .photo, path: RelativePath("Library/\(name)"),
            metadata: .photo(PhotoMetadata()), fileSize: 1, modifiedAt: 1, dateAdded: 1)])
        let photo = try #require(try catalog.mediaItems(inFolder: root).last)
        let change = try catalog.addKeywords([.new(KeywordPath(KeywordName(name)), inside: nil)], to: [photo])
        return try #require(change.newKeywords.first).id
    }
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionIsSavedWithItsNameAndRules(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    #expect(try catalog.smartCollections().isEmpty)
    let rome = try library.addKeyword("Rome")

    let printed = try library.create("Already printed", library.red)
    let range = try #require(CaptureDateRange(from: -5, before: 1_700_000_000_000))
    let italy = try library.create(" Italy ", .all([
        .any([.keyword(rome, includesNested: true), .noKeyword, .folder(library.root, includesSubfolders: true)]),
        .not(.collection(printed.id)), .captured(range), .kind(.photo), .label(nil),
    ]))
    #expect(italy.name.text == "Italy")
    #expect(try catalog.smartCollections() == [printed.reference, italy.reference])
    #expect(try library.state() == [printed, italy])

    // The name is only a name: a new one changes no rule.
    try catalog.renameSmartCollection(printed.id, to: CollectionName("Printed"))
    #expect(try library.state().map(\.name.text) == ["Printed", "Italy"])
    #expect(try library.state().map(\.rules) == [printed.rules, italy.rules])

    try library.setRule(.not(library.red), of: italy)
    #expect(try catalog.smartCollection(id: italy.id).rules.root == .not(library.red))
    #expect(try catalog.smartCollection(id: italy.id).name.text == "Italy")
}

/// Saving in the editor changes both or neither.
@Test(arguments: CatalogKind.allCases)
func theNameAndTheRulesChangeTogether(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let printed = try library.create("Already printed", library.red)
    let italy = try library.create("Italy", .not(.collection(printed.id)))
    let blue = try RuleTree(.label(.blue))
    let changed = try catalog.changeSmartCollection(printed.id, to: CollectionName("Printed"), movingTo: nil, rules: blue)
    #expect(changed == SmartCollection(id: printed.id, name: try CollectionName("Printed"), rules: blue))
    let before = try library.state()
    #expect(before == [changed, italy])

    let new = try CollectionName("New")
    // The user reads the name that was just typed.
    let renamed = CollectionReference(id: printed.id, name: new)
    for (name, rule, error) in [
        (new, .collection(italy.id), CatalogError.smartCollectionLoop([renamed, italy.reference])),
        (new, .keyword(99, includesNested: false), .keywordNotFound(99)),
        (new, .folder(99, includesSubfolders: false), .folderNotFound(99)),
        (italy.name, library.red, .collectionNameTaken(by: .collection(italy.reference))),
    ] as [(CollectionName, CollectionRule, CatalogError)] {
        #expect(throws: error) { try catalog.changeSmartCollection(printed.id, to: name, movingTo: nil, rules: RuleTree(rule)) }
        #expect(try library.state() == before)
    }
    #expect(throws: CatalogError.smartCollectionNotFound(99)) {
        try catalog.changeSmartCollection(99, to: new, movingTo: nil, rules: blue)
    }
}

/// The new name can be taken in the old folder, and the old one in the new folder.
@Test(arguments: CatalogKind.allCases)
func aSmartCollectionGetsANameAndAPlaceAtOnce(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trips = try catalog.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    let blue = try RuleTree(.label(.blue)), red = try RuleTree(library.red)
    let (italy, rome) = (try CollectionName("Italy"), try CollectionName("Rome"))
    let moved = try library.create("Italy", library.red)
    let atTheTop = try library.create("Rome", library.red)
    let inTrips = try catalog.createSmartCollection(named: italy, rules: red, inFolder: trips)
    #expect(try catalog.changeSmartCollection(moved.id, to: rome, movingTo: CollectionDestination(folderID: trips), rules: blue)
        == SmartCollection(id: moved.id, folderID: trips, name: rome, rules: blue))

    let before = try library.state()
    #expect(throws: CatalogError.collectionNameTaken(by: .collection(inTrips.reference))) {
        try catalog.changeSmartCollection(moved.id, to: italy, movingTo: CollectionDestination(folderID: trips), rules: red)
    }
    #expect(throws: CatalogError.collectionNameTaken(by: .collection(atTheTop.reference))) {
        try catalog.changeSmartCollection(moved.id, to: rome, movingTo: CollectionDestination(folderID: nil), rules: red)
    }
    #expect(throws: CatalogError.collectionFolderNotFound(99)) {
        try catalog.changeSmartCollection(moved.id, to: rome, movingTo: CollectionDestination(folderID: 99), rules: red)
    }
    // Without a new place, it stays, and the name has to be free there.
    #expect(throws: CatalogError.collectionNameTaken(by: .collection(inTrips.reference))) {
        try catalog.changeSmartCollection(moved.id, to: italy, movingTo: nil, rules: red)
    }
    #expect(try catalog.changeSmartCollection(moved.id, to: rome, movingTo: nil, rules: blue).folderID == trips)
    // Rules that are refused leave it where it is.
    #expect(throws: CatalogError.smartCollectionNotFound(99)) {
        try catalog.changeSmartCollection(moved.id, to: CollectionName("New"), movingTo: CollectionDestination(folderID: nil), rules: RuleTree(.collection(99)))
    }
    #expect(try library.state() == before)
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionThatIsGoneCannotBeChanged(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let gone = try library.create("Gone", library.red)
    try catalog.deleteSmartCollection(gone.id)
    #expect(try catalog.smartCollections().isEmpty)

    let error = CatalogError.smartCollectionNotFound(gone.id)
    #expect(throws: error) { try catalog.smartCollection(id: gone.id) }
    #expect(throws: error) { try catalog.renameSmartCollection(gone.id, to: gone.name) }
    #expect(throws: error) { try library.setRule(library.red, of: gone) }
    #expect(throws: error) { try catalog.deleteSmartCollection(gone.id) }
    // Its ID is never used again, so nothing can mean another collection by mistake.
    #expect(try library.create("New", library.red).id > gone.id)
}

@Test(arguments: CatalogKind.allCases)
func rulesOnlyNameWhatExists(kind: CatalogKind) throws {
    let library = try Library(kind)
    let collection = try library.create("Red", library.red)
    let before = try library.state()
    for (rule, error) in [
        (CollectionRule.keyword(99, includesNested: false), CatalogError.keywordNotFound(99)),
        (.folder(99, includesSubfolders: true), .folderNotFound(99)),
        (.collection(99), .smartCollectionNotFound(99)),
    ] {
        let rule = CollectionRule.any([library.red, .not(rule)])
        #expect(throws: error) { try library.create("New", rule) }
        #expect(throws: error) { try library.setRule(rule, of: collection) }
    }
    #expect(try library.state() == before)
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionCannotUseItself(kind: CatalogKind) throws {
    let library = try Library(kind)
    let a = try library.create("A", library.red)
    let b = try library.create("B", .not(.collection(a.id)))
    let c = try library.create("C", .any([library.red, .collection(b.id)]))
    let d = try library.create("D", .collection(c.id))
    let before = try library.state()

    // What the editor asks, so that it needn't offer them.
    #expect(try library.catalog.collectionUses() == CollectionUses([b.id: [a.id], c.id: [b.id], d.id: [c.id]]))

    func expectLoop(_ collections: [SmartCollection], by rule: CollectionRule, of changed: SmartCollection) throws {
        #expect(throws: CatalogError.smartCollectionLoop(collections.map(\.reference))) {
            try library.setRule(rule, of: changed)
        }
        #expect(try library.state() == before)
    }
    try expectLoop([a], by: .not(.collection(a.id)), of: a)
    try expectLoop([a, b], by: .all([library.red, .collection(b.id)]), of: a)
    try expectLoop([a, d, c, b], by: .collection(d.id), of: a)
    try expectLoop([b, d, c], by: .any([.collection(a.id), .collection(d.id)]), of: b)
}

@Test(arguments: CatalogKind.allCases)
func twoWaysToTheSameSmartCollectionAreNoLoop(kind: CatalogKind) throws {
    let library = try Library(kind)
    let a = try library.create("A", library.red)
    let b = try library.create("B", .collection(a.id))
    let c = try library.create("C", .not(.collection(a.id)))
    let d = try library.create("D", .all([.collection(b.id), .collection(c.id)]))
    // Also in one tree, and as "is in" and "is not in" at once.
    try library.setRule(.all([.collection(a.id), .not(.collection(a.id)), .collection(b.id)]), of: d)

    // Once B no longer uses A, A can use B.
    try library.setRule(library.red, of: b)
    try library.setRule(.collection(b.id), of: a)
    #expect(try library.catalog.smartCollection(id: a.id).rules.usedCollectionIDs == [b.id])
}

@Test(arguments: CatalogKind.allCases)
func aSmartCollectionThatOthersUseCannotBeDeleted(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let used = try library.create("Already printed", library.red)
    let first = try library.create("Italy", .not(.collection(used.id)))
    let second = try library.create("France", .any([.collection(used.id), .not(.collection(used.id))]))
    let indirect = try library.create("Europe", .collection(first.id))
    let before = try library.state()

    #expect(throws: CatalogError.smartCollectionInUse(by: [first.reference, second.reference])) {
        try catalog.deleteSmartCollection(used.id)
    }
    #expect(try library.state() == before)

    // Those that use others can go, and then don't count anymore.
    try catalog.deleteSmartCollection(second.id)
    try catalog.deleteSmartCollection(indirect.id)
    try library.setRule(library.red, of: first)
    try catalog.deleteSmartCollection(used.id)
    #expect(try catalog.smartCollections() == [first.reference])
}

/// Undoing the deletion brings the keyword back with its ID, so the rule fits again.
@Test(arguments: CatalogKind.allCases)
func aKeywordThatARuleNamesCanBeDeletedAndComesBack(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let rome = try library.addKeyword("Rome")
    let collection = try library.create("Rome", .keyword(rome, includesNested: true))

    let deletion = try catalog.deleteKeyword(rome)
    #expect(try catalog.keywordTree().keywords.isEmpty)
    #expect(try catalog.smartCollection(id: collection.id) == collection)
    try catalog.renameSmartCollection(collection.id, to: CollectionName("Roma"))
    #expect(throws: CatalogError.keywordNotFound(rome)) {
        try catalog.setRules(collection.rules, ofSmartCollection: collection.id)
    }

    _ = try catalog.undo(.keywords(deletion))
    #expect(try catalog.keywordTree().keyword(id: rome) != nil)
    try catalog.setRules(collection.rules, ofSmartCollection: collection.id)
}

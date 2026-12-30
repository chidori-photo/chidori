// Covers collection folders in features/collections/smart-collections.feature.
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private typealias Catalog = CatalogWriter & SmartCollectionCatalog

/// What tests expect to stay the same: all folders and collections, with their rules.
private struct State: Equatable {
    let tree: CollectionTree
    let collections: [SmartCollection]
}

private struct Library {
    let catalog: any Catalog
    let red = CollectionRule.label(.red)

    init(_ kind: CatalogKind) throws {
        catalog = try #require(try kind.make() as? any Catalog)
    }

    func folder(_ name: String, in parentID: Int64? = nil) throws -> CollectionFolder {
        try catalog.createCollectionFolder(named: CollectionName(name), inFolder: parentID)
    }

    func collection(_ name: String, _ rule: CollectionRule? = nil, in folderID: Int64? = nil) throws -> SmartCollection {
        try catalog.createSmartCollection(named: CollectionName(name), rules: RuleTree(rule ?? red), inFolder: folderID)
    }

    func state() throws -> State {
        State(
            tree: try catalog.collectionTree(),
            collections: try catalog.smartCollections().map { try catalog.smartCollection(id: $0.id) })
    }

    /// Nothing may change when something is refused.
    func expectRefused(_ error: CatalogError, _ change: () throws -> Void, _ location: SourceLocation = #_sourceLocation) throws {
        let before = try state()
        #expect(throws: error, sourceLocation: location, performing: change)
        #expect(try state() == before, sourceLocation: location)
    }

    func delete(_ folder: CollectionFolder) throws {
        try catalog.deleteCollectionFolder(folder.id, expecting: catalog.collectionTree().contents(of: folder.id))
    }
}

@Test(arguments: CatalogKind.allCases)
func collectionFoldersHoldFoldersAndCollections(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    #expect(try catalog.collectionTree() == CollectionTree(folders: [], collections: []))
    let trips = try library.folder(" Trips ")
    let europe = try library.folder("Europe", in: trips.id)
    let work = try library.folder("Work")
    #expect(trips.name?.text == "Trips" && trips.parentID == nil && europe.parentID == trips.id)
    let printed = try library.collection("Already printed")
    let italy = try library.collection("Italy", .not(.collection(printed.id)), in: europe.id)
    #expect(printed.folderID == nil && italy.folderID == europe.id)
    #expect(try library.state().collections == [printed, italy])
    #expect(try catalog.smartCollections() == [printed.reference, italy.reference])
    #expect(try catalog.collectionTree().collection(id: italy.id) == italy.reference)

    // What is inside comes along, and the rules stay.
    try catalog.moveCollectionFolder(europe.id, toFolder: work.id)
    try catalog.renameCollectionFolder(europe.id, to: CollectionName("Europa"))
    try catalog.moveSmartCollection(printed.id, toFolder: europe.id)
    let moved = CollectionFolder(id: europe.id, parentID: work.id, name: try CollectionName("Europa"))
    let tree = try catalog.collectionTree()
    #expect(Set(tree.folders) == [trips, moved, work])
    #expect(tree.collections.map(\.folderID) == [europe.id, europe.id])
    #expect(try catalog.smartCollection(id: italy.id) == italy)
    #expect(try catalog.smartCollection(id: printed.id).rules == printed.rules)

    // Another name or other rules leave a collection in its folder.
    try catalog.renameSmartCollection(printed.id, to: CollectionName("Printed"))
    try catalog.setRules(RuleTree(.noKeyword), ofSmartCollection: printed.id)
    #expect(try catalog.smartCollection(id: printed.id).folderID == europe.id)

    // Back to the top level.
    try catalog.moveSmartCollection(italy.id, toFolder: nil)
    try catalog.moveCollectionFolder(europe.id, toFolder: nil)
    #expect(try catalog.smartCollection(id: italy.id).folderID == nil)
    #expect(try catalog.collectionTree().folder(id: europe.id).parentID == nil)
}

/// Collections and folders share their names, at the top level and in a folder.
@Test(arguments: CatalogKind.allCases, [false, true])
func aNameIsTakenOnlyOnceInAFolder(kind: CatalogKind, isNested: Bool) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let place = isNested ? try library.folder("Place").id : nil
    let elsewhere = try library.folder("Elsewhere").id
    let cafe = try library.collection("Café", in: place)
    let work = try library.folder("Work", in: place)
    let otherFolder = try library.folder("Other", in: place), otherCollection = try library.collection("Another", in: place)

    for (taken, by) in [("CAFE\u{301}", CollectionEntry.collection(cafe.reference)), (" wo\u{200B}rk", .folder(work))] {
        let error = CatalogError.collectionNameTaken(by: by)
        let name = try CollectionName(taken)
        try library.expectRefused(error) { _ = try library.folder(taken, in: place) }
        try library.expectRefused(error) { _ = try library.collection(taken, in: place) }
        try library.expectRefused(error) { try catalog.renameCollectionFolder(otherFolder.id, to: name) }
        try library.expectRefused(error) { try catalog.renameSmartCollection(otherCollection.id, to: name) }
        // In another folder, the name is free until the two would come together.
        let folder = try library.folder(taken, in: elsewhere)
        try library.expectRefused(error) { try catalog.moveCollectionFolder(folder.id, toFolder: place) }
        try library.delete(folder)
        let collection = try library.collection(taken, in: elsewhere)
        try library.expectRefused(error) { try catalog.moveSmartCollection(collection.id, toFolder: place) }
        try catalog.deleteSmartCollection(collection.id)
    }

    // An accent makes another name, and each can have another spelling of its own.
    _ = try library.collection("Cafe", in: place)
    try catalog.renameSmartCollection(cafe.id, to: CollectionName("CAFÉ"))
    try catalog.renameCollectionFolder(work.id, to: CollectionName("WORK"))
    #expect(try catalog.collectionTree().folder(id: work.id).name?.text == "WORK")
    // Moving something to where it is changes nothing.
    let before = try library.state()
    try catalog.moveSmartCollection(cafe.id, toFolder: place)
    try catalog.moveCollectionFolder(work.id, toFolder: place)
    #expect(try library.state() == before)
    // A name is free again once it is gone.
    try catalog.renameSmartCollection(cafe.id, to: CollectionName("Bar"))
    try library.delete(work)
    _ = try library.collection("work", in: place)
    _ = try library.folder("café", in: place)
}

/// Something else changed the name, but not the form in which it is compared. The fake can
/// hold such a name only for a folder.
@Test(arguments: [(.fake, true), (.grdb, true), (.grdb, false)] as [(CatalogKind, Bool)])
func aNameThatCannotBeReadIsStillTaken(kind: CatalogKind, isFolder: Bool) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trips: CollectionEntry
    if isFolder {
        let folder = try library.folder("Trips")
        trips = .folder(CollectionFolder(id: folder.id, parentID: nil, name: nil))
        if let fake = catalog as? FakeCatalog {
            fake.storedCollectionFolders[folder.id] = CollectionFolder(id: folder.id, parentID: nil, name: nil)
            fake.unreadableFolderNames[folder.id] = "trips"
        }
    } else {
        trips = .collection(CollectionReference(id: try library.collection("Trips").id, name: nil))
    }
    try (catalog as? CatalogDatabase)?.write { db in
        try db.execute(sql: "UPDATE \(isFolder ? "collection_folders" : "smart_collections") SET name = 'Trips '")
    }
    let other = try library.folder("Other"), red = try library.collection("Red")
    let sameFolder = try library.folder("Trips", in: other.id)
    let place = try library.folder("Place"), sameCollection = try library.collection("TRIPS", in: place.id)
    let name = try CollectionName("TRIPS")
    func move(toFolder folderID: Int64?) throws {
        switch trips {
        case .folder(let folder): try catalog.moveCollectionFolder(folder.id, toFolder: folderID)
        case .collection(let collection): try catalog.moveSmartCollection(collection.id, toFolder: folderID)
        }
    }
    func expectTaken(by entry: CollectionEntry, _ change: () throws -> Void, _ location: SourceLocation = #_sourceLocation) throws {
        let before = try catalog.collectionTree()
        #expect(throws: CatalogError.collectionNameTaken(by: entry), sourceLocation: location, performing: change)
        #expect(try catalog.collectionTree() == before, sourceLocation: location)
    }

    try expectTaken(by: trips) { _ = try library.folder("Trips") }
    try expectTaken(by: trips) { _ = try library.collection("TRIPS") }
    try expectTaken(by: trips) { try catalog.renameCollectionFolder(other.id, to: name) }
    try expectTaken(by: trips) { try catalog.renameSmartCollection(red.id, to: name) }
    try expectTaken(by: trips) { try catalog.moveCollectionFolder(sameFolder.id, toFolder: nil) }
    try expectTaken(by: trips) { try catalog.moveSmartCollection(sameCollection.id, toFolder: nil) }
    // It can't go where its name is taken either, but anywhere else.
    try expectTaken(by: .folder(sameFolder)) { try move(toFolder: other.id) }
    try expectTaken(by: .collection(sameCollection.reference)) { try move(toFolder: place.id) }
    try move(toFolder: sameFolder.id)
    try move(toFolder: nil)

    // A new name frees the old one.
    switch trips {
    case .folder(let folder): try catalog.renameCollectionFolder(folder.id, to: CollectionName("New"))
    case .collection(let collection): try catalog.renameSmartCollection(collection.id, to: CollectionName("New"))
    }
    _ = try library.folder("Trips")
}

@Test(arguments: CatalogKind.allCases)
func aCollectionFolderCannotGetIntoItself(kind: CatalogKind) throws {
    let library = try Library(kind)
    let trips = try library.folder("Trips")
    let europe = try library.folder("Europe", in: trips.id)
    let italy = try library.folder("Italy", in: europe.id)
    for target in [trips, europe, italy] {
        try library.expectRefused(.collectionFolderInsideItself(trips.id)) {
            try library.catalog.moveCollectionFolder(trips.id, toFolder: target.id)
        }
    }
    // The other way around, they can change places.
    try library.catalog.moveCollectionFolder(italy.id, toFolder: nil)
    try library.catalog.moveCollectionFolder(trips.id, toFolder: italy.id)
    #expect(try library.catalog.collectionTree().folder(id: trips.id).parentID == italy.id)
}

@Test(arguments: CatalogKind.allCases)
func whatIsGoneCannotBeMovedOrChanged(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let gone = try library.folder("Gone"), trips = try library.folder("Trips"), red = try library.collection("Red")
    try library.delete(gone)
    let name = try CollectionName("New")
    let contents = CollectionFolderContents(folderIDs: [gone.id], collectionIDs: [])
    for change in [
        { _ = try library.folder("New", in: gone.id) }, { _ = try library.collection("New", in: gone.id) },
        { try catalog.renameCollectionFolder(gone.id, to: name) },
        { try catalog.moveCollectionFolder(gone.id, toFolder: nil) },
        { try catalog.moveCollectionFolder(trips.id, toFolder: gone.id) },
        { try catalog.moveSmartCollection(red.id, toFolder: gone.id) },
        { try catalog.deleteCollectionFolder(gone.id, expecting: contents) },
    ] as [() throws -> Void] {
        try library.expectRefused(.collectionFolderNotFound(gone.id), change)
    }
    try library.expectRefused(.smartCollectionNotFound(99)) { try catalog.moveSmartCollection(99, toFolder: trips.id) }
    // Its ID is never used again.
    #expect(try library.folder("Gone").id > trips.id)
}

/// The chain goes in and out of nested folders, so neither the folders nor the IDs give an
/// order in which SQLite would let them go.
@Test(arguments: CatalogKind.allCases)
func deletingACollectionFolderDeletesCollectionsThatUseEachOther(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trips = try library.folder("Trips")
    let europe = try library.folder("Europe", in: trips.id)
    let italy = try library.folder("Italy", in: europe.id)
    let outside = try library.collection("Outside")
    let last = try library.collection("1", .collection(outside.id), in: italy.id)
    let third = try library.collection("2", in: trips.id)
    let second = try library.collection("3", .not(.collection(last.id)), in: europe.id)
    let first = try library.collection("4", .any([.collection(third.id), .collection(last.id)]), in: italy.id)
    // An older one uses a newer one.
    try catalog.setRules(RuleTree(.collection(second.id)), ofSmartCollection: third.id)
    #expect(first.id > third.id)

    let contents = try catalog.collectionTree().contents(of: trips.id)
    #expect(contents == CollectionFolderContents(
        folderIDs: [trips.id, europe.id, italy.id], collectionIDs: [first.id, second.id, third.id, last.id]))
    try catalog.deleteCollectionFolder(trips.id, expecting: contents)
    #expect(try catalog.collectionTree() == CollectionTree(folders: [], collections: [outside.reference]))
    #expect(try catalog.smartCollection(id: outside.id) == outside)
    try catalog.deleteSmartCollection(outside.id)
}

@Test(arguments: CatalogKind.allCases)
func aCollectionFolderThatChangedIsNotDeleted(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trips = try library.folder("Trips"), europe = try library.folder("Europe", in: trips.id)
    let red = try library.collection("Red", in: europe.id)
    let shown = try catalog.collectionTree().contents(of: trips.id)
    func expectRefused(folders: Set<Int64>, collections: Set<Int64>, _ location: SourceLocation = #_sourceLocation) throws {
        let now = CollectionFolderContents(folderIDs: folders, collectionIDs: collections)
        try library.expectRefused(.collectionFolderChanged(now), {
            try catalog.deleteCollectionFolder(trips.id, expecting: shown)
        }, location)
    }

    let new = try library.collection("New", in: europe.id)
    try expectRefused(folders: [trips.id, europe.id], collections: [red.id, new.id])
    // Now it is one again, but another one.
    try catalog.moveSmartCollection(red.id, toFolder: nil)
    try expectRefused(folders: [trips.id, europe.id], collections: [new.id])
    try catalog.moveSmartCollection(red.id, toFolder: trips.id)
    try catalog.moveSmartCollection(new.id, toFolder: nil)
    let inner = try library.folder("Inner", in: europe.id)
    try expectRefused(folders: [trips.id, europe.id, inner.id], collections: [red.id])
    try catalog.moveCollectionFolder(inner.id, toFolder: nil)
    // The same ones again, wherever they are in it.
    try catalog.deleteCollectionFolder(trips.id, expecting: shown)
    #expect(try catalog.collectionTree() == CollectionTree(
        folders: [catalog.collectionTree().folder(id: inner.id)], collections: [catalog.collectionTree().collection(id: new.id)]))
}

@Test(arguments: CatalogKind.allCases)
func aCollectionFolderIsNotDeletedWhileOneInsideIsUsedOutside(kind: CatalogKind) throws {
    let library = try Library(kind)
    let catalog = library.catalog
    let trips = try library.folder("Trips"), europe = try library.folder("Europe", in: trips.id)
    let printed = try library.collection("Already printed", in: europe.id)
    let beside = try library.collection("Beside", .collection(printed.id), in: trips.id)
    let other = try library.folder("Other")
    let italy = try library.collection("Italy", .not(.collection(printed.id)), in: other.id)
    let france = try library.collection("France", .any([.collection(beside.id), .collection(printed.id)]))
    // This one uses it only through another one outside.
    _ = try library.collection("World", .collection(italy.id))

    try library.expectRefused(.smartCollectionInUse(by: [italy.reference, france.reference])) { try library.delete(trips) }
    // Also if it isn't what the user agreed to: agreeing again wouldn't help.
    try library.expectRefused(.smartCollectionInUse(by: [italy.reference, france.reference])) {
        try catalog.deleteCollectionFolder(
            trips.id, expecting: CollectionFolderContents(folderIDs: [trips.id], collectionIDs: []))
    }
    // For the folder inside, the one around it is outside too.
    try library.expectRefused(.smartCollectionInUse(by: [beside, italy, france].map(\.reference))) { try library.delete(europe) }

    try catalog.setRules(RuleTree(library.red), ofSmartCollection: italy.id)
    try catalog.setRules(RuleTree(library.red), ofSmartCollection: france.id)
    try library.delete(trips)
    #expect(try catalog.collectionTree().folders == [other])
}

/// What the catalog should have after some changes. It asks the domain whether a change is
/// refused, as the catalog does, and makes the change by itself.
private struct WantedCollections {
    var folders: [Int64: CollectionFolder] = [:]
    var collections: [Int64: SmartCollection] = [:]
    /// SQLite counts up, so the next IDs are known.
    private var nextFolderID: Int64 = 1, nextCollectionID: Int64 = 1

    func tree() throws -> CollectionTree {
        try CollectionTree(
            folders: folders.values.sorted { $0.id < $1.id },
            collections: collections.values.map(\.reference).sorted { $0.id < $1.id })
    }

    mutating func createFolder(_ name: CollectionName, in place: Int64?) throws {
        try tree().checkNew(name, inFolder: place)
        folders[nextFolderID] = CollectionFolder(id: nextFolderID, parentID: place, name: name)
        nextFolderID += 1
    }

    mutating func createCollection(_ name: CollectionName, _ rules: RuleTree, in place: Int64?) throws {
        try tree().checkNew(name, inFolder: place)
        collections[nextCollectionID] = SmartCollection(id: nextCollectionID, folderID: place, name: name, rules: rules)
        nextCollectionID += 1
    }

    /// Gives a folder another name or place.
    mutating func changeFolder(_ id: Int64, name: CollectionName? = nil, place: Int64?? = nil) throws {
        let tree = try tree(), folder = try tree.folder(id: id)
        if let name { try tree.checkRename(of: .folder(folder), to: name) }
        if let place { try tree.checkMove(of: .folder(folder), toFolder: place) }
        folders[id] = CollectionFolder(id: id, parentID: place ?? folder.parentID, name: name ?? folder.name)
    }

    /// Gives a collection another name or place.
    mutating func changeCollection(_ id: Int64, name: CollectionName? = nil, place: Int64?? = nil) throws {
        let tree = try tree(), collection = try #require(collections[id])
        if let name { try tree.checkRename(of: .collection(collection.reference), to: name) }
        if let place { try tree.checkMove(of: .collection(collection.reference), toFolder: place) }
        collections[id] = SmartCollection(
            id: id, folderID: place ?? collection.folderID, name: name ?? collection.name, rules: collection.rules)
    }

    mutating func deleteFolder(_ id: Int64, expecting contents: CollectionFolderContents) throws {
        let uses = CollectionUses(collections.mapValues(\.rules.usedCollectionIDs))
        let deleted = try tree().deletionOrder(of: id, expecting: contents, uses: uses)
        for id in deleted.collectionIDs { collections[id] = nil }
        for id in deleted.folderIDs { folders[id] = nil }
    }
}

/// The catalog does the same random changes as `WantedCollections`. The rules are checked again
/// here in the simplest way, because both use the same ones from the domain. `storageFailure`
/// would mean that SQLite refuses something else than the domain does.
@Test func randomChangesKeepNamesAndPlacesSound() throws {
    var done = 0, taken = 0, inside = 0, inUse = 0, deleted = 0
    for seed in 0..<40 as Range<UInt64> {
        var random = SplitMix64(seed: seed)
        let library = try Library(.grdb), catalog = library.catalog
        var wanted = WantedCollections()
        for _ in 0..<60 {
            let tree = try wanted.tree()
            let folder = tree.folders.randomElement(using: &random)?.id, collection = tree.collections.randomElement(using: &random)?.id
            let place = Int.random(in: 0..<4, using: &random) == 0 ? nil : tree.folders.randomElement(using: &random)?.id
            let name = try CollectionName(["Rome", "ROME", "Café", "café", "Cafe", "Red"].randomElement(using: &random) ?? "")
            let rule = collection.map { Bool.random(using: &random) ? CollectionRule.collection($0) : .noKeyword } ?? .noKeyword
            let choice = Int.random(in: 0..<9, using: &random)
            func refused(_ change: () throws -> Void) throws -> CatalogError? {
                do {
                    try change()
                    return nil
                } catch let error as CatalogError {
                    return error
                }
            }
            let error = try refused {
                switch (choice, folder, collection) {
                case (0...1, _, _): _ = try catalog.createCollectionFolder(named: name, inFolder: place)
                case (2...3, _, _): _ = try catalog.createSmartCollection(named: name, rules: RuleTree(rule), inFolder: place)
                case (4, let folder?, _): try catalog.renameCollectionFolder(folder, to: name)
                case (5, _, let collection?): try catalog.renameSmartCollection(collection, to: name)
                case (6, let folder?, _): try catalog.moveCollectionFolder(folder, toFolder: place)
                case (7, _, let collection?): try catalog.moveSmartCollection(collection, toFolder: place)
                case (8, let folder?, _):
                    try catalog.deleteCollectionFolder(folder, expecting: tree.contents(of: folder))
                default: break
                }
            }
            let expected = try refused {
                switch (choice, folder, collection) {
                case (0...1, _, _): try wanted.createFolder(name, in: place)
                case (2...3, _, _): try wanted.createCollection(name, RuleTree(rule), in: place)
                case (4, let folder?, _): try wanted.changeFolder(folder, name: name)
                case (5, _, let collection?): try wanted.changeCollection(collection, name: name)
                case (6, let folder?, _): try wanted.changeFolder(folder, place: .some(place))
                case (7, _, let collection?): try wanted.changeCollection(collection, place: .some(place))
                case (8, let folder?, _): try wanted.deleteFolder(folder, expecting: tree.contents(of: folder))
                default: break
                }
            }
            #expect(error == expected)
            switch error {
            case nil: done += 1; if choice == 8 { deleted += 1 }
            case .collectionNameTaken: taken += 1
            case .collectionFolderInsideItself: inside += 1
            case .smartCollectionInUse: inUse += 1
            case let error?: Issue.record("\(error)")
            }
            let after = try library.state()
            try #require(after.collections == wanted.collections.values.sorted { $0.id < $1.id })
            try #require(Set(after.tree.folders) == Set(wanted.folders.values))
            let places = after.tree.folders.map { "\($0.parentID ?? 0) \($0.name?.text.lowercased() ?? "")" }
                + after.tree.collections.map { "\($0.folderID ?? 0) \($0.name?.text.lowercased() ?? "")" }
            #expect(Set(places).count == places.count, "\(places)")
        }
    }
    #expect(done > 800 && taken > 200 && inside > 20 && inUse > 10 && deleted > 50, "\(done), \(taken), \(inside), \(inUse), \(deleted)")
}

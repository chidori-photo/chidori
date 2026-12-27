// Covers collection folders in features/collections/smart-collections.feature.
import Testing
import ChidoriDomain

private func folder(_ id: Int64, _ name: String?, in parentID: Int64? = nil) throws -> CollectionFolder {
    CollectionFolder(id: id, parentID: parentID, name: try name.map(CollectionName.init))
}

private func collection(_ id: Int64, _ name: String?, in folderID: Int64? = nil) throws -> CollectionReference {
    CollectionReference(id: id, folderID: folderID, name: try name.map(CollectionName.init))
}

/// Trips > Europe > Italy > Rome (a collection), and Work beside Trips. Folders and
/// collections have the same IDs, and a folder can have a lower ID than the one it is in.
private func makeTree() throws -> CollectionTree {
    try CollectionTree(
        folders: [folder(1, "Italy", in: 2), folder(2, "Europe", in: 3), folder(3, "Trips"), folder(4, "Work")],
        collections: [collection(1, "Rome", in: 1), collection(2, "Best", in: 3), collection(3, "Red")])
}

@Test func collectionNamesAreComparedLikeThoseOfKeywords() throws {
    for typed in ["Rome", " ROME ", "Ro\u{200B}me", "CAFÉ", "cafe\u{301}", "Cafe", "❤\u{FE0F}", "❤", "Straße"] {
        #expect(try CollectionName(typed).canonicalText == KeywordName(typed).canonicalText)
    }
    // Unlike the name of a keyword, it can have these.
    #expect(try CollectionName("A, B > C").canonicalText == "a, b > c")
}

@Test func aTakenCollectionNameGetsTheFirstFreeNumber() throws {
    let name = try CollectionName("Rome, Paris")
    #expect(try name.firstFree { _ in false } == name)
    let taken = ["rome, paris", "rome, paris 2"]
    #expect(try name.firstFree { taken.contains($0.canonicalText) }.text == "Rome, Paris 3")
}

@Test(arguments: [
    // Inside itself, inside each other, inside one that isn't there, and one ID twice.
    [(1, 1)], [(1, 2), (2, 1), (3, nil)], [(1, 9)], [(1, nil), (1, nil)], [(1, nil), (2, 1), (2, 1)], [(1, nil), (1, 1)],
] as [[(Int64, Int64?)]])
func foldersThatDoNotFitTogetherAreNoTree(places: [(Int64, Int64?)]) throws {
    let folders = places.enumerated().map { CollectionFolder(id: $1.0, parentID: $1.1, name: try? CollectionName("\($0)")) }
    #expect(throws: CatalogError.invalidCollectionTree) { try CollectionTree(folders: folders, collections: []) }
}

@Test func aCollectionNeedsAFolderThatIsThere() throws {
    #expect(throws: CatalogError.invalidCollectionTree) {
        try CollectionTree(folders: [folder(1, "Trips")], collections: [collection(1, "Rome", in: 2)])
    }
}

@Test func aFolderFitsOnlyWhereItIsNotInsideItself() throws {
    let tree = try makeTree()
    let trips = CollectionEntry.folder(try tree.folder(id: 3))
    for target in [3, 2, 1] as [Int64] {
        #expect(throws: CatalogError.collectionFolderInsideItself(3)) { try tree.checkMove(of: trips, toFolder: target) }
    }
    try tree.checkMove(of: trips, toFolder: 4)
    try tree.checkMove(of: trips, toFolder: nil)
    // Only up, or beside.
    let italy = CollectionEntry.folder(try tree.folder(id: 1))
    for target in [nil, 2, 3, 4] as [Int64?] { try tree.checkMove(of: italy, toFolder: target) }
    // This collection has the ID of the folder.
    try tree.checkMove(of: .collection(tree.collection(id: 1)), toFolder: 1)
}

@Test func aNameIsTakenByWhateverIsDirectlyInTheSameFolder() throws {
    let tree = try makeTree()
    let europe = CollectionEntry.folder(try tree.folder(id: 2)), best = CollectionEntry.collection(try tree.collection(id: 2))
    #expect(throws: CatalogError.collectionNameTaken(by: europe)) { try tree.checkNew(CollectionName("EUROPE"), inFolder: 3) }
    #expect(throws: CatalogError.collectionNameTaken(by: best)) { try tree.checkNew(CollectionName("best"), inFolder: 3) }
    #expect(throws: CatalogError.collectionNameTaken(by: best)) { try tree.checkRename(of: europe, to: CollectionName("Best")) }
    try tree.checkRename(of: europe, to: CollectionName("EUROPE"))
    for place in [nil, 2, 1, 4] as [Int64?] { try tree.checkNew(CollectionName("Best"), inFolder: place) }
    #expect(throws: CatalogError.collectionFolderNotFound(9)) { try tree.checkNew(CollectionName("Best"), inFolder: 9) }
}

/// features/collections/move-smart-collections.feature
@Test func aNameAndAPlaceAreCheckedTogether() throws {
    let tree = try makeTree()
    let best = CollectionEntry.collection(try tree.collection(id: 2)), red = CollectionEntry.collection(try tree.collection(id: 3))
    // "Best" is taken in Trips, and "Red" at the top level.
    #expect(throws: CatalogError.collectionNameTaken(by: best)) {
        try tree.checkChange(of: red, to: CollectionName("BEST"), inFolder: 3)
    }
    try tree.checkChange(of: red, to: CollectionName("Best"), inFolder: 4)
    #expect(throws: CatalogError.collectionNameTaken(by: red)) {
        try tree.checkChange(of: best, to: CollectionName("Red"), inFolder: nil)
    }
    // Its own name and place.
    try tree.checkChange(of: best, to: CollectionName("best"), inFolder: 3)
    #expect(throws: CatalogError.collectionFolderNotFound(9)) {
        try tree.checkChange(of: best, to: CollectionName("Best"), inFolder: 9)
    }
    #expect(throws: CatalogError.collectionFolderInsideItself(3)) {
        try tree.checkChange(of: .folder(tree.folder(id: 3)), to: CollectionName("Trips"), inFolder: 1)
    }
}

// features/collections/duplicate-smart-collections.feature
@Test(arguments: [
    (["Italy"], "Italy", "Italy copy"), (["Italy", "ITALY COPY"], "Italy", "Italy copy 2"),
    (["Italy", "Italy copy"], "Italy copy", "Italy copy 2"),
    (["Italy copy", "Italy copy 2"], "Italy copy 2", "Italy copy 3"),
    // The first free name, not the next number.
    (["Italy", "Italy copy 2"], "Italy copy 2", "Italy copy"),
    // Only at the end, and only as chidori writes it.
    (["A copy of Italy"], "A copy of Italy", "A copy of Italy copy"), (["Photocopy 2"], "Photocopy 2", "Photocopy 2 copy"),
])
func aCopyGetsAFreeName(taken: [String], name: String, copy: String) throws {
    let collections = try taken.enumerated().map { try collection(Int64($0 + 1), $1, in: 1) }
    let tree = try CollectionTree(
        // In another folder, a name takes nothing.
        folders: [folder(1, "Trips"), folder(2, "\(name) copy")], collections: collections)
    let original = try #require(collections.first { $0.name?.text == name })
    #expect(try tree.nameOfCopy(of: original).text == copy)
}

@Test func whatIsBesideItTakesTheNameOfACopyToo() throws {
    let tree = try CollectionTree(
        folders: [folder(1, "Trips"), folder(2, "Italy copy", in: 1)], collections: [collection(1, "Italy", in: 1)])
    #expect(try tree.nameOfCopy(of: tree.collection(id: 1)).text == "Italy copy 2")
    let unreadable = CollectionReference(id: 9, name: nil)
    #expect(throws: CatalogError.unreadableSmartCollection(unreadable)) { try tree.nameOfCopy(of: unreadable) }
}

/// The stored form for comparing decides, as in SQLite, also if the name is another one.
@Test func aNameIsTakenAsItIsStoredForComparing() throws {
    let unreadable = try folder(1, nil), work = try folder(2, "Work"), rome = try collection(1, "Rome", in: 2)
    let changed = try collection(2, "Paris")
    let tree = try CollectionTree(folders: [unreadable, work], collections: [rome, changed], comparedNames: [
        .folder(unreadable): "rome", .folder(work): "work", .collection(rome): "rome", .collection(changed): "red",
    ])
    let name = try CollectionName("ROME")
    #expect(throws: CatalogError.collectionNameTaken(by: .folder(unreadable))) { try tree.checkNew(name, inFolder: nil) }
    #expect(throws: CatalogError.collectionNameTaken(by: .folder(unreadable))) {
        try tree.checkMove(of: .collection(rome), toFolder: nil)
    }
    #expect(throws: CatalogError.collectionNameTaken(by: .collection(rome))) {
        try tree.checkMove(of: .folder(unreadable), toFolder: 2)
    }
    try tree.checkRename(of: .folder(unreadable), to: name)
    #expect(throws: CatalogError.collectionNameTaken(by: .collection(changed))) {
        try tree.checkNew(CollectionName("Red"), inFolder: nil)
    }
    try tree.checkNew(CollectionName("Paris"), inFolder: nil)
}

/// Without a stored form for comparing, it takes no name, and can be moved and renamed.
@Test func anUnreadableNameIsInNobodysWay() throws {
    let tree = try CollectionTree(
        folders: [folder(1, nil), folder(2, nil), folder(3, "Trips")], collections: [collection(1, nil), collection(2, nil)])
    try tree.checkNew(CollectionName("Rome"), inFolder: nil)
    let unreadable = CollectionEntry.folder(try tree.folder(id: 1))
    try tree.checkMove(of: unreadable, toFolder: 2)
    #expect(throws: CatalogError.collectionNameTaken(by: .folder(try tree.folder(id: 3)))) {
        try tree.checkRename(of: unreadable, to: CollectionName("trips"))
    }
}

@Test func thePathOfAFolderBeginsAtTheTopLevel() throws {
    let tree = try makeTree()
    #expect(tree.path(ofFolder: 1).map(\.id) == [3, 2, 1])
    #expect(tree.path(ofFolder: 4).map(\.id) == [4])
    #expect(tree.path(ofFolder: nil).isEmpty && tree.path(ofFolder: 9).isEmpty)
}

@Test func deletingAFolderDeletesEverythingInIt() throws {
    let tree = try makeTree()
    #expect(try tree.contents(of: 3) == CollectionFolderContents(folderIDs: [1, 2, 3], collectionIDs: [1, 2]))
    #expect(try tree.contents(of: 1) == CollectionFolderContents(folderIDs: [1], collectionIDs: [1]))
    #expect(try tree.contents(of: 4) == CollectionFolderContents(folderIDs: [4], collectionIDs: []))
    #expect(throws: CatalogError.collectionFolderNotFound(9)) { try tree.contents(of: 9) }
}

/// Nothing is deleted while something that is left still needs it.
@Test func whatOthersNeedIsDeletedLast() throws {
    // 5 uses 7, which uses 6. The first is in the innermost folder, and the last beside it.
    let tree = try CollectionTree(
        folders: [folder(1, "Italy", in: 2), folder(2, "Trips"), folder(3, "Europe", in: 2)],
        collections: [collection(5, "A", in: 1), collection(6, "B", in: 3), collection(7, "C", in: 2), collection(8, "D")])
    let uses = CollectionUses([5: [7], 7: [6, 8]])
    let contents = try tree.contents(of: 2)
    let order = try tree.deletionOrder(of: 2, expecting: contents, uses: uses)
    #expect(order.collectionIDs == [5, 7, 6])
    #expect(order.folderIDs.last == 2 && Set(order.folderIDs) == [1, 2, 3])

    // The second one has the same numbers.
    for others in [[5, 6], [5, 6, 9]] as [Set<Int64>] {
        #expect(throws: CatalogError.collectionFolderChanged(contents)) {
            try tree.deletionOrder(
                of: 2, expecting: CollectionFolderContents(folderIDs: [1, 2, 3], collectionIDs: others), uses: uses)
        }
    }
    // Only those that use it directly are named.
    #expect(throws: CatalogError.smartCollectionInUse(by: [try tree.collection(id: 7), try tree.collection(id: 8)])) {
        try tree.deletionOrder(
            of: 3, expecting: tree.contents(of: 3), uses: CollectionUses([5: [7], 7: [6], 8: [5, 6]]))
    }
    // Only a damaged catalog has a loop.
    #expect(throws: CatalogError.invalidStoredData) {
        try tree.deletionOrder(of: 2, expecting: contents, uses: CollectionUses([5: [7], 7: [5]]))
    }
}

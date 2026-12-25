// Covers features/labeling/edit-keywords.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private extension UndoTest {
    /// The ID of the only keyword with this name.
    func id(_ name: String) throws -> Int64 {
        let found = try keywords.all().keywords.filter { $0.name.text == name }
        #expect(found.count == 1, "\(name)")
        return try #require(found.first).id
    }

    /// Leaves a new keyword in the catalog although its step was undone, because the
    /// file of its only photo has changed.
    func addForGood(_ typed: String, to id: Int64) async throws {
        try await add(typed, to: id)
        let item = try #require(try catalog.mediaItems(ids: [id]).first)
        try rewrite(id, size: item.fileSize + 1)
        #expect(try await changes.undo()?.undone.leftOutCount == 1)
    }

    /// Undoes everything and then redoes it, twice, and compares each state.
    func undoAndRedo(_ states: [[String]]) async throws {
        for _ in 1...2 {
            for expected in states.dropLast().reversed() {
                _ = try #require(try await changes.undo())
                #expect(try state() == expected)
            }
            for expected in states.dropFirst() {
                _ = try #require(try await changes.redo())
                #expect(try state() == expected)
            }
        }
    }
}

// MARK: - Renaming

@Test(arguments: CatalogKind.allCases)
func aRenamedKeywordKeepsItsPhotosAndWhatIsInsideIt(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    var states = [try test.state()]
    let new = try await test.add("Italy > Rome > Forum", to: 1).newKeywords
    states.append(try test.state())
    try await test.add("Rome", to: 2)
    states.append(try test.state())
    let rename = try await test.changes.renameKeyword(new[1].id, to: " Roma ")
    #expect(rename.before.text == "Rome" && rename.after.text == "Roma" && rename.keywordID == new[1].id)
    #expect(try Array(test.state().prefix(2)) == ["none, Italy > Roma > Forum", "none, Italy > Roma"])
    #expect(await test.changes.state.undo == .renameKeyword)
    states.append(try test.state())
    // Only the case.
    _ = try await test.changes.renameKeyword(new[1].id, to: "ROMA")
    #expect(try test.state()[1] == "none, Italy > ROMA")
    states.append(try test.state())
    try await test.undoAndRedo(states)
}

@Test(arguments: CatalogKind.allCases)
func aNameThatAKeywordCannotGetChangesNothing(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let new = try await test.add("Italy > Rome, Italy > Pisa, France > Meals", to: 1).newKeywords
    let (italy, rome, pisa, meals) = (new[0].id, new[1].id, new[2].id, new[4].id)
    let before = try test.state()
    await #expect(throws: CatalogError.keywordNameTaken(by: rome)) {
        try await test.changes.renameKeyword(pisa, to: "rome")
    }
    // The top level has an index of its own.
    await #expect(throws: CatalogError.keywordNameTaken(by: italy)) {
        try await test.changes.renameKeyword(new[3].id, to: "italy")
    }
    await #expect(throws: KeywordTextError.forbiddenCharacter(",")) {
        try await test.changes.renameKeyword(pisa, to: "Rome, Pisa")
    }
    await #expect(throws: KeywordTextError.forbiddenCharacter(">")) {
        try await test.changes.renameKeyword(pisa, to: "Rome > Pisa")
    }
    await #expect(throws: KeywordTextError.emptyName) { try await test.changes.renameKeyword(pisa, to: "  ") }
    await #expect(throws: CatalogError.keywordNotFound(99)) { try await test.changes.renameKeyword(99, to: "Rome") }
    _ = try await test.changes.renameKeyword(pisa, to: "Pisa")
    #expect(try test.state() == before)
    #expect(await test.changes.state.undo == .addKeywords(count: 3))
    // The same name in another place is another keyword.
    _ = try await test.changes.renameKeyword(meals, to: "Rome")
    #expect(try test.state()[0] == "none, France > Rome, Italy > Pisa, Italy > Rome")
}

@Test(arguments: CatalogKind.allCases)
func aNewNameStaysIfTheOldOneIsTaken(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let before = try test.state()
    let rome = try #require(try await test.add("Rome", to: 1).newKeywords.first)
    _ = try await test.changes.renameKeyword(rome.id, to: "Roma")
    try await test.addForGood("Rome", to: 4)
    let taken = try test.state()

    let undone = try #require(try await test.changes.undo())
    #expect(undone.action == .renameKeyword)
    #expect(undone.undone.takenName == rome.name)
    #expect(undone.undone.change.isEmpty)
    #expect(try test.state() == taken)
    #expect(await test.changes.state == .init(undo: .addKeywords(count: 1)))

    // Roma is the keyword that this created, and comes back under that name.
    _ = try await test.changes.undo()
    #expect(try test.state().filter { $0.hasSuffix("in 0") } == ["\(test.id("Rome")) Rome in 0"])
    #expect(try test.state()[0] == before[0])
    _ = try await test.changes.redo()
    #expect(try test.state() == taken)
}

// MARK: - Deleting

@Test(arguments: CatalogKind.allCases)
func deletingAKeywordDeletesThoseInsideItEverywhere(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    var states = [try test.state()]
    let new = try await test.add("Italy > Rome > Forum, Italy > Pisa", to: 1).newKeywords
    states.append(try test.state())
    try await test.add("Family, Rome", to: 2)
    states.append(try test.state())
    try await test.add("Family", to: 3)
    states.append(try test.state())
    try await test.add("Italy", to: 4)
    try test.catalog.markMediaItemsMissing(ids: [1])
    states.append(try test.state())
    #expect(try test.keywords.deletionSize(of: new[0].id) == .init(keywordCount: 4, photoCount: 3))
    #expect(try test.keywords.deletionSize(of: new[1].id) == .init(keywordCount: 2, photoCount: 2))
    #expect(try test.keywords.deletionSize(of: test.id("Family")) == .init(keywordCount: 1, photoCount: 2))
    #expect(try test.state() == states.last)

    let change = try await test.changes.deleteKeyword(new[0].id)
    let (italy, rome, forum, pisa) = (new[0], new[1], new[2], new[3])
    let number = try test.matchCount()
    #expect(change == KeywordChange(.removed, photos: [
        .init(itemID: 1, fileSize: 100, modifiedAt: 1_000, keywordIDs: [forum.id, pisa.id]),
        .init(itemID: 2, fileSize: 100, modifiedAt: 1_000, keywordIDs: [rome.id]),
        .init(itemID: 4, fileSize: 100, modifiedAt: 1_000, keywordIDs: [italy.id]),
    ], deletedKeywords: [italy, rome, pisa, forum], matchCount: number))
    #expect(try test.state() == ["none", "none, Family", "none, Family", "none", "\(test.id("Family")) Family in 0"])
    #expect(await test.changes.state.undo == .deleteKeyword)
    states.append(try test.state())
    // All of it comes back with the old IDs, so the steps before still work.
    try await test.undoAndRedo(states)
}

@Test(arguments: CatalogKind.allCases)
func aKeywordWithoutPhotosCanBeDeletedAndComesBack(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let rome = try #require(try await test.add("Rome", to: 1).newKeywords.first)
    _ = try await test.changes.removeKeyword(rome.id, from: test.items(1))
    let before = try test.state()
    _ = try await test.changes.deleteKeyword(rome.id)
    #expect(try test.keywords.all().keywords.isEmpty)
    _ = try await test.changes.undo()
    #expect(try test.state() == before)
    #expect(throws: CatalogError.keywordNotFound(99)) { try test.keywords.deletionSize(of: 99) }
    await #expect(throws: CatalogError.keywordNotFound(99)) { try await test.changes.deleteKeyword(99) }
}

@Test(arguments: CatalogKind.allCases)
func aPhotoReplacedSinceTheDeletionStaysWithoutTheKeyword(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let rome = try #require(try await test.add("Rome", to: 1, 2).newKeywords.first)
    _ = try await test.changes.deleteKeyword(rome.id)
    // Without a label or keywords, the item takes over the new file.
    try test.save("b", size: 500)
    let undone = try #require(try await test.changes.undo())
    #expect(undone.undone.leftOutCount == 1)
    #expect(undone.undone.change.itemIDsWithNewAnnotation == [1])
    #expect(try test.state() == ["none, Rome", "none", "none", "none", "\(rome.id) Rome in 0"])
}

@Test(arguments: CatalogKind.allCases)
func aDeletedKeywordWhoseNameIsTakenComesBackWithANumber(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let start = try test.state()
    let old = try await test.add("Italy > Rome, Italy > Pisa", to: 1).newKeywords
    let (italy, rome, pisa) = (old[0], old[1], old[2])
    let deletion = try await test.changes.deleteKeyword(italy.id)
    try await test.addForGood("italy > rome", to: 4)
    let deleted = try test.state()

    let undone = try #require(try await test.changes.undo())
    let italy2 = Keyword(id: italy.id, parentID: nil, name: try KeywordName("Italy 2"))
    let number = try test.matchCount()
    #expect(undone.undone.change == .keywords(KeywordChange(.added, photos: [
        .init(itemID: 1, fileSize: 100, modifiedAt: 1_000, keywordIDs: [rome.id, pisa.id]),
    ], newKeywords: [italy2, rome, pisa], matchCount: number, madeAt: deletion.matchCount, isUndo: true)))
    #expect(undone.undone.leftOutCount == 0)
    #expect(undone.undone.newNames == [.init(keywordID: italy.id, before: italy.name, after: italy2.name)])
    #expect(try test.state()[0] == "none, Italy 2 > Pisa, Italy 2 > Rome")
    #expect(try test.state()[3] == "none, italy > rome")
    let restored = try test.state()
    #expect(try await test.changes.redo()?.undone.newNames.isEmpty == true)
    #expect(try test.state() == deleted)
    _ = try await test.changes.undo()
    #expect(try test.state() == restored)

    // The step before that takes away the same keywords as ever.
    _ = try await test.changes.undo()
    #expect(try test.state()[0] == start[0])
    #expect(try test.state() == deleted)
    _ = try await test.changes.redo()
    #expect(try test.state() == restored)
}

@Test(arguments: CatalogKind.allCases)
func theNumberIsTheFirstFreeOneInTheSamePlace(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let rome = try await test.add("Italy > Rome", to: 1).newKeywords[1]
    _ = try await test.changes.deleteKeyword(rome.id)
    try await test.addForGood("Rome 3", to: 4)
    try await test.addForGood("Italy > rome", to: 4)
    try await test.addForGood("Italy > ROME 2", to: 4)
    #expect(try await test.changes.undo()?.undone.newNames.map(\.after.text) == ["Rome 3"])
    #expect(try test.state()[0] == "none, Italy > Rome 3")
}

@Test(arguments: CatalogKind.allCases)
func aRenameBeforeTheDeletionIsStillUndone(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let rome = try #require(try await test.add("Rome", to: 1).newKeywords.first)
    _ = try await test.changes.renameKeyword(rome.id, to: "Roma")
    _ = try await test.changes.deleteKeyword(rome.id)
    try await test.addForGood("Roma", to: 4)
    for expected in ["none, Roma 2", "none, Rome", "none"] {
        _ = try await test.changes.undo()
        #expect(try test.state()[0] == expected)
    }
    for expected in ["none, Rome", "none, Roma 2", "none"] {
        _ = try await test.changes.redo()
        #expect(try test.state()[0] == expected)
    }
    #expect(try test.state()[3] == "none, Roma")
}

/// Rome is deleted, and Roma, which photo 1 had, gets its name and has to keep it.
@Test(arguments: CatalogKind.allCases)
func everyStepCanBeUndoneAlthoughAnotherKeywordHasTheNameByNow(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let roma = try #require(try await test.add("Roma", to: 1).newKeywords.first)
    _ = try await test.changes.removeKeyword(roma.id, from: test.items(1))
    let rome = try #require(try await test.add("Rome", to: 2).newKeywords.first)
    _ = try await test.changes.deleteKeyword(rome.id)
    _ = try await test.changes.renameKeyword(roma.id, to: "Rome")
    try await test.addForGood("Roma", to: 4)

    #expect(try await test.changes.undo()?.undone.takenName == roma.name)
    var states: [[String]] = []
    for _ in 1...4 {
        let undone = try #require(try await test.changes.undo())
        #expect(undone.undone.leftOutCount == 0)
        states.append(try Array(test.state().prefix(2)))
    }
    #expect(states == [["none", "none, Rome 2"], ["none", "none"], ["none, Rome", "none"], ["none", "none"]])
    #expect(await test.changes.state.undo == nil)
    #expect(try test.keywords.all().keywords.map(\.name.text) == ["Roma"])
}

/// Undoing the first step deletes Rome, although all other steps name it. They are newer,
/// so redo creates it again before it comes to them.
@Test(arguments: CatalogKind.allCases)
func stepsThatNameAKeywordWhoseCreationWasUndoneStillWork(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let start = try test.state()
    let rome = try #require(try await test.add("Rome", to: 1).newKeywords.first)
    try await test.add("Rome, Rome > Forum", to: 2)
    _ = try await test.changes.removeKeyword(rome.id, from: test.items(1))
    // Without keywords, item 1 takes over the new file, so it is left out from now on.
    try test.save("a", size: 500)
    _ = try await test.changes.renameKeyword(rome.id, to: "Roma")
    _ = try await test.changes.deleteKeyword(rome.id)
    let end = try test.state()
    for _ in 1...2 {
        while try await test.changes.undo() != nil {}
        #expect(try test.state() == start)
        while try await test.changes.redo() != nil {}
        #expect(try test.state() == end)
    }
}

/// Every change goes through the history, so this shouldn't happen. But then such a step
/// would be in the way of all before it until chidori quits.
@Test(arguments: CatalogKind.allCases)
func aStepLeavesOutKeywordsThatAreGone(kind: CatalogKind) async throws {
    let test = try UndoTest(kind)
    let start = try test.state()
    let new = try await test.add("Family, Italy > Rome, Italy > Pisa", to: 1, 2).newKeywords
    let (family, italy, rome, pisa) = (new[0], new[1], new[2], new[3])
    _ = try await test.changes.renameKeyword(rome.id, to: "Roma")
    _ = try await test.changes.deleteKeyword(pisa.id)
    _ = try await test.changes.removeKeyword(rome.id, from: test.items(1))
    _ = try test.keywords.delete(italy.id)

    let removal = try #require(try await test.changes.undo())
    #expect(removal.undone.leftOutCount == 1 && removal.undone.change.isEmpty)
    // Pisa has no place anymore, so it is at the top.
    #expect(try await test.changes.undo()?.undone.leftOutCount == 0)
    #expect(try Array(test.state().prefix(2)) == ["none, Family, Pisa", "none, Family, Pisa"])
    let rename = try #require(try await test.changes.undo())
    #expect(rename.undone.change.isEmpty && rename.undone.takenName == nil)
    guard case .keywords(let creation) = try await test.changes.undo()?.undone.change else {
        Issue.record("there was nothing to undo")
        return
    }
    #expect(creation.deletedKeywords.map(\.id) == [family.id, pisa.id])
    #expect(try test.state() == start)
    #expect(await test.changes.state.undo == nil)
}

/// Otherwise a test could pass with it although SQLite fails.
@Test func theFakeRefusesLinksToKeywordsThatDoNotExist() throws {
    let test = try UndoTest(.fake)
    let fake = try #require(test.catalog as? FakeCatalog)
    let item = try #require(try test.items(1).first)
    #expect(throws: CatalogError.storageFailure) { try fake.setKeywords([99], of: item) }
    #expect(try test.keywords.counts(ofSelection: [1]).onAll.isEmpty)
}

@Test func aFailedDeletionChangesNothing() async throws {
    let test = try UndoTest(.grdb)
    let database = try #require(test.catalog as? CatalogDatabase)
    // Without the actor, so that there is nothing to undo.
    let choice = KeywordChoice.new(KeywordPath(try KeywordName("Italy"), [try KeywordName("Rome")]), inside: nil)
    let new = try test.keywords.add([choice], to: test.items(1, 2)).newKeywords
    let before = try test.state()
    // Rome is gone by the time that Italy is refused.
    try database.write { db in
        try db.execute(sql: """
            CREATE TRIGGER broken BEFORE DELETE ON keywords WHEN OLD.id = \(new[0].id)
            BEGIN SELECT RAISE(ABORT, 'broken'); END;
            """)
    }
    await #expect(throws: CatalogError.storageFailure) { try await test.changes.deleteKeyword(new[0].id) }
    #expect(try test.state() == before)
    #expect(await test.changes.state == .init())
}

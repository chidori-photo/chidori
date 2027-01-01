// Scenarios: features/collections/undo-collections.feature (@ui)
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Trips(Italy, Europe(Alps)) and Printed, which Alps uses.
@MainActor
private struct Collections {
    let browser: ShuffledBrowser
    let trips, europe, italy, alps, printed: Int64

    var model: AppModel { browser.model }

    init() async throws {
        browser = try await ShuffledBrowser(order: .filename)
        let writer = try browser.writer
        trips = try writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
        europe = try writer.createCollectionFolder(named: CollectionName("Europe"), inFolder: trips).id
        italy = try await browser.create("Italy", .label(.red), in: trips)
        printed = try await browser.create("Printed", .kind(.photo))
        alps = try await browser.create("Alps", .not(.collection(printed)), in: europe)
    }

    func collection(_ id: Int64) throws -> CollectionReference { try #require(model.collections.collection(id)) }
    func folder(_ id: Int64) throws -> CollectionFolder { try #require(try model.collections.tree?.folder(id: id)) }

    /// Everything that the catalog has about them.
    func saved() throws -> Saved {
        let service = try #require(model.environment?.smartCollections)
        let tree = try service.tree()
        return Saved(tree: tree, rules: try tree.collections.map { try service.collection($0.id) })
    }

    struct Saved: Equatable {
        let tree: CollectionTree
        let rules: [SmartCollection]
    }
}

/// What the user can do with smart collections and their folders, with the name in the Edit menu.
private enum Change: String, CaseIterable {
    case new = "New Smart Collection"
    case duplicate = "Duplicate Smart Collection"
    case rename = "Rename Smart Collection"
    case move = "Move Smart Collection"
    case edit = "Edit Smart Collection"
    case delete = "Delete Smart Collection"
    case newFolder = "New Collection Folder"
    case renameFolder = "Rename Collection Folder"
    case moveFolder = "Move Collection Folder"
    case deleteFolder = "Delete Collection Folder"

    @MainActor
    func make(in collections: Collections) async throws {
        let model = collections.model
        switch self {
        case .new:
            model.saveFilter(
                FilterToSave(rules: try RuleTree(.label(.blue)), text: "", folderID: collections.europe), as: "Blue")
        case .duplicate: model.duplicate(try collections.collection(collections.italy))
        case .rename: try rename(.collection(collections.collection(collections.italy)), in: model)
        case .move: model.move(.collection(collections.italy), to: nil)
        case .edit:
            await model.editRules(of: try collections.collection(collections.italy))
            let editor = try #require(model.collections.editor)
            editor.name = "Rome"
            editor.setGroupKind(.none, of: editor.lines[0].id)
            model.saveEditedCollection()
        case .delete: model.delete(try collections.collection(collections.italy))
        case .newFolder:
            model.newCollectionFolder(at: .collection(collections.italy))
            model.saveName("Asia", for: try #require(model.collections.naming))
        case .renameFolder: try rename(.folder(collections.folder(collections.trips)), in: model)
        case .moveFolder: model.move(.folder(collections.europe), to: nil)
        case .deleteFolder:
            model.askToDelete(try collections.folder(collections.trips))
            model.delete(try #require(model.collections.folderToDelete))
        }
        await model.newestChange?.value
    }

    @MainActor
    private func rename(_ entry: CollectionEntry, in model: AppModel) throws {
        model.askToRename(entry)
        model.saveName("Journeys", for: try #require(model.collections.naming))
    }
}

/// ⌘Z used to take back the label of the photo instead.
@MainActor
@Test(arguments: Change.allCases)
private func undoTakesBackTheChangeAndNotTheOneToPhotos(change: Change) async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let model = collections.model
    let photo = collections.browser.shown[0]
    model.selectItem(photo)
    await model.setSelectedItemLabel(.red)
    let before = try collections.saved()

    try await change.make(in: collections)
    let after = try collections.saved()
    try #require(after != before)
    #expect(model.undoMenu == UndoMenu(undo: change.rawValue, redo: nil))

    await model.takeBack(.undo).value
    #expect(try collections.saved() == before)
    #expect(model.collections.tree == before.tree, "the sidebar shows it at once")
    #expect(try collections.browser.item(photo).colorLabel == .red)
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label", redo: change.rawValue))

    await model.takeBack(.redo).value
    #expect(try collections.saved() == after)
    #expect(model.collections.tree == after.tree)
    #expect(model.undoMenu == UndoMenu(undo: change.rawValue, redo: nil))
}

// MARK: - What the window shows

@MainActor
@Test func theListShowsWhatIsBackAndMyHighlightStays() async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let model = collections.model
    try await Change.delete.make(in: collections)
    model.collections.highlighted = .folder(collections.europe)
    model.expandsCollections = false
    await model.takeBack(.undo).value
    #expect(model.collections.revealed?.id == .collection(collections.italy))
    #expect(model.collections.revealed?.needsSelection == false)
    #expect(model.collections.highlighted == .folder(collections.europe))
    #expect(model.expandsCollections)
    #expect(model.undoReport == UndoReport(
        text: "Undid “Delete Smart Collection” for “Italy”.", isShown: true, kind: .done))
}

/// Its former rules can perhaps be read, which nobody knows before it is opened.
@MainActor
@Test func whatIsBackIsNotMarkedAsOneThatCannotBeOpened() async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let (model, browser) = (collections.model, collections.browser)
    let id = try await browser.create("All", .not(.label(.red)))
    await model.editRules(of: try collections.collection(id))
    let editor = try #require(model.collections.editor)
    editor.setGroupKind(.none, of: editor.lines[0].id)
    model.saveEditedCollection()
    await model.newestChange?.value
    model.collections.unopenable.insert(id)

    await model.takeBack(.undo).value
    #expect(model.collections.unopenable.isEmpty)
}

/// Italy has all photos, then only those with a red label, and then all of them again.
@MainActor
@Test func theOpenOneGetsItsOldRulesBack() async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let (model, browser) = (collections.model, collections.browser)
    let photo = browser.shown[0]
    let id = try await browser.create("All", .not(.label(.red)))
    try browser.label(.red, [photo])
    await model.openCollection(id)
    try browser.requireOpen("All")
    let before = browser.shown
    try #require(!before.contains(photo))
    await model.editRules(of: try collections.collection(id))
    let editor = try #require(model.collections.editor)
    editor.setGroupKind(.none, of: editor.lines[0].id)
    model.saveEditedCollection()
    await model.newestChange?.value
    await waitUntil { browser.shown == [photo] }
    await waitUntil { model.collections.counts.isUpToDate }

    await model.takeBack(.undo).value
    await waitUntil { browser.shown.count == before.count }
    #expect(Set(browser.shown) == Set(before) && model.openName == "All")
    await waitUntil {
        model.collections.counts.isUpToDate && model.collections.counts.numbers[.collection(id)] == before.count
    }
}

@MainActor
@Test(arguments: [false, true])
func theFolderFromBeforeOpensIfUndoTakesTheOpenOneAway(inFolder: Bool) async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let model = collections.model
    // Redo of deleting Trips takes Italy away, and undo of making Blue takes that away.
    try await (inFolder ? Change.deleteFolder : .new).make(in: collections)
    if inFolder { await model.takeBack(.undo).value }
    let opened = try #require(model.collections.tree?.collections.first { $0.name?.text == (inFolder ? "Italy" : "Blue") })
    await model.openCollection(opened.id)
    try #require(model.selectedSource == .collection(opened.id))
    await model.takeBack(inFolder ? .redo : .undo).value
    await waitUntil { model.openContents?.source == .folder(collections.browser.trip.id) }
    #expect(model.selectedSource == .folder(collections.browser.trip.id))
}

/// Not the label: I meant the move, which is refused.
@MainActor
@Test func undoOfAChangeThatIsRefusedUndoesNothing() async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let model = collections.model
    try await collections.browser.create("italy", .noKeyword)
    let photo = collections.browser.shown[0]
    model.selectItem(photo)
    await model.setSelectedItemLabel(.red)
    let before = try collections.saved()
    model.move(.collection(collections.italy), to: nil)
    await model.takeBack(.undo).value
    #expect(try collections.saved() == before)
    #expect(model.collections.error != nil)
    #expect(try collections.browser.item(photo).colorLabel == .red)
    #expect(model.undoReport?.text == "Nothing was undone, because the change before failed.")
    #expect(model.undoMenu.undo == "Set Red Label")
}

@MainActor
@Test func anUndoThatNoLongerFitsSaysWhy() async throws {
    let collections = try await Collections()
    defer { collections.browser.remove() }
    let model = collections.model
    try await Change.new.make(in: collections)
    let blue = try #require(model.collections.tree?.collections.last)
    // Not through the history, as if something else did it.
    try await collections.browser.create("Winter", .collection(blue.id))
    await model.takeBack(.undo).value
    #expect(model.undoReport == UndoReport(
        text: "Couldn't undo “New Smart Collection” for “Blue”, because the rules of “Winter” name it.",
        isShown: true, kind: .problem))
    #expect(model.collections.collection(blue.id) == blue)
}

@Test(arguments: [
    (.collectionNameTaken(by: .folder(.init(id: 9, parentID: nil, name: try CollectionName("Italy")))),
     "another collection folder is called “Italy” by now"),
    (.collectionEntryChanged(.collection(.init(id: 1, name: nil))), "it has changed since"),
    (.smartCollectionNotFound(1), "it is gone"),
    (.smartCollectionNotFound(2), "the rules from before name a smart collection that is gone"),
    (.collectionFolderNotFound(1), "the collection folder that it was in is gone"),
    (.smartCollectionLoop([]), "it would use itself with the rules from before"),
] as [(CatalogError, String)])
func eachReasonWhyUndoNoLongerFitsIsSaid(refusal: CatalogError, reason: String) throws {
    let record = CollectionRecord(
        .collection(.init(id: 1, name: try CollectionName("Italy"))), storedName: Data("Italy".utf8), storedComparedName: Data("italy".utf8))
    #expect(UndoText.report(.changed(from: record, to: record), refusal: refusal, "“Edit Smart Collection”", .redo)
        == "Couldn't redo “Edit Smart Collection” for “Italy”, because \(reason).")
}

@Test(arguments: [
    (.collectionFolderChanged(.init(folderIDs: [], collectionIDs: [])), "there is something else in it now"),
    (.collectionFolderInsideItself(1), "its former place is inside it now"),
    (.collectionFolderNotFound(1), "it is gone"),
    (.smartCollectionInUse(by: [.init(id: 1, name: nil)]), "the rules of “Unreadable name” name a smart collection in it"),
] as [(CatalogError, String)])
func eachReasonWhyUndoOfAFolderNoLongerFitsIsSaid(refusal: CatalogError, reason: String) throws {
    let record = CollectionRecord(
        .folder(.init(id: 1, parentID: nil, name: try CollectionName("Trips"))), storedName: Data("Trips".utf8),
        storedComparedName: Data("trips".utf8))
    #expect(UndoText.report(.changed(from: record, to: record), refusal: refusal, "“Move Collection Folder”", .undo)
        == "Couldn't undo “Move Collection Folder” for “Trips”, because \(reason).")
}
#endif

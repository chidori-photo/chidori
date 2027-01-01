// Scenarios: features/collections/collection-folders.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension AppModel {
    /// Types this into the sheet for a new collection folder and saves it.
    func enterFolderName(_ typed: String) async throws {
        saveName(typed, for: try #require(collections.naming))
        await newestChange?.value
    }

    /// Asks before deleting, and agrees.
    func deleteFolder(_ id: Int64) async throws {
        askToDelete(try #require(collections.entry(.folder(id))))
        let asked = try #require(collections.folderToDelete)
        collections.folderToDelete = nil
        delete(asked)
        await newestChange?.value
    }

    /// Deletes an empty one behind the window's back.
    func removeFolder(_ id: Int64) throws {
        try collectionWriter.deleteCollectionFolder(
            id, expecting: CollectionFolderContents(folderIDs: [id], collectionIDs: []))
    }
}

// MARK: - Making one

@MainActor
@Test(arguments: ["Library menu", "plus", "context menu"])
func aNewFolderIsMadeAndShown(way: String) async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    try model.addCollection("Italy", in: trips)
    try model.addCollection("Best")
    await model.readCollections()
    let shown = model.folderContents?.snapshot
    let title = "New Collection Folder…"
    switch way {
    case "Library menu": chooseItem(title, in: LibraryMenuItems(model: model))
    case "plus": chooseItem(title, in: CollectionAddItems(model: model))
    default: try model.collectionMenu(for: [.folder(trips)]).choose(title)
    }
    let naming = try #require(model.collections.naming)
    let sheet = OffscreenWindow(CollectionNameView(model: model, naming: naming))
    defer { sheet.close() }
    #expect(sheet.isButtonEnabled("Save") == false, "without a name")
    let place = way == "context menu" ? "in “Trips”" : "at the top level"
    #expect(sheet.spokenNames(.staticText).contains(
        "It will be \(place). It can hold smart collections and other collection folders."))

    model.expandsCollections = false
    try await model.enterFolderName(" Family  photos ")
    #expect(model.collections.naming == nil)
    #expect(model.collectionRows == (way == "context menu"
        ? ["Trips(Family photos, Italy)", "Best"] : ["Family photos", "Trips(Italy)", "Best"]))
    let made = try #require(model.collections.tree?.folders.first { $0.name?.text == "Family photos" })
    #expect(model.collections.revealed?.id == .folder(made.id))
    #expect(model.collections.highlighted == nil, "the user didn't choose it")
    #expect(model.expandsCollections)
    #expect(model.spokenText?.text == "Made the collection folder “Family photos” \(place)")
    #expect(model.folderContents?.snapshot == shown, "the photos stay")
}

/// What is highlighted says where, as the sheet does.
@MainActor
@Test func somethingNewGoesWhereTheHighlightIs() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let italy = try model.addCollection("Italy", in: trips)
    let best = try model.addCollection("Best")
    await model.readCollections()
    let cases: [(CollectionRowID?, Int64?)] = [
        (nil, nil), (.collection(best), nil), (.collection(italy), trips), (.folder(trips), trips),
    ]
    for (row, folderID) in cases {
        model.collections.highlighted = row
        model.newCollectionFolder()
        #expect(try #require(model.collections.naming).folderID == folderID)
        model.collections.naming = nil
        await model.newSmartCollection()
        #expect(try #require(model.collections.editor).folderID == folderID)
        model.collections.editor = nil
    }
    // A right-click is about its row, whatever is highlighted.
    try model.collectionMenu(for: [.collection(best)]).choose("New Smart Collection…")
    await waitUntil { model.collections.editor != nil }
    #expect(model.collections.editor?.folderID == nil)
}

@MainActor
@Test func aNewSmartCollectionGoesIntoTheChosenFolder() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let europe = try model.addCollectionFolder("Europe", in: trips)
    try model.addCollection("Italy", in: europe)
    await model.readCollections()
    #expect(model.collections.places.map(\.path) == ["Top Level", "Trips", "Trips/Europe"])
    await model.newSmartCollection()
    let editor = try #require(model.collections.editor)
    editor.folderID = trips
    #expect(editor.hasChanges, "Cancel has to ask")
    editor.folderID = nil
    #expect(!editor.hasChanges)
    editor.name = "Italy"
    #expect(editor.whyNotSaved(in: model.collections.tree) == nil)
    // The same name can be free in one folder and taken in another.
    editor.folderID = europe
    #expect(editor.shownNameProblem(in: model.collections.tree) == "There is already a smart collection named “Italy”.")
    editor.folderID = trips
    model.saveEditedCollection()
    await model.newestChange?.value
    #expect(model.collectionRows == ["Trips(Europe(Italy), Italy)"])
    let made = try #require(model.collections.tree?.collections.first { $0.folderID == trips })
    #expect(model.collections.revealed?.id == .collection(made.id))
    #expect(model.collections.highlighted == nil)
    #expect(model.spokenText?.text == "Saved the smart collection “Italy” in “Trips”")
}

/// The sheet says where, and a name only has to be free there.
@MainActor
@Test(arguments: [false, true])
func theFilterIsSavedWhereTheHighlightIs(isPlaceGone: Bool) async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let europe = try model.addCollectionFolder("Europe", in: trips)
    if !isPlaceGone { try model.addCollection("Italy", in: europe) }
    try model.addCollection("Best")
    await model.readCollections()
    model.collections.highlighted = .folder(europe)
    await model.filter(labels: [.red])
    model.askToSaveFilter()
    let filter = try #require(model.collections.filterToSave)
    let sheet = OffscreenWindow(SaveFilterView(model: model, filter: filter))
    defer { sheet.close() }
    #expect(sheet.spokenNames(.staticText).contains(
        "The photos in “Photos” that fit the filter: Red. It will be in “Trips/Europe”."))
    // The user goes elsewhere before saving.
    model.collections.highlighted = nil
    if isPlaceGone {
        try model.removeFolder(europe)
        model.saveFilter(filter, as: "Red")
        await model.newestChange?.value
        #expect(model.collections.error?.userMessage
            == "The smart collection “Red” wasn't saved. The collection folder that it should go into was deleted.")
        #expect(model.collectionRows == ["Trips", "Best"], "the list has caught up")
        return
    }
    model.saveFilter(filter, as: "Italy")
    await model.newestChange?.value
    #expect(model.collections.error?.userMessage
        == "The filter wasn't saved. There is already a smart collection named “Italy”.")
    model.saveFilter(filter, as: "Best")
    await model.newestChange?.value
    #expect(model.collectionRows == ["Trips(Europe(Best, Italy))", "Best"])
    let saved = try #require(model.collections.tree?.collections.first {
        $0.name?.text == "Best" && $0.folderID == europe
    })
    #expect(model.collections.revealed?.id == .collection(saved.id))
    #expect(model.collections.highlighted == nil)
    #expect(model.spokenText?.text == "Saved the smart collection “Best” in “Trips/Europe”")
}

/// Its folder can be gone by the time that it is saved.
@MainActor
@Test func theEditorStaysIfTheChosenFolderIsGone() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let family = try model.addCollectionFolder("Family")
    await model.readCollections()
    model.collections.highlighted = .folder(trips)
    await model.newSmartCollection()
    let editor = try #require(model.collections.editor)
    editor.name = "Italy"
    try model.removeFolder(trips)
    model.saveEditedCollection()
    await model.newestChange?.value
    #expect(model.collections.editor === editor && editor.name == "Italy" && !editor.isSaving)
    #expect(editor.failure
        == "The smart collection wasn't saved, because the collection folder that it should go into was deleted.")
    #expect(editor.folderID == nil)
    #expect(model.collectionRows == ["Family"])
    editor.folderID = family
    #expect(editor.failure == nil, "it was about the other place")
}

// MARK: - A name that is refused

@MainActor
@Test func aFolderNameThatIsTakenIsRefusedWithTheReason() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    try model.addCollection("Italy", in: trips)
    await model.readCollections()
    model.newCollectionFolder(at: .folder(trips))
    let naming = try #require(model.collections.naming)
    let tree = model.collections.tree
    #expect(naming.problem(with: "ITALY", in: tree) == "There is already a smart collection named “Italy”.")
    #expect(naming.problem(with: "Trips", in: tree) == nil, "in another folder")
    #expect(naming.problem(with: "  ", in: tree) == "Enter a name.")

    // The window doesn't know this one yet.
    try model.addCollectionFolder("Family", in: trips)
    try await model.enterFolderName("family")
    #expect(model.collections.naming === naming, "the text stays")
    #expect(naming.failure(of: "family") == "There is already a collection folder named “Family”.")
    #expect(naming.failure(of: "famil") == nil, "only that text was refused")
    #expect(model.collectionRows == ["Trips(Family, Italy)"], "the list has caught up")
    // Pressing Return twice makes one.
    model.saveName("Friends", for: naming)
    try await model.enterFolderName("Friends")
    #expect(model.collections.error == nil)
    #expect(model.collections.naming == nil)
    #expect(model.collectionRows == ["Trips(Family, Friends, Italy)"])
}

/// Otherwise the text could never be saved.
@MainActor
@Test func aFolderForAPlaceThatIsGoneIsRefusedAndThenGoesToTheTopLevel() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    await model.readCollections()
    model.newCollectionFolder(at: .folder(trips))
    try model.removeFolder(trips)
    try await model.enterFolderName("Europe")
    #expect(model.collections.naming?.failure(of: "Europe")
        == "The collection folder that it should go into was deleted. Now it will be at the top level.")
    #expect(model.collectionRows == [])
    try await model.enterFolderName("Europe")
    #expect(model.collections.naming == nil && model.collectionRows == ["Europe"])
}

@MainActor
@Test func cancelingBeforeItsTurnMakesNoFolder() async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    model.newCollectionFolder()
    model.saveName("Trips", for: try #require(model.collections.naming))
    model.collections.naming = nil
    gate.open()
    await model.newestChange?.value
    #expect(try model.collectionWriter.collectionTree().folders.isEmpty)
}

@MainActor
@Test(arguments: [false, true])
func quittingWaitsForANewFolder(isRefused: Bool) async throws {
    let model = PreviewFixtures.makeModel()
    await model.readCollections()
    if isRefused { try model.addCollectionFolder("trips") }
    model.newCollectionFolder()
    model.saveName("Trips", for: try #require(model.collections.naming))
    var answers: [Bool] = []
    #expect(!model.canQuit { answers.append($0) })
    await waitUntil { !answers.isEmpty }
    #expect(answers == [!isRefused])
    #expect(try model.collectionWriter.collectionTree().folders.map { CollectionText.name($0.name) }
        == [isRefused ? "trips" : "Trips"])
}

// MARK: - Deleting one

@MainActor
@Test func aFolderIsDeletedOnlyAfterAQuestionThatSaysHowMuchIsInIt() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let europe = try model.addCollectionFolder("Europe", in: trips)
    let printed = try model.addCollection("Printed", in: europe)
    try model.addCollection("Italy", .not(.collection(printed)), in: trips)
    try model.addCollection("Best")
    let empty = try model.addCollectionFolder("Empty")
    await model.readCollections()
    let shown = model.folderContents?.snapshot
    func library() -> NSMenu { NSHostingMenu(rootView: LibraryMenuItems(model: model)) }
    let title = "Delete Collection Folder…"
    #expect(!menuTitles(library()).contains(title), "none is highlighted")
    model.collections.highlighted = .folder(trips)
    #expect(menuTitles(library()).contains(title) && grayItems(library())[title] == nil)
    #expect(grayItems(library())["Edit Rules…"] != nil, "a folder has none")
    chooseItem(title, in: LibraryMenuItems(model: model))
    let asked = try #require(model.collections.folderToDelete)
    #expect(asked.folder.id == trips)
    #expect(CollectionText.folderQuestionDetails(asked)
        == "This also deletes 1 collection folder and 2 smart collections in it. No photo is deleted. You can undo it until you quit chidori.")
    #expect(model.collectionRows == ["Empty", "Trips(Europe(Printed), Italy)", "Best"])
    model.collections.folderToDelete = nil

    try model.collectionMenu(for: [.folder(empty)]).choose("Delete…")
    #expect(CollectionText.folderQuestionDetails(try #require(model.collections.folderToDelete))
        == "It is empty. No photo is deleted. You can undo it until you quit chidori.")
    model.collections.folderToDelete = nil

    try await model.deleteFolder(trips)
    #expect(model.collectionRows == ["Empty", "Best"])
    #expect(model.collections.highlighted == nil && model.collections.error == nil)
    #expect(model.spokenText?.text == "Deleted the collection folder “Trips”")
    #expect(model.folderContents?.snapshot == shown)
}

@MainActor
@Test func aFolderStaysWhileOthersUseWhatIsInIt() async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let other = try model.addCollectionFolder("Other")
    let printed = try model.addCollection("Printed", in: trips)
    try model.addCollection("Italy", .not(.collection(printed)), in: other)
    try model.addCollection("Best", .not(.collection(printed)))
    await model.readCollections()
    let rows = model.collectionRows
    try await model.deleteFolder(trips)
    let message = "The collection folder “Trips” wasn't deleted, because the rules of “Other/Italy” and “Best” "
        + "name a smart collection in it."
    #expect(model.collections.error?.userMessage == message)
    #expect(model.spokenText?.text == "Problem: \(message)")
    #expect(model.collectionRows == rows)
}

/// The user agreed to something else, also if the numbers are the same.
@MainActor
@Test(arguments: ["one more", "another one", "another question"])
func theQuestionComesAgainIfSomethingElseIsInTheFolder(change: String) async throws {
    let model = PreviewFixtures.makeModel()
    let trips = try model.addCollectionFolder("Trips")
    let italy = try model.addCollection("Italy", in: trips)
    await model.readCollections()
    model.askToDelete(try #require(model.collections.entry(.folder(trips))))
    let asked = try #require(model.collections.folderToDelete)
    model.collections.folderToDelete = nil
    let france = try model.addCollection("France", in: trips)
    if change == "another one" { try model.collectionWriter.moveSmartCollection(italy, toFolder: nil) }
    model.delete(asked)
    if change == "another question" { model.newCollectionFolder() }
    // The user has to read it.
    var answers: [Bool] = []
    #expect(!model.canQuit { answers.append($0) })
    await model.newestChange?.value
    await waitUntil { !answers.isEmpty }
    #expect(answers == [false])
    #expect(model.collectionRows == (change == "another one" ? ["Trips(France)", "Italy"] : ["Trips(France, Italy)"]))
    if change == "another question" {
        #expect(model.collections.folderToDelete == nil)
        #expect(model.collections.error?.userMessage == "Couldn't delete the collection folder “Trips”. Try again.")
        return
    }
    let again = try #require(model.collections.folderToDelete)
    #expect(again.contents.collectionIDs == (change == "another one" ? [france] : [italy, france]))
    #expect(CollectionText.folderQuestionDetails(again) == "Something in it has changed meanwhile. This also deletes "
        + "\(change == "another one" ? "1 smart collection" : "2 smart collections") in it. "
        + "No photo is deleted. You can undo it until you quit chidori.")
    model.collections.folderToDelete = nil
    model.delete(again)
    await model.newestChange?.value
    #expect(model.collectionRows == (change == "another one" ? ["Italy"] : []))
}

@MainActor
@Test(arguments: [false, true])
func deletingAFolderClosesTheOpenOneInItAndNoOther(isInside: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let before = try #require(model.openName)
    let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    let europe = try browser.writer.createCollectionFolder(named: CollectionName("Europe"), inFolder: trips).id
    let id = try await browser.create("Photos", .kind(.photo), in: isInside ? europe : nil)
    await model.openCollection(id)
    try browser.requireOpen("Photos")
    let shown = browser.shown
    model.selectItem(shown[3])
    try await model.deleteFolder(trips)
    if isInside {
        await waitUntil { model.openName == before && model.openContents != nil }
        #expect(model.openName == before)
    } else {
        await waitUntilMainThreadIsIdle()
        #expect(model.openName == "Photos" && browser.shown == shown && model.selectedItemID == shown[3])
    }
}

/// Rules never name a place or a name, so the photos of the open one still fit or don't, as before.
@MainActor
@Test(arguments: ["new folder", "save the filter", "delete", "delete the folder"])
func aChangeOfTheListComparesNoPhotos(change: String) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let trips = try browser.writer.createCollectionFolder(named: CollectionName("Trips"), inFolder: nil).id
    let red = try await browser.create("Red", .label(.red))
    let id = try await browser.create("Photos", .kind(.photo))
    await model.openCollection(id)
    try browser.requireOpen("Photos")
    let (before, count) = (model.collectionRows, browser.comparison.changeCount)
    switch change {
    case "new folder":
        model.newCollectionFolder()
        try await model.enterFolderName("Family")
    case "save the filter":
        model.saveFilter(FilterToSave(rules: try RuleTree(.label(.blue)), text: "", folderID: trips), as: "Blue")
        await model.newestChange?.value
    case "delete":
        model.delete(try #require(model.collections.collection(red)))
        await model.newestChange?.value
    default:
        try await model.deleteFolder(trips)
    }
    #expect(model.collectionRows != before)
    #expect(browser.comparison.changeCount == count && browser.comparison.isUpToDate)
    // A label can change it.
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.red)
    #expect(browser.comparison.changeCount > count)
}

/// A change can take the highlighted row into a folder that is closed.
@MainActor
@Test func aRowIsRevealedOnceAndOnlyWhileItIsHighlighted() throws {
    let controller = OutlineTreeController<Int>()
    func node(_ id: Int, _ children: [OutlineNodeSnapshot<Int>] = []) -> OutlineNodeSnapshot<Int> {
        OutlineNodeSnapshot(id: id, title: "\(id)", detail: nil, children: children)
    }
    controller.setNodes([node(1, [node(2)]), node(3)])
    controller.setExpanded(false, for: 1)
    controller.syncSelectionFromBinding([3])
    controller.reveal(OutlineReveal(id: 2, number: 1))
    #expect(!controller.isExpanded(1), "another row is highlighted by now")

    controller.setNodes([node(1, [node(2), node(3)])])
    #expect(!controller.isExpanded(1) && controller.selectedIDs == [])
    controller.reveal(OutlineReveal(id: 3, number: 2))
    #expect(controller.isExpanded(1) && controller.selectedIDs == [3])
    controller.setExpanded(false, for: 1)
    controller.reveal(OutlineReveal(id: 3, number: 2))
    #expect(!controller.isExpanded(1), "the user closed it")
    controller.reveal(OutlineReveal(id: 3, number: 3))
    #expect(controller.isExpanded(1))
}

/// Nobody has selected something new, and showing it doesn't either.
@MainActor
@Test func aNewRowIsRevealedOnceWithoutAHighlight() {
    let controller = OutlineTreeController<Int>()
    func node(_ id: Int, _ children: [OutlineNodeSnapshot<Int>] = []) -> OutlineNodeSnapshot<Int> {
        OutlineNodeSnapshot(id: id, title: "\(id)", detail: nil, children: children)
    }
    controller.setNodes([node(1, [node(2)]), node(3)])
    controller.setExpanded(false, for: 1)
    controller.syncSelectionFromBinding([3])
    var selections = 0
    controller.onSelectionChange = { _ in selections += 1 }
    let request = OutlineReveal(id: 2, number: 1, needsSelection: false)
    controller.reveal(request)
    #expect(controller.isExpanded(1) && controller.selectedIDs == [3] && selections == 0)
    controller.setExpanded(false, for: 1)
    controller.reveal(request)
    #expect(!controller.isExpanded(1), "the user closed it")
}

// MARK: - In the window

extension WindowTests {
    /// Tab gets to the menu whatever Keyboard Navigation is set to.
    @Test func theEditorHasTheFoldersForANewOne() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        await model.newSmartCollection()
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        func places() -> NSPopUpButton? {
            app.views(NSPopUpButton.self, in: sheet.contentView).first { $0.accessibilityLabel() == "In" }
        }
        let menu = try #require(places())
        #expect(menu.itemTitles == ["Top Level", "Trips"] && menu.titleOfSelectedItem == "Top Level")
        #expect(menu.canBecomeKeyView && sheet.makeFirstResponder(menu) && sheet.firstResponder === menu)
        menu.selectItem(at: 1)
        menu.sendAction(menu.action, to: menu.target)
        let new = try #require(model.collections.editor)
        #expect(new.folderID == 1)
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        new.name = "Rome"
        model.saveEditedCollection()
        await app.settle()
        #expect(places()?.isEnabled == false, "what is being saved can't change")
        #expect(new.takeBackSaving())
        model.collections.editor = nil
        await waitUntil { app.window.attachedSheet == nil }

        // An old one is where it was.
        await model.editRules(of: try #require(model.collections.tree?.collections.first))
        let editor = try #require(model.collections.editor)
        #expect(editor.folderID == 1 && !editor.hasChanges)
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let next = try #require(app.window.attachedSheet)
        let menus = app.views(NSPopUpButton.self, in: next.contentView).map { $0.accessibilityLabel() }
        #expect(menus.contains("What the rule is about") && menus.contains("In"))
    }

    /// Also with a reason that the window doesn't see by itself. Then it can be tried again.
    @Test(arguments: [false, true])
    func aRefusedFolderNameStaysInTheSheet(isPlaceGone: Bool) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        let work = try model.addCollectionFolder("Work")
        await model.readCollections()
        model.newCollectionFolder(at: isPlaceGone ? .folder(work) : nil)
        try #require(model.collections.naming != nil)
        app.window.openForSheets()
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        let field = try #require(app.views(NSTextField.self, in: sheet.contentView).first { $0.isEditable })
        sheet.makeFirstResponder(field)
        let editor = try #require(sheet.firstResponder as? NSTextView)
        editor.insertText("Friends", replacementRange: NSRange(location: 0, length: 0))
        await app.settle()
        // Behind the window's back.
        try model.removeFolder(work)
        if !isPlaceGone { try model.addCollection("friends") }
        #expect(sheet.performKeyEquivalent(with: try app.keyEvent(.returnKey)))
        await model.newestChange?.value
        await app.settle()
        #expect(app.window.attachedSheet === sheet)
        #expect(field.stringValue == "Friends")
        let reason = isPlaceGone
            ? "The collection folder that it should go into was deleted. Now it will be at the top level."
            : "There is already a smart collection named “friends”."
        #expect(try ExposedElement(#require(sheet.contentView)).all.map(\.text).contains(reason))
        #expect(model.collectionRows == ["Trips(Italy)"] + (isPlaceGone ? [] : ["friends"]) + ["To Print"])
    }

    @Test func theWindowAsksBeforeAFolderIsDeleted() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        model.askToDelete(try #require(model.collections.entry(.folder(1))))
        await waitUntil { app.window.attachedSheet != nil }
        model.collections.folderToDelete = nil
        await waitUntil { app.window.attachedSheet == nil }
        #expect(model.collectionRows == ["Trips(Italy)", "To Print"])
    }

    /// macOS closes a sheet before it asks chidori to quit, unless the sheet forbids quitting. Then
    /// nothing happens at all, and logging out or shutting down stops there.
    @Test(arguments: ["new folder", "filter"])
    func macOSCanQuitWhileANameIsAskedFor(what: String) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        if what == "filter" {
            await model.filter(labels: [.red])
            model.askToSaveFilter()
        } else {
            model.newCollectionFolder()
        }
        try #require(model.collections.isAsking)
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        #expect(!sheet.preventsApplicationTerminationWhenModal)
        // As in `macOSCanQuitWhileTheSheetIsOpen`. A text that wasn't saved goes along.
        _ = sheet.perform(NSSelectorFromString("_dismissModalForTerminate"))
        await waitUntil { app.window.attachedSheet == nil }
        #expect(!model.collections.isAsking && model.collections.error == nil)
        #expect(model.canQuit { _ in })
        #expect(model.collectionRows == ["Trips(Italy)", "To Print"])
    }

    @Test(arguments: [false, true])
    func macOSQuitsOnceTheNameIsSaved(isRefused: Bool) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        if isRefused { try model.addCollection("Family") }
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        model.newCollectionFolder()
        let naming = try #require(model.collections.naming)
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        model.saveName("Family", for: naming)
        _ = sheet.perform(NSSelectorFromString("_dismissModalForTerminate"))
        var answers: [Bool] = []
        #expect(!model.canQuit { answers.append($0) })
        await app.settle()
        #expect(answers == [] && model.collections.naming === naming)
        gate.open()
        await waitUntil { !answers.isEmpty }
        #expect(answers == [!isRefused])
        await app.settle()
        if isRefused {
            #expect(app.window.attachedSheet === sheet)
            #expect(naming.failure(of: "Family") == "There is already a smart collection named “Family”.")
            model.collections.naming = nil
            await waitUntil { app.window.attachedSheet == nil }
        } else {
            #expect(model.collectionRows == ["Family", "Trips(Italy)", "To Print"])
        }
    }

    /// macOS closes the question then. In one of two trials it did that by choosing the first button,
    /// which deletes. So this one still forbids it.
    @Test(arguments: [false, true])
    func quittingNeverAnswersAQuestionBeforeDeleting(isFolder: Bool) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        let row: CollectionRowID = isFolder ? .folder(1) : .collection(1)
        model.askToDelete(try #require(model.collections.entry(row)))
        try #require(model.collections.isAsking)
        await waitUntil { app.window.attachedSheet != nil }
        #expect(try #require(app.window.attachedSheet).preventsApplicationTerminationWhenModal)
        (model.collections.folderToDelete, model.collections.toDelete) = (nil, nil)
        await waitUntil { app.window.attachedSheet == nil }
    }

    /// As in the Keyword List. The menu bar can learn later than the list what is highlighted, and then
    /// has no item for the key.
    @Test(arguments: [false, true], [false, true])
    func commandDeleteAsksAboutWhatIsHighlightedInTheList(isFolder: Bool, isInMenu: Bool) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model)
        defer { app.close() }
        app.window.openForSheets()
        app.window.makeFirstResponder(try app.collectionList())
        model.collections.highlighted = isFolder ? .folder(1) : .collection(1)
        await app.settle()
        let menu = NSHostingMenu(rootView: LibraryMenuItems(model: model))
        menu.update()
        #expect(hasCommandDelete(menu) == (isFolder ? "Delete Collection Folder…" : "Delete Smart Collection…"))
        try app.pressCommandDelete(with: isInMenu ? menu : NSMenu())
        try #require(model.collections.isAsking)
        #expect((model.collections.folderToDelete?.folder.id == 1) == isFolder)
        #expect((model.collections.toDelete?.id == 1) == !isFolder)
        #expect(model.collectionRows == ["Trips(Italy)", "To Print"], "only asked")
        await waitUntil { app.window.attachedSheet != nil }
        (model.collections.folderToDelete, model.collections.toDelete) = (nil, nil)
        await waitUntil { app.window.attachedSheet == nil }
    }

    /// The row stays highlighted while the keys go elsewhere.
    @Test(arguments: [false, true])
    func commandDeleteElsewhereDeletesNoCollection(isMenuUpToDate: Bool) async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.makeFirstResponder(try app.collectionList())
        model.collections.highlighted = .folder(1)
        await app.settle()
        let menu = NSHostingMenu(rootView: LibraryMenuItems(model: model))
        menu.update()
        try #require(hasCommandDelete(menu) != nil)

        app.window.makeFirstResponder(try app.folderTree())
        // A new one, because an old one catches up with the model only later.
        let next = NSHostingMenu(rootView: LibraryMenuItems(model: model))
        #expect(grayItems(next)["Delete Collection Folder…"] == nil, "the item still works")
        #expect(hasCommandDelete(next) == nil)
        try app.pressCommandDelete(with: isMenuUpToDate ? next : menu)
        #expect(!model.collections.isAsking)

        model.goToKeywordList()
        await waitUntil { app.window.firstResponder is NSText }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        let text = try #require(app.window.firstResponder as? NSText)
        try #require(text.string == "rom")
        try app.pressCommandDelete(with: isMenuUpToDate ? next : menu)
        #expect(text.string == "" && !model.collections.isAsking)

        // The list keeps the keyboard in its own window while the keys go to another one.
        app.window.makeFirstResponder(try app.collectionList())
        await app.settle()
        let other = PretendWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let current = NSHostingMenu(rootView: LibraryMenuItems(model: model))
        current.update()
        try #require(hasCommandDelete(current) != nil)
        try app.pressCommandDelete(with: current, in: other)
        #expect(!model.collections.isAsking)

        // Nor does a list that is hidden take it.
        #expect(model.collections.hasKeyboard)
        model.expandsCollections = false
        await app.settle()
        #expect(!model.collections.hasKeyboard)
    }

    @Test(arguments: ["the list", "the window"])
    func whatIHaveClosedIsStillClosedWhenIHide(what: String) async throws {
        let model = PreviewFixtures.makeModel()
        let trips = try model.addCollectionFolder("Trips")
        let asia = try model.addCollectionFolder("Asia", in: trips)
        let japan = try model.addCollection("Japan", in: asia)
        try model.addCollection("Rome", in: try model.addCollectionFolder("Europe"))
        await model.readCollections()
        var app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        func hideAndShow(_ change: () -> Void = {}) async throws -> NSOutlineView {
            let before = try app.collectionList()
            if what == "the list" {
                model.expandsCollections = false
                await app.settle()
                change()
                model.expandsCollections = true
            } else {
                app.closeForGood()
                change()
                app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
            }
            await app.settle()
            let list = try app.collectionList()
            try #require(list !== before)
            return list
        }
        model.collections.show(.collection(japan))
        await app.settle()
        var list = try app.collectionList()
        #expect(list.numberOfRows == 5 && list.selectedRow == 4, "Europe, Rome, Trips, Asia, Japan")
        list.collapseItem(list.item(atRow: 3))
        list.collapseItem(list.item(atRow: 0))
        await app.settle()
        try #require(list.numberOfRows == 3)
        list = try await hideAndShow()
        #expect(list.numberOfRows == 3, "Europe, Trips and Asia")

        // What was moved or renamed meanwhile is still shown, wherever it is.
        list = try await hideAndShow { model.collections.show(.collection(japan)) }
        #expect(list.numberOfRows == 4 && list.selectedRow == 3)
    }

    /// In a closed folder, nobody would find it.
    @Test func theSavedFilterIsInViewAlsoInAClosedFolder() async throws {
        let model = PreviewFixtures.makeCollectionsModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        let list = try app.collectionList()
        model.collections.highlighted = .folder(1)
        list.collapseItem(list.item(atRow: 0))
        await model.filter(labels: [.red])
        model.askToSaveFilter()
        await waitUntil { app.window.attachedSheet != nil }
        await app.settle()
        let sheet = try #require(app.window.attachedSheet)
        sheet.makeFirstResponder(app.views(NSTextField.self, in: sheet.contentView).first { $0.isEditable })
        let editor = try #require(sheet.firstResponder as? NSTextView)
        func type(_ name: String) async throws -> [String] {
            editor.insertText(name, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            await app.settle()
            return ExposedElement(try #require(sheet.contentView)).all.map(\.text)
        }
        let isTaken = "There is already a smart collection named “Italy”."
        #expect(try await type("Italy").contains(isTaken), "in Trips")
        #expect(try await !type("To Print").contains { $0.hasPrefix("There is already") }, "only at the top level")
        let isSaved = sheet.performKeyEquivalent(with: try app.keyEvent(.returnKey))
        try #require(isSaved && !model.collections.isAsking)
        await model.newestChange?.value
        await waitUntil { app.window.attachedSheet == nil }
        await app.settle()
        #expect(model.collectionRows == ["Trips(Italy, To Print)", "To Print"])
        #expect(list.numberOfRows == 4 && list.selectedRowIndexes == [0], "Trips, which the user chose")
        #expect(list.visibleRect.contains(list.rect(ofRow: 2)))
    }

    /// The list is long, and the user has closed the folder with the open smart collection or hidden
    /// everything.
    @Test(arguments: ["a smart collection", "a filter", "a copy", "a collection folder"], ["closed", "hidden", "scrolled"])
    func somethingNewIsInViewWithoutAHighlight(what: String, before: String) async throws {
        let model = PreviewFixtures.makeModel()
        let trips = try model.addCollectionFolder("Trips")
        for number in 1...60 { try model.addCollection("Trip \(100 + number)", in: trips) }
        let italy = try model.addCollection("Italy", in: trips)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 700))
        defer { app.close() }
        app.window.openForSheets()
        await waitUntil { model.collections.tree?.collections.count == 61 }
        // A filter is about a folder, so that one stays open.
        let isFilter = what == "a filter"
        if isFilter {
            await model.filter(labels: [.red])
        } else {
            model.chooseCollectionRow(.collection(italy))
            await waitUntil { model.openName == "Italy" }
        }
        let openName = model.openName
        await app.settle()
        var list = try app.collectionList()
        switch before {
        case "closed": list.collapseItem(list.item(atRow: 0))
        case "hidden": model.expandsCollections = false
        // To the end that the new row isn't at.
        default:
            list.expandItem(list.item(atRow: 0))
            list.scrollRowToVisible(what == "a smart collection" ? 0 : list.numberOfRows - 1)
        }
        await app.settle()
        if before != "hidden" { try #require(app.window.makeFirstResponder(list)) }
        await app.settle()

        let folderID = isFilter ? nil : trips
        let row: CollectionRowID
        func made(_ name: String) throws -> CollectionRowID {
            .collection(try #require(model.collections.tree?.collections.first {
                $0.name?.text == name && $0.folderID == folderID
            }).id)
        }
        switch what {
        case "a smart collection":
            await model.newSmartCollection()
            await waitUntil { app.window.attachedSheet != nil }
            try #require(model.collections.editor).name = "Zoo"
            model.saveEditedCollection()
            await model.newestChange?.value
            row = try made("Zoo")
        case "a filter":
            model.askToSaveFilter()
            await waitUntil { app.window.attachedSheet != nil }
            model.saveFilter(try #require(model.collections.filterToSave), as: "Aachen")
            await model.newestChange?.value
            row = try made("Aachen")
        case "a copy":
            model.duplicate(try #require(model.collections.collection(italy)))
            await model.newestChange?.value
            row = try made("Italy copy")
        default:
            model.newCollectionFolder()
            await waitUntil { app.window.attachedSheet != nil }
            try await model.enterFolderName("Asia")
            row = .folder(try #require(model.collections.tree?.folders.first { $0.parentID == trips }).id)
        }
        await waitUntil { app.window.attachedSheet == nil }
        await app.settle()

        list = try app.collectionList()
        func index(of id: CollectionRowID) -> Int? {
            (0..<list.numberOfRows).first { (list.item(atRow: $0) as? OutlineNodeBox<CollectionRowID>)?.id == id }
        }
        let place = try #require(index(of: row), "its folder is open")
        #expect(list.visibleRect.contains(list.rect(ofRow: place)), "\(list.visibleRect) \(list.rect(ofRow: place))")
        #expect(model.openName == openName)
        #expect(list.selectedRowIndexes == (isFilter ? [] : [try #require(index(of: .collection(italy)))]))
        #expect(try app.folderTree().selectedRowIndexes.isEmpty == !isFilter)
        if before != "hidden" { #expect(app.window.firstResponder === list) }

        // The next one goes there too.
        model.newCollectionFolder()
        #expect(model.collections.naming?.folderID == folderID)
        model.collections.naming = nil
    }
}

extension HostedApp {
    /// The list of smart collections in the sidebar.
    func collectionList() throws -> NSOutlineView {
        try #require(views(NSOutlineView.self).first { $0.accessibilityLabel() == "Collections" })
    }
}

/// The item that has `⌘⌫`, if any.
@MainActor
private func hasCommandDelete(_ menu: NSMenu) -> String? {
    menu.items.first { $0.keyEquivalent == "\u{8}" && $0.keyEquivalentModifierMask == .command }?.title
}
#endif

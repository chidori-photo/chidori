// Scenarios: features/labeling/edit-keywords.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func makeModel(adding typed: String = "") async throws -> (AppModel, KeywordCatalogProbe) {
    let (model, probe) = try makeKeywordModel()
    if !typed.isEmpty {
        try model.createKeywords(typed)
    }
    model.expandsKeywordList = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    return (model, probe)
}

@MainActor
private extension AppModel {
    /// Cancels the question before.
    func askToDelete(_ path: String) async throws -> KeywordDeletion {
        keywordList.deletion = nil
        askToDeleteKeyword(try keywordID(path))
        await newestChange?.value
        return try #require(keywordList.deletion)
    }

    /// Answers the question as the dialog does, which closes first.
    func delete(_ path: String) async throws {
        let deletion = try await askToDelete(path)
        keywordList.deletion = nil
        deleteKeyword(deletion)
        await newestChange?.value
    }

    var shownPaths: [String] { keywordList.rows.map(\.path) }
}

@MainActor
@Test func iAmAskedWhatDeletingAKeywordAffects() async throws {
    let (model, _) = try await makeModel(adding: "Italy > Food, France > Food, Boats")
    let italy = try await model.askToDelete("Italy")
    #expect(italy.title == "Delete “Italy”?")
    #expect(italy.button == "Delete 3 Keywords")
    #expect(italy.message == """
        This deletes 3 keywords, this one and those inside it, and takes them away from \
        2 photos and videos. You can undo it until you quit chidori.
        """)
    let food = try await model.askToDelete("Italy > Food")
    #expect(food.title == "Delete “Italy > Food”?")
    #expect(food.button == "Delete Keyword")
    #expect(food.message == """
        This deletes 1 keyword and takes it away from 1 photo or video. \
        You can undo it until you quit chidori.
        """)
    #expect(try await model.askToDelete("France").size.photoCount == 1)
    // Nothing has changed so far.
    #expect(model.undoMenu.undo == nil)
    #expect(try model.savedKeywords(of: ["beach.jpg"]) == [["Family", "Italy > Rome"]])
}

@Test func theQuestionAlsoFitsKeywordsThatNoPhotoHas() {
    func message(_ keywords: Int) -> String {
        KeywordDeletion(keywordID: 1, path: "A", size: .init(keywordCount: keywords, photoCount: 0)).message
    }
    let end = "You can undo it until you quit chidori."
    #expect(message(1) == "This deletes 1 keyword. No photo or video has it. \(end)")
    #expect(message(2) == "This deletes 2 keywords, this one and those inside it. No photo or video has them. \(end)")
}

@MainActor
@Test func aDeletedKeywordIsGoneEverywhere() async throws {
    let (model, _) = try await makeModel()
    let rome = try model.keywordID("Italy > Rome")
    try model.select(["harbor.jpg"])
    model.changeSelectedKeyword(.add([.existing(rome)]))
    await model.newestChange?.value
    try model.select(["harbor.jpg"])
    try #require(model.recentKeywords.count == 1)
    try await model.delete("Italy")
    #expect(model.shownPaths == ["Family"])
    #expect(try model.savedKeywords(of: ["beach.jpg", "harbor.jpg"]) == [["Family"], []])
    #expect(model.recentKeywords.isEmpty)
    #expect(model.spokenText?.text == "Deleted “Italy” with 1 keyword inside it")
    #expect(model.undoMenu.undo == "Delete Keyword")

    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.shownPaths == ["Family", "Italy", "Italy > Rome"])
    #expect(try model.savedKeywords(of: ["beach.jpg", "harbor.jpg"]) == [["Family", "Italy > Rome"], ["Italy > Rome"]])
    #expect(model.recentKeywords.map(\.path) == ["Italy > Rome"])
    #expect(model.undoReport?.text == "Undid “Delete Keyword” for 2 photos and videos.")
    #expect(model.undoReport?.kind == .done)
}

/// Both for the keyword itself and for the one it is in.
@MainActor
@Test(arguments: ["Italy > Rome", "Italy"])
func theFilterLeavesOutADeletedKeyword(path: String) async throws {
    let (model, _) = try await makeModel()
    let all = model.folderContents?.snapshot.itemIDs
    let rome = try model.keywordID("Italy > Rome")
    let family = try model.keywordID("Family")
    await model.filter(keywords: [rome, family])
    try #require(model.folderContents?.snapshot.count == 1)
    try await model.delete(path)
    #expect(model.filtering.chosen.keywordIDs == [family])
    await model.waitForFilter()
    #expect(model.folderContents?.items.count == 3)
    model.clearFilter()
    await model.waitForFilter()
    #expect(model.folderContents?.snapshot.itemIDs == all)

    await model.takeBack(.undo).value
    #expect(!model.isFiltering)
    // Redo deletes it again.
    await model.filter(keywords: [rome])
    await model.takeBack(.redo).value
    await model.waitForFilter()
    #expect(!model.isFiltering)
    #expect(model.folderContents?.snapshot.itemIDs == all)
}

/// Even if ⇧K created it, it doesn't do so again.
@MainActor
@Test func aDeletedKeywordIsNoLongerChosen() async throws {
    let (model, _) = try await makeModel()
    try model.select(["harbor.jpg"])
    model.startChoosingKeyword()
    await model.addKeywords("Boats")
    model.toggleChosenKeyword()
    await model.newestChange?.value
    await model.readKeywordTree()
    try #require(model.chosenKeyword?.isNew == false)
    try await model.delete("Boats")
    #expect(model.chosenKeyword == nil)
    model.toggleChosenKeyword()
    await model.newestChange?.value
    #expect(model.keywordError == .noChosenKeyword)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.chosenKeyword?.path == "Boats")
}

@MainActor
@Test func aDeletedKeywordThatComesBackWithANumberIsNamed() async throws {
    let (model, _) = try await makeModel()
    try await model.delete("Italy")
    try model.createKeywords("Italy")
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.shownPaths == ["Family", "Italy", "Italy 2", "Italy 2 > Rome"])
    #expect(model.undoReport == UndoReport(
        text: "Undid “Delete Keyword” for 1 photo or video. “Italy” is called “Italy 2” now, because another keyword has its name.",
        isShown: true, kind: .problem))
}

@MainActor
@Test func aDeletionThatFailsIsSaid() async throws {
    let (model, probe) = try await makeModel()
    probe.setTreeFails(true)
    model.askToDeleteKeyword(1)
    await model.newestChange?.value
    #expect(model.keywordList.deletion == nil)
    #expect(model.keywordError == .failed)
    probe.setTreeFails(false)
    let family = try await model.askToDelete("Family")
    try await model.delete("Family")
    #expect(model.shownPaths == ["Italy", "Italy > Rome"])
    // Gone already, whether I am asked or have answered.
    model.keywordError = nil
    model.deleteKeyword(family)
    await model.newestChange?.value
    #expect(model.keywordError == .keywordNotFound)
    model.keywordError = nil
    model.askToDeleteKeyword(family.keywordID)
    await model.newestChange?.value
    #expect(model.keywordError == .keywordNotFound && model.keywordList.deletion == nil)
}

/// A window can only ask one question at a time.
@MainActor
@Test func anotherOpenQuestionStays() async throws {
    let (model, _) = try await makeModel()
    model.selectAllItems(activating: nil)
    model.keywordsToConfirm = KeywordsToConfirm(
        edit: .remove(1), names: ["Family"], photos: model.photosToChange, text: .init())
    model.askToDeleteKeyword(try model.keywordID("Italy > Rome"))
    await model.newestChange?.value
    #expect(model.keywordList.deletion == nil && model.keywordsToConfirm != nil)
    #expect(model.keywordError == .questionWasOpen(["Rome"]))
}

/// More or fewer keywords inside it, or photos with them, than the question said.
@MainActor
@Test(arguments: [(2, 2, "harbor.jpg", "Italy > Rome"), (3, 1, "beach.jpg", "Italy > Pisa")])
func iAmAskedAgainIfTheNumbersHaveChanged(
    keywordCount: Int, photoCount: Int, photo: String, added: String
) async throws {
    let (model, _) = try await makeModel()
    let deletion = try await model.askToDelete("Italy")
    #expect(deletion.size == .init(keywordCount: 2, photoCount: 1))
    model.keywordList.deletion = nil
    try model.select([photo])
    await model.addKeywords(added)
    let undo = model.undoMenu.undo
    model.deleteKeyword(deletion)
    await model.newestChange?.value
    let again = try #require(model.keywordList.deletion)
    #expect(again.size == .init(keywordCount: keywordCount, photoCount: photoCount))
    #expect(again.path == "Italy")
    #expect(try model.savedKeywords(of: [photo])[0].contains(added))
    #expect(model.undoMenu.undo == undo)
    #expect(model.keywordError == nil)

    model.keywordList.deletion = nil
    model.deleteKeyword(again)
    await model.newestChange?.value
    #expect(model.shownPaths == ["Family"] && model.keywordList.deletion == nil)
}

/// Whether the first question is open already or still waits for a change.
@MainActor
@Test(arguments: [true, false])
func aSecondQuestionDoesNotReplaceTheFirst(isOpen: Bool) async throws {
    let (model, _) = try await makeModel()
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    model.askToDeleteKeyword(try model.keywordID("Italy"))
    if isOpen {
        gate.open()
        await model.newestChange?.value
    }
    // The same one again asks nothing new.
    model.askToDeleteKeyword(try model.keywordID("Italy"))
    if isOpen {
        await model.newestChange?.value
        #expect(model.keywordError == nil)
    }
    model.askToDeleteKeyword(try model.keywordID("Family"))
    gate.open()
    await model.newestChange?.value
    #expect(model.keywordList.deletion?.path == "Italy")
    #expect(model.keywordError == .questionWasOpen(["Family"]))
}

@MainActor
@Test func aQuestionAboutManyPhotosDoesNotJoinTheOneAboutDeleting() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg"])
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(try #require(model.folderContents?.snapshot.itemIDs.first))
    await model.addKeywords("Boats")
    let boats = try model.keywordID("Boats")
    model.selectAllItems(activating: nil)
    _ = try await model.askToDelete("Boats")
    model.changeSelectedKeyword(.remove(boats))
    await model.newestChange?.value
    #expect(model.keywordsToConfirm == nil && model.keywordList.deletion != nil)
    #expect(model.keywordError == .notRemoved(["Boats"], .questionWasOpen(["Boats"])))
}

extension WindowTests {
    /// I answer in the dialog itself, which closes and opens again.
    @Test func theQuestionComesAgainInTheWindow() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        _ = try await model.askToDelete("Italy > Rome")
        await waitUntil { app.window.attachedSheet != nil }
        let first = try #require(app.window.attachedSheet)
        // As by an undo in the menu bar.
        model.changeSelectedKeyword(.add([.existing(try model.keywordID("Italy > Rome"))]))
        await model.newestChange?.value
        try app.answer("Delete Keyword", in: first)
        await waitUntil { app.window.attachedSheet !== first }
        await model.newestChange?.value
        try #require(model.keywordList.deletion?.size.photoCount == 2)
        await waitUntil { app.window.attachedSheet != nil }
        try app.answer("Delete Keyword", in: try #require(app.window.attachedSheet))
        await waitUntil { app.window.attachedSheet == nil }
        await model.newestChange?.value
        #expect(model.shownPaths == ["Family", "Italy"])
    }

    /// Return is meant for the question, and does nothing there.
    @Test func returnChangesNoPhotoWhileTheQuestionWaits() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList && model.keywordList.marks != nil }
        try await app.press(.down)
        let gate = AppTestGate()
        defer { gate.open() }
        model.afterEarlierChanges { _ in await gate.wait() }
        try app.pressAnywhere("\u{8}", .command)
        try await app.press(.returnKey)
        gate.open()
        await waitUntil { model.keywordList.deletion != nil }
        // It is still on its way into the window.
        app.window.firstResponder?.keyDown(with: try app.keyEvent(.returnKey))
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
        #expect(model.keywordList.deletion?.path == "Family")
        await waitUntil { app.window.attachedSheet != nil }

        // Afterwards the key works again.
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
        try await app.press(.returnKey)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Family"]])
    }

    /// The menu can still show what was highlighted before an arrow key, or nothing.
    @Test func commandDeleteIsAboutTheKeywordThatIsHighlightedNow() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        try await app.press(.down)
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Delete “Family”…")
        try #require(index >= 0)
        // Without waiting, or the menu would be up to date.
        _ = model.moveInKeywordList(forward: true)
        menu.performActionForItem(at: index)
        await model.newestChange?.value
        #expect(model.keywordList.deletion?.path == "Italy")
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }

        // Without the item, the key reaches the field.
        try await app.press(.delete, .command)
        await model.newestChange?.value
        #expect(model.keywordList.deletion?.path == "Italy")
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        try await app.press(.delete, .command)
        await model.newestChange?.value
        #expect(model.keywordList.text == "" && model.keywordList.deletion == nil)
    }

    @Test func nothingIsHighlightedIfIHaveLeftTheListBeforeAKeywordIsDeleted() async throws {
        let (model, probe) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        try await app.press(.down)
        let deletion = try await model.askToDelete("Family")
        model.keywordList.deletion = nil
        await waitUntil { app.window.attachedSheet == nil }
        let gate = AppTestGate()
        defer { gate.open() }
        let reads = probe.treeReads.count
        probe.blockNextTreeRead(with: gate)
        model.deleteKeyword(deletion)
        await waitUntil { probe.treeReads.count > reads }
        app.window.makeFirstResponder(try app.grid())
        gate.open()
        await model.newestChange?.value
        await app.settle()
        #expect(model.keywordList.highlighted == nil)
        #expect(model.spokenText?.text == "Deleted “Family”")
    }

    @Test func iDeleteAKeywordWithoutTheMouse() async throws {
        let (model, _) = try await makeModel(adding: "Italy > Pisa")
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try app.pressAnywhere("k", [.shift, .command])
        await waitUntil { app.isInKeywordList && model.keywordList.marks != nil }
        // Without a highlighted keyword, the key isn't the menu's.
        #expect(try app.keywordMenuTitles().contains("Delete Keyword…"))
        for _ in 1...3 { try await app.press(.down) }
        try #require(model.keywordList.highlightedRow?.path == "Italy > Pisa")
        #expect(try app.keywordMenuTitles().contains("Delete “Pisa”…"))
        try app.pressAnywhere("\u{8}", .command)
        await model.newestChange?.value
        let deletion = try #require(model.keywordList.deletion)
        #expect(deletion.path == "Italy > Pisa")
        await waitUntil { app.window.attachedSheet != nil }
        model.keywordList.deletion = nil
        model.deleteKeyword(deletion)
        await model.newestChange?.value
        await waitUntil { app.window.attachedSheet == nil }
        await app.settle()
        #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy", "Italy > Rome"])
        #expect(model.keywordList.highlightedRow?.path == "Italy > Rome")
        #expect(model.spokenText?.text == "Deleted “Pisa”. Italy > Rome, Added, 3 of 3")
        #expect(app.isInKeywordList)
    }

    @Test func theContextMenuDeletesAKeyword() async throws {
        let (model, _) = try await makeModel()
        let menu = NSHostingMenu(rootView: KeywordContextMenu(
            model: model, keywordID: try model.keywordID("Italy > Rome")))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Delete “Rome”…")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        await model.newestChange?.value
        #expect(model.keywordList.deletion?.path == "Italy > Rome")
    }
}

private extension HostedApp {
    /// Presses a button of a question.
    func answer(_ title: String, in sheet: NSWindow) throws {
        let button = try #require(views(NSButton.self, in: sheet.contentView).first { $0.title == title })
        button.performClick(nil)
    }

    func keywordMenuTitles() throws -> [String] {
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        return menu.items.map(\.title)
    }
}
#endif

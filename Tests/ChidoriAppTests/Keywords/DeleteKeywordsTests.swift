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
    func askToDelete(_ path: String) async throws -> KeywordDeletion {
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
    #expect(model.keywordAnnouncement?.text == "Deleted “Italy” with 1 keyword inside it")
    #expect(model.undoMenu.undo == "Delete Keyword")

    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.shownPaths == ["Family", "Italy", "Italy > Rome"])
    #expect(try model.savedKeywords(of: ["beach.jpg", "harbor.jpg"]) == [["Family", "Italy > Rome"], ["Italy > Rome"]])
    #expect(model.recentKeywords.map(\.path) == ["Italy > Rome"])
    #expect(model.undoReport?.text == "Undid “Delete Keyword” for 2 photos and videos.")
    #expect(model.undoReport?.isProblem == false)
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
    #expect(model.folderContents?.items.count == 3, "the filter has answered")
    model.clearFilter()
    await model.waitForFilter()
    #expect(model.folderContents?.snapshot.itemIDs == all)

    await model.takeBack(.undo).value
    #expect(!model.isFiltering)
    // Redo deletes it again.
    await model.filter(keywords: [rome])
    await model.takeBack(.redo).value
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
        isShown: true, isProblem: true))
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
        edit: .add([.existing(1)]), names: ["Family"], photos: model.photosToKeyword, text: .init())
    model.askToDeleteKeyword(try model.keywordID("Italy > Rome"))
    await model.newestChange?.value
    #expect(model.keywordList.deletion == nil && model.keywordsToConfirm != nil)
    #expect(model.keywordError == .questionWasOpen(["Rome"]))
}

extension WindowTests {
    @Test func iDeleteAKeywordWithoutTheMouse() async throws {
        let (model, _) = try await makeModel(adding: "Italy > Pisa")
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try app.pressAnywhere("k", [.shift, .command])
        await waitUntil { app.isInKeywordList }
        // Without a highlighted keyword, the key isn't the menu's.
        #expect(try !app.keywordMenuTitles().contains { $0.hasPrefix("Delete") })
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
        #expect(app.isInKeywordList)
    }

    @Test func theContextMenuDeletesAKeyword() async throws {
        let (model, _) = try await makeModel()
        let menu = NSHostingMenu(rootView: KeywordRowMenuItems(
            model: model, keywordID: try model.keywordID("Italy > Rome")))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Delete Keyword…")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        await model.newestChange?.value
        #expect(model.keywordList.deletion?.path == "Italy > Rome")
    }
}

private extension HostedApp {
    func keywordMenuTitles() throws -> [String] {
        let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
        menu.update()
        return menu.items.map(\.title)
    }
}
#endif

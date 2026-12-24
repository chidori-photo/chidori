// Scenarios: features/labeling/edit-keywords.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func makeModel(adding typed: String = "") async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    if !typed.isEmpty {
        try model.createKeywords(typed)
    }
    model.expandsKeywordList = true
    await model.readKeywordTree()
    model.keywordList.setOpen(true, try model.keywordID("Italy"))
    return model
}

@MainActor
private extension AppModel {
    func rename(_ path: String, to name: String) async throws {
        startRenamingKeyword(try keywordID(path))
        try #require(keywordList.renamedID != nil)
        keywordList.newName = name
        renameKeyword()
        await newestChange?.value
    }

    var allPaths: [String] {
        get throws {
            let tree = try #require(environment).photoKeywords.all()
            return tree.keywords.map { tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") }.sorted()
        }
    }
}

@MainActor
@Test func aNewNameIsShownEverywhere() async throws {
    let model = try await makeModel()
    let rome = try model.keywordID("Italy > Rome")
    try model.select(["harbor.jpg"])
    model.changeSelectedKeyword(.add([.existing(rome)]))
    await model.newestChange?.value
    // Their numbers wait for another selection.
    try model.select(["harbor.jpg"])
    model.startChoosingKeyword()
    await model.addKeywords("Rome")
    model.filterByKeyword(rome)
    await model.waitForFilter()
    let photos = model.folderContents?.snapshot.itemIDs

    try await model.rename("Italy > Rome", to: " Roma ")
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Roma"])
    #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy", "Italy > Roma"])
    #expect(model.keywordList.renamedID == nil && model.keywordList.renameProblem == nil)
    #expect(model.keywordAnnouncement?.text == "Renamed “Rome” to “Roma”")
    #expect(model.recentKeywords.map(\.path) == ["Italy > Roma"])
    #expect(model.chosenKeyword?.path == "Italy > Roma")
    #expect(FilterText.summary(model.namedFilter, in: model.filtering.keywords) == "Italy > Roma")
    #expect(model.folderContents?.snapshot.itemIDs == photos)
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(model.shownKeywords?.entries?.map(\.path) == ["Italy > Roma"])
}

@MainActor
@Test(arguments: [
    ("ROME", "Another keyword in “Italy” has this name."), ("Rome, Pisa", "A keyword can't contain “,”."),
    ("Rome > Pisa", "A keyword can't contain “>”."), ("  ", "A keyword needs a name."),
])
func aRefusedNameStaysInTheField(name: String, reason: String) async throws {
    let model = try await makeModel(adding: "Italy > Pisa")
    try await model.rename("Italy > Pisa", to: name)
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Pisa", "Italy > Rome"])
    #expect(model.keywordList.renamedID == (try model.keywordID("Italy > Pisa")))
    #expect(model.keywordList.newName == name)
    #expect(model.keywordList.renameProblem == reason)
    #expect(model.keywordAnnouncement?.text == reason)
    #expect(model.keywordError == nil, "it is said once")
    model.keywordList.newName += "x"
    #expect(model.keywordList.renameProblem == nil)
}

@MainActor
@Test func atTheTopANameIsTakenThere() async throws {
    let model = try await makeModel()
    try await model.rename("Italy", to: "family")
    #expect(model.keywordList.renameProblem == "Another keyword at the top has this name.")
}

@MainActor
@Test func aKeywordThatIsGoneCannotBeRenamed() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Boats")
    await model.readKeywordTree()
    model.startRenamingKeyword(try model.keywordID("Boats"))
    model.keywordList.newName = "Ships"
    model.takeBack(.undo)
    model.renameKeyword()
    await model.newestChange?.value
    #expect(model.keywordError == .keywordNotFound)
    #expect(model.keywordList.renamedID == nil)
}

@MainActor
@Test func aNewNameCanBeUndone() async throws {
    let model = try await makeModel()
    try await model.rename("Italy > Rome", to: "Roma")
    #expect(model.undoMenu.undo == "Rename Keyword")
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.keywordList.rows.map(\.path) == ["Family", "Italy", "Italy > Rome"])
    #expect(model.undoReport?.text == "Undid “Rename Keyword”.")
    #expect(model.undoReport?.isProblem == false)
    await model.takeBack(.redo).value
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Roma"])

    try model.createKeywords("Italy > Rome")
    await model.takeBack(.undo).value
    #expect(try model.allPaths == ["Family", "Italy", "Italy > Roma", "Italy > Rome"])
    #expect(model.undoReport == UndoReport(
        text: "Couldn't undo “Rename Keyword”, because another keyword is called “Rome” by now.",
        isShown: true, isProblem: true))
}

extension HostedApp {
    var keywordNameField: NSTextField? { keywordFieldNamed("New Name of the Keyword") }

    var isInKeywordName: Bool {
        keywordNameField?.currentEditor().map { $0 === window.firstResponder } ?? false
    }
}

extension WindowTests {
    @Test func iRenameAKeywordWithoutTheMouse() async throws {
        let model = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("k", [.shift, .command])
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordList }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        try await app.press(.down)
        try await app.press(.down)
        try app.pressAnywhere("k", [.shift, .command])
        try #require(model.keywordList.renamedID != nil)
        await waitUntil { app.isInKeywordName }
        #expect(app.keywordNameField?.stringValue == "Rome")
        try await app.press(.escape)
        #expect(model.keywordList.renamedID == nil)
        #expect(app.isInKeywordList && model.keywordList.highlightedRow?.path == "Italy > Rome")

        try app.pressAnywhere("k", [.shift, .command])
        await waitUntil { app.isInKeywordName }
        // The old name is selected, so the first letter replaces it.
        for letter in "Italy,\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        await waitUntil { (try? app.panelTexts().contains("A keyword can't contain “,”.")) == true }
        // The text and the reason stay while I look at a photo.
        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        #expect(app.keywordNameField?.stringValue == "Italy,")
        #expect(try app.panelTexts().contains("A keyword can't contain “,”."))
        app.window.makeFirstResponder(try #require(app.keywordNameField))
        for letter in "Romania\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        #expect(try model.allPaths == ["Family", "Italy", "Italy > Romania"])
        await waitUntil { app.isInKeywordList }
        #expect(model.keywordList.highlightedRow?.path == "Italy > Romania")
        #expect(app.keywordNameField == nil)
    }

    @Test func theContextMenuRenamesAKeyword() async throws {
        let model = try await makeModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("beach.jpg")
        await waitUntil { model.shownKeywords != nil }
        app.window.makeFirstResponder(try app.grid())
        let menu = NSHostingMenu(rootView: KeywordRowMenuItems(
            model: model, keywordID: try model.keywordID("Italy > Rome")))
        menu.update()
        let index = menu.indexOfItem(withTitle: "Rename Keyword…")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        try #require(model.keywordList.renamedID != nil)
        await waitUntil { app.isInKeywordName }
        for letter in "Roma\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        #expect(try model.allPaths.contains("Italy > Roma"))
        #expect(app.window.firstResponder === (try app.grid()), "where it was before")
        await waitUntil { model.shownKeywords?.entries?.map(\.path) == ["Family", "Italy > Roma"] }
    }
}
#endif

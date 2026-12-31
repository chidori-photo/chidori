// Scenarios: features/labeling/undo.feature and keywording-panel.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension AppModel {
    /// What the panel shows, once it has read the newest state.
    func panel() async -> [String]? {
        await readKeywords(of: itemsForKeywords)
        return shownKeywords?.entries?.map(\.path)
    }
}

extension WindowTests {
    @Test func undoTakesAKeywordAwayAgainAndThePanelShowsIt() async throws {
        let (model, _) = try makeKeywordModel()
        try model.select(["beach.jpg", "sunset.jpg"])
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await model.addKeywords("Rome, Boats")
        await waitUntil { model.shownKeywords?.entries?.map(\.count) == [2, 2, 2] }
        await model.takeBack(.undo).value
        // Beach had Rome before, so it keeps it.
        try #require(try model.savedKeywords(of: ["beach.jpg", "sunset.jpg"]) == [["Family", "Italy > Rome"], ["Family"]])
        await waitUntil { model.shownKeywords?.entries?.map(\.count) == [2, 1] }
        #expect(try app.panelTexts().contains("Boats") == false)
        await model.takeBack(.redo).value
        await waitUntil { model.shownKeywords?.entries?.map(\.count) == [2, 2, 2] }
        #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Boats", "Family", "Italy > Rome"]])
    }

    @Test func undoIsAboutTheTypedKeywordOnlyAfterEscape() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        func chooseUndo() async {
            app.window.perform(NSSelectorFromString("undo:"), with: nil)
            await model.newestChange?.value
            await app.settle()
        }
        /// Nil if the window disables Undo.
        func undoTitle() throws -> String? {
            let item = NSMenuItem(title: "", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
            let validation = try #require(app.window as AnyObject as? any NSMenuItemValidation)
            return validation.validateMenuItem(item) ? item.title : nil
        }
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordField }
        (app.window.firstResponder as? NSText)?.insertText("Boats")
        try await app.press(.returnKey)
        await model.newestChange?.value
        await app.settle()
        try #require(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats"]])
        try #require(app.isInKeywordField)
        #expect(try undoTitle() != "Undo Add Keyword")
        await chooseUndo()
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats"]])
        try await app.press(.escape)
        try #require(app.window.firstResponder === (try app.grid()))
        #expect(try undoTitle() == "Undo Add Keyword")
        await chooseUndo()
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    }
}

@MainActor
@Test func undoReachesPhotosThatINeverScrolledTo() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = Set(try #require(model.folderContents?.snapshot.itemIDs))
    model.selectAllItems(activating: nil)
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    // While it is being added, that is the change I mean.
    await model.takeBack(.undo).value
    #expect(try folder.environment.photoKeywords.counts(ofSelection: ids).onAll.isEmpty)
    #expect(await model.panel() == [])
    await model.takeBack(.redo).value
    #expect(try folder.environment.photoKeywords.counts(ofSelection: ids).onAll.values.map { $0 } == [12])
    #expect(await model.panel() == ["Boats"])
}

/// Also with the panel, which shows the keywords but not that I changed nothing.
@MainActor
@Test(arguments: [false, true], [false, true])
func aKeywordThatChangedNothingSaysSoAndLeavesNothingToUndo(adds: Bool, showsPanel: Bool) async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    model.showsRightPanel = showsPanel
    model.visibleItemIDsByView[UUID()] = { [weak model] in model?.folderContents?.snapshot.itemIDs ?? [] }
    let rome = try model.keywordID("Italy > Rome")
    let photos = ["harbor.jpg", "sunset.jpg"]
    func change() { model.changeSelectedKeyword(adds ? .add([.existing(rome)]) : .remove(rome)) }
    try model.select(photos)
    if adds {
        change()
        await model.newestChange?.value
    }
    try model.select(["forest.jpg"])
    await model.addKeywords("Boats")

    try model.select(photos)
    change()
    // Nothing could tell me yet that it changes nothing.
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Boats", "Family"]])
    #expect(model.undoReport?.text == "Nothing was undone, because the change before didn't change anything.")

    change()
    await model.newestChange?.value
    let why = adds ? "all of them already have “Rome”" : "none of them has “Rome”"
    #expect(model.undoReport == UndoReport(text: "Nothing changed, because \(why).", isShown: true, kind: .note))
    #expect(model.spokenText?.text == "Note: Nothing changed, because \(why)")
    #expect(model.keywordNotice == nil)
    #expect(model.undoMenu.undo == "Add Keyword")
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family"]])
    #expect(try model.savedKeywords(of: photos) == (adds ? [["Italy > Rome"], ["Family", "Italy > Rome"]] : [[], ["Family"]]))
    #expect(model.undoReport == UndoReport(
        text: "Undid “Add Keyword” for 1 photo or video.", isShown: true, kind: .done))
}

/// ⌘Z was meant for what I did last, so "Boats" stays.
@MainActor
@Test(arguments: ["is refused", "is asked about", "has a name in several places"])
func undoRightAfterAKeywordThatIsNotAddedLeavesTheOneBefore(case: String) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[1])
    let isAmbiguous = `case`.contains("several")
    if isAmbiguous { await model.addKeywords("Italy > Sea, France > Sea") }
    let before = try model.savedKeywords(ofItem: ids[1])
    await model.addKeywords("Boats")
    if isAmbiguous {
        model.selectItem(ids[0])
    } else if `case` == "is refused" {
        model.selectItem(ids[0])
        folder.fileSystem.setListing(
            names.map { LargeFolder.file($0, modifiedAt: $0 == names[0] ? 9_000 : 1_000) }, at: LargeFolder.photosPath)
        _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    } else {
        model.selectAllItems(activating: nil)
    }
    if `case` == "is asked about" {
        // Only taking one away from many photos is.
        model.changeSelectedKeyword(.remove(try model.keywordID("Boats")))
    } else {
        model.keywordEntry.text = "Sea"
        model.takeKeywordText()
    }
    await model.takeBack(.undo).value
    #expect((model.keywordsToConfirm != nil) == (`case` == "is asked about"))
    #expect(model.undoReport?.kind == .problem)
    #expect((model.keywordQuestions != nil) == isAmbiguous)
    #expect(try model.savedKeywords(ofItem: ids[1]).contains("Boats"))
    // Now there is nothing in between.
    model.keywordsToConfirm = nil
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(ofItem: ids[1]) == before)
}
#endif

// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func makeModel(choosing typed: String? = nil) async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    if let typed { await model.choose(typed) }
    return model
}

@MainActor
private extension AppModel {
    func choose(_ typed: String) async {
        startChoosingKeyword()
        await addKeywords(typed)
    }

    func toggle() async {
        toggleChosenKeyword()
        await newestChange?.value
    }
}

@MainActor
@Test func theChosenKeywordIsAddedAndRemovedInTurn() async throws {
    let model = try await makeModel(choosing: "rome")
    #expect(model.chosenKeyword?.path == "Italy > Rome")
    #expect(model.keywordAnnouncement?.text == "Shift-K adds or removes Italy > Rome")
    // Beach has it, sunset doesn't. So both get it first.
    let photos = ["beach.jpg", "sunset.jpg"]
    try model.select(photos)
    await model.toggle()
    #expect(try model.savedKeywords(of: photos) == Array(repeating: ["Family", "Italy > Rome"], count: 2))
    await model.toggle()
    #expect(try model.savedKeywords(of: photos) == Array(repeating: ["Family"], count: 2))
    // Pressed twice before the first one is done.
    model.toggleChosenKeyword()
    await model.toggle()
    #expect(try model.savedKeywords(of: photos) == Array(repeating: ["Family"], count: 2))
}

@MainActor
@Test func choosingChangesNoPhoto() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    model.keywordEntry.text = "Boa"
    await model.choose("Boats")
    #expect(model.chosenKeyword?.isNew == true)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    #expect(try model.environment?.photoKeywords.all().suggestions(for: "Boats").isEmpty == true)
    #expect(!model.keywordEntry.isChoosing)
    #expect(model.keywordEntry.text == "Boa", "what I typed before is still there")
    #expect(model.keywordSuggestions == nil)

    await model.toggle()
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats"]])
    #expect(model.chosenKeyword?.isNew == false)
    await model.toggle()
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
}

/// Undoing what created it takes the keyword away, but not my choice.
@MainActor
@Test func theChosenKeywordIsStillChosenAfterAnUndo() async throws {
    let model = try await makeModel(choosing: "Boats")
    try model.select(["harbor.jpg"])
    await model.toggle()
    // Both keys quickly, so nothing has read the keywords again.
    model.takeBack(.undo)
    await model.toggle()
    #expect(model.keywordError == nil)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats"]])
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(model.chosenKeyword?.path == "Boats" && model.chosenKeyword?.isNew == true)
    // If it exists again, it is that one.
    await model.addKeywords("Boats")
    await model.readKeywordTree()
    #expect(model.chosenKeyword?.isNew == false)
    await model.toggle()
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
}

/// One that existed when I chose it isn't created again.
@MainActor
@Test func aChosenKeywordThatIsGoneIsNotChosenAnymore() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Boats")
    await model.choose("Boats")
    try #require(model.chosenKeyword?.isNew == false)
    model.takeBack(.undo)
    await model.toggle()
    #expect(model.keywordError == .noChosenKeyword)
    #expect(model.chosenKeyword == nil)
    #expect(try model.environment?.photoKeywords.all().suggestions(for: "Boats").isEmpty == true)
    #expect(model.failedChangeCount == 1, "a ⌘Z right after it would undo nothing")
}

/// ⌘Z was meant for ⇧K, so "Boats" stays.
@MainActor
@Test func undoRightAfterAKeyThatFailsUndoesNothing() async throws {
    let (model, probe) = try makeKeywordModel()
    await model.choose("Rome")
    try model.select(["harbor.jpg"])
    await model.addKeywords("Boats")
    probe.setFails(true)
    model.toggleChosenKeyword()
    await model.takeBack(.undo).value
    #expect(model.keywordError == .failed)
    #expect(model.undoReport?.isProblem == true)
    probe.setFails(false)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats"]])
}

@MainActor
@Test func withThePanelHiddenAMessageSaysWhatTheKeyDid() async throws {
    let model = try await makeModel(choosing: "Rome")
    model.showsRightPanel = false
    try model.select(["harbor.jpg", "sunset.jpg"])
    await model.toggle()
    #expect(model.keywordNotice == "Added “Rome” to 2 photos and videos.")
    await model.toggle()
    #expect(model.keywordNotice == "Removed “Rome” from 2 photos and videos.")
}

/// The field is needed for something else, but nothing I did there is lost or mixed up.
@MainActor
@Test func choosingLeavesWhatIWasAdding() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Food, France > Food")
    try model.select(["forest.jpg"])
    await model.addKeywords("Food")
    try #require(model.keywordQuestions != nil)
    model.startChoosingKeyword()
    #expect(model.keywordQuestions == nil)
    #expect(model.keywordError == .notAdded(["Food"], .notPicked(["Food"])))
    model.goToKeywordField()
    #expect(model.keywordEntry.text == "Food")

    // A new Rome at the top is still the new one, and leaves the field once it is added.
    model.keywordEntry.text = "Rome"
    let new = try #require(model.keywordSuggestions?.options.last)
    model.addKeywordText(taking: new)
    model.startChoosingKeyword()
    model.keywordEntry.text = "Romance"
    model.goToKeywordField()
    model.takeKeywordText()
    model.startChoosingKeyword()
    model.keywordEntry.text = "Romance"
    await model.newestChange?.value
    #expect(model.keywordEntry.text == "Romance")
    model.goToKeywordField()
    #expect(model.keywordEntry.text == "")
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Rome"]])
}

@MainActor
@Test func cancelingWhileTheTextIsLookedUpChoosesNothing() async throws {
    let model = try await makeModel()
    model.startChoosingKeyword()
    model.keywordEntry.text = "Rome"
    model.takeKeywordText()
    model.goToKeywordField()
    await model.newestChange?.value
    #expect(model.chosenKeyword == nil)
}

/// The field has no room for the text until I have chosen.
@MainActor
@Test func aRefusedTextComesBackAfterChoosing() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"])
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(try #require(model.folderContents?.snapshot.itemIDs.first))
    folder.fileSystem.setListing(
        [LargeFolder.file("a.jpg", modifiedAt: 9_000), LargeFolder.file("b.jpg")], at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    model.startChoosingKeyword()
    await model.newestChange?.value
    #expect(model.keywordError == .notAdded(["Boats"], .itemMoved))
    #expect(model.keywordEntry.isChoosing && model.keywordEntry.text == "")
    model.goToKeywordField()
    #expect(model.keywordEntry.text == "Boats")
}

@MainActor
@Test func onlyOneKeywordCanBeChosen() async throws {
    let model = try await makeModel(choosing: "Rome, Family")
    #expect(model.chosenKeyword == nil)
    #expect(model.keywordEntry.problem == "Choose a single keyword.")
    #expect(model.keywordEntry.isChoosing && model.keywordEntry.text == "Rome, Family")
}

@MainActor
@Test func anAmbiguousNameIsPickedWhenChoosingToo() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Food, France > Food")
    model.selectItem(nil)
    await model.choose("Food")
    let question = try #require(model.keywordQuestions?.current)
    model.pickKeyword(question.options[1], for: question.id)
    #expect(model.chosenKeyword?.path == "France > Food")
}

/// The field looks as when it adds keywords, but no photo changes there.
@MainActor
@Test func theKeywordsOfTheSelectionCanBeChosenButNotRemoved() async throws {
    let model = try await makeModel()
    try model.select(["beach.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.startChoosingKeyword()
    _ = model.moveInKeywordOptions(forward: true)
    #expect(!model.removeHighlightedKeyword())
    model.takeKeywordText()
    #expect(model.chosenKeyword?.path == "Family")
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["beach.jpg"]) == [["Family", "Italy > Rome"]])
}

@MainActor
@Test func withoutAChosenKeywordTheKeySaysHowToChooseOne() async throws {
    let model = try await makeModel()
    try model.select(["harbor.jpg"])
    await model.toggle()
    #expect(model.keywordError == .noChosenKeyword)
    #expect(model.keywordAnnouncement?.text
        == "No keyword is chosen for Shift-K. Choose one with Option-Shift-Command-K.")
    await model.choose("Family")
    #expect(model.keywordError == nil)
}

@MainActor
@Test func theChosenKeywordIsStillThereWhenIOpenChidoriAgain() async throws {
    let name = "ChosenKeywordTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let environment = try makeKeywordModel().0.environment
    func open() async -> AppModel {
        let model = AppModel(loupeDefaults: defaults)
        model.environment = environment
        await model.readKeywordTree()
        return model
    }
    let first = await open()
    #expect(first.chosenKeyword == nil)
    await first.choose("Rome")
    #expect(await open().chosenKeyword?.path == "Italy > Rome")
    // One that never existed can't be found again.
    await first.choose("Boats")
    #expect(await open().chosenKeyword == nil)
}

extension WindowTests {
    @Test func iChooseAKeywordAndUseItWithTheKeyboard() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try await app.select("harbor.jpg")
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("k", [.option, .shift, .command])
        try #require(model.keywordEntry.isChoosing)
        await waitUntil { app.keywordFieldNamed("Keyword for Shift-K")?.currentEditor() != nil }
        for letter in "rom" { try app.pressAnywhere(String(letter)) }
        // While I type, it is a letter.
        try app.pressAnywhere("K", .shift)
        #expect(model.keywordEntry.text == "romK")
        try await app.press(.delete)
        try await app.press(.down)
        try await app.press(.returnKey)
        await waitUntil { model.chosenKeyword != nil }
        #expect(app.window.firstResponder === (try app.grid()))

        try app.pressAnywhere("K", .shift)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
        // Holding it down doesn't take it away again.
        try app.pressAnywhere("K", .shift, isRepeat: true)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
        await waitUntil { (try? app.panelTexts().contains("Add or Remove Italy > Rome")) == true }
        try app.pressPanelButton("Add or Remove Italy > Rome")
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])

        // Escape, and going to the field for adding, leave it as it is.
        try app.pressPanelButton("Choose Keyword for Shift-K")
        await waitUntil { app.keywordFieldNamed("Keyword for Shift-K")?.currentEditor() != nil }
        try await app.press(.escape)
        #expect(!model.keywordEntry.isChoosing)
        #expect(app.window.firstResponder === (try app.grid()))
        model.startChoosingKeyword()
        await app.settle()
        try app.pressAnywhere("k", .command)
        await waitUntil { app.isInKeywordField }
        #expect(!model.keywordEntry.isChoosing)
        #expect(model.chosenKeyword?.path == "Italy > Rome")
    }
}
#endif

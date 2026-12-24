// Scenarios: "A path whose name exists elsewhere already" in features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Rome in Italy is on beach.jpg, and harbor.jpg without keywords is selected.
@MainActor
private func makeModel(adding typed: String = "") async throws -> (AppModel, KeywordCatalogProbe) {
    let (model, probe) = try makeKeywordModel()
    if !typed.isEmpty { try model.createKeywords(typed) }
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    return (model, probe)
}

@MainActor
private extension AppModel {
    /// The answers that the current question has, as VoiceOver reads them.
    var answers: [String] { keywordQuestions?.current?.options.map(KeywordText.spoken) ?? [] }

    /// Answers the current question.
    func answer(_ index: Int) async throws {
        let question = try #require(keywordQuestions?.current)
        try #require(question.options.indices.contains(index))
        pickKeyword(question.options[index], for: question.id)
        await newestChange?.value
    }

    /// Like `answer`, with the arrow keys and Return.
    func answerWithKeys(_ index: Int) async throws {
        for _ in 0...index { try #require(moveInKeywordOptions(forward: true)) }
        takeKeywordText()
        await newestChange?.value
    }

    var paths: [String] {
        get throws {
            let tree = try #require(environment).photoKeywords.all()
            return tree.keywords.map { tree.path(of: $0.id).map(\.name.text).joined(separator: " > ") }.sorted()
        }
    }

    /// Changes the catalog without the window.
    func change<Result>(_ body: (PhotoKeywords) throws -> Result) throws -> Result {
        try body(#require(environment).photoKeywords)
    }
}

private let photos = ["harbor.jpg", "beach.jpg"]

@MainActor
@Test func iMoveAKeywordThatExistsElsewhere() async throws {
    let (model, _) = try await makeModel(adding: "Italy > Rome > Forum")
    let (rome, before) = (try model.keywordID("Italy > Rome"), try model.paths)
    await model.addKeywords("Travel > rome")
    #expect(model.keywordQuestions?.current?.text
        == "“Rome” already exists in “Italy”. Move it, or create a second one?")
    #expect(model.spokenText?.text == model.keywordQuestions?.current?.text)
    // Forum is on a missing photo, which counts too.
    #expect(model.answers == [
        "Move Italy > Rome into the new keyword Travel. With 1 keyword inside it and 2 photos and videos",
        "Create a second one: Travel > rome",
    ])
    #expect(model.keywordEntry.text == "Travel > rome")
    // Nothing is chosen yet, so another Return does nothing.
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.paths == before)
    #expect(model.undoMenu.undo == nil)

    try await model.answerWithKeys(0)
    #expect(try model.paths == ["Family", "Italy", "Travel", "Travel > Rome", "Travel > Rome > Forum"])
    #expect(try model.keywordID("Travel > Rome") == rome)
    #expect(try model.savedKeywords(of: photos) == [["Travel > Rome"], ["Family", "Travel > Rome"]])
    #expect(model.spokenText?.text == "Moved “Rome” into “Travel”. Added “Rome” to 1 photo or video")
    #expect(model.keywordEntry.text.isEmpty && model.keywordQuestions == nil)

    #expect(model.undoMenu.undo == "Move Keyword")
    await model.takeBack(.undo).value
    #expect(try model.paths == before)
    #expect(try model.savedKeywords(of: photos) == [[], ["Family", "Italy > Rome"]])
    #expect(model.undoReport?.text == "Undid “Move Keyword” for 1 photo or video.")
    #expect(model.undoMenu.redo == "Move Keyword")
    await model.takeBack(.redo).value
    #expect(try model.savedKeywords(of: photos) == [["Travel > Rome"], ["Family", "Travel > Rome"]])
}

@MainActor
@Test func iCreateASecondKeywordInstead() async throws {
    let (model, _) = try await makeModel()
    await model.addKeywords("Travel > Rome")
    try await model.answer(1)
    #expect(try model.savedKeywords(of: photos) == [["Travel > Rome"], ["Family", "Italy > Rome"]])
    #expect(model.undoMenu.undo == "Add Keyword")
    // From now on it is there, so nothing is asked.
    try model.select(["forest.jpg"])
    await model.addKeywords("travel > rome")
    #expect(model.keywordQuestions == nil)
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Travel > Rome"]])
}

@MainActor
@Test func eachKeywordWithTheNameCanBeMoved() async throws {
    let (model, _) = try await makeModel(adding: "Rome")
    await model.addKeywords("Italy > Lazio > Rome")
    #expect(model.keywordQuestions?.current?.text
        == "“Rome” already exists in several places. Move one of them, or create another one?")
    #expect(model.answers == [
        "Move Italy > Rome into the new keyword Italy > Lazio. With 1 photo or video",
        "Move Rome into the new keyword Italy > Lazio. With 1 photo or video",
        "Create another one: Italy > Lazio > Rome",
    ])
    try await model.answer(1)
    #expect(try model.paths == ["Family", "Italy", "Italy > Lazio", "Italy > Lazio > Rome", "Italy > Rome"])
    #expect(try model.savedKeywords(of: ["harbor.jpg", "beach.jpg", "missing.jpg"])
        == [["Italy > Lazio > Rome"], ["Family", "Italy > Rome"], ["Italy > Lazio > Rome"]])
}

@MainActor
@Test func aPlaceInsideTheKeywordIsNotOffered() async throws {
    let (model, _) = try await makeModel()
    await model.addKeywords("Rome > Italy")
    #expect(model.keywordQuestions?.current?.text == """
        “Italy” already exists at the top. It can't be moved there, because that is inside it. Create a second one?
        """)
    #expect(model.answers == ["Create a second one: Italy > Rome > Italy"])
}

@MainActor
@Test func aKeywordIsMovedOnlyOnce() async throws {
    let (model, _) = try await makeModel()
    await model.addKeywords("Travel > Rome, Family > Rome")
    try await model.answer(0)
    #expect(model.keywordQuestions?.current?.text
        == "“Rome” already exists in “Italy”. The same text already moves it. Create a second one?")
    #expect(model.answers == ["Create a second one: Family > Rome"])
    try await model.answer(0)
    #expect(try model.savedKeywords(of: photos)
        == [["Family > Rome", "Travel > Rome"], ["Family", "Travel > Rome"]])
}

/// Family is asked about at once, and the last part when it is clear which Rome is meant.
@MainActor
@Test func allPartsOfATextAreAnsweredBeforeAnythingChanges() async throws {
    let (model, _) = try await makeModel()
    let before = try model.paths
    await model.addKeywords("Travel > Rome, Travel > Family, Boats, Rome")
    #expect(model.keywordQuestions?.names == ["Travel > Rome", "Travel > Family"])
    // With the mouse, the second one can be answered first.
    let second = try #require(model.keywordQuestions?.questions.last)
    model.pickKeyword(second.options[0], for: second.id)
    #expect(model.keywordQuestions?.current?.typed == "Travel > Rome")
    #expect(try model.paths == before)
    try await model.answer(1)
    #expect(model.keywordQuestions?.current?.text == "“Rome” exists in several places. Pick one.")
    #expect(model.spokenText?.text == model.keywordQuestions?.current?.text)
    #expect(try model.paths == before)
    try await model.answer(0)
    #expect(try model.savedKeywords(of: photos)
        == [["Boats", "Italy > Rome", "Travel > Family", "Travel > Rome"], ["Italy > Rome", "Travel > Family"]])
    await model.takeBack(.undo).value
    #expect(try model.paths == before)
}

@MainActor
@Test func aKeywordWithoutPhotosCanBeMoved() async throws {
    let (model, _) = try await makeModel(adding: "Boats > Ferry")
    await model.addKeywords("Travel > Boats")
    #expect(model.answers.first
        == "Move Boats into the new keyword Travel. With 1 keyword inside it and 1 photo or video")
    try model.change { _ = try $0.delete(model.keywordID("Boats > Ferry")) }
    try await model.answer(0)
    #expect(model.answers.first == "Move Boats into the new keyword Travel. With no photos or videos")
}

// MARK: - Something else changes meanwhile

@MainActor
@Test(arguments: ["more photos", "another place", "another name", "the new place exists", "a third one", "chosen second"])
func ifTheKeywordsChangeIAmAskedAgain(case: String) async throws {
    let (model, _) = try await makeModel()
    await model.addKeywords("Travel > Rome")
    let (rome, asked) = (try model.keywordID("Italy > Rome"), model.keywordQuestions?.current)
    let shown = try #require(model.folderContents).items
    let item = try #require(shown.first { $0.displayName == "sunset.jpg" })
    try model.change { keywords in
        switch `case` {
        case "more photos": _ = try keywords.add([.existing(rome)], to: [item])
        case "another name": _ = try keywords.rename(model.keywordID("Italy"), to: "Italia")
        case "the new place exists": try model.createKeywords("Travel")
        case "a third one": try model.createKeywords("Rome")
        default:
            let name = KeywordPath(try KeywordName("Places"))
            _ = try keywords.add([.existing(rome)], moving: [KeywordMove(rome, into: .new(name, inside: nil))], to: [item])
        }
    }
    let before = try model.paths
    try await model.answer(`case` == "chosen second" ? 1 : 0)
    #expect(try model.paths == before)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    #expect(model.keywordQuestions?.current != nil && model.keywordQuestions?.current != asked)
    #expect(model.keywordEntry.text == "Travel > Rome")
    #expect(model.keywordEntry.problem == KeywordText.askedAgain)
    #expect(model.spokenText?.text.hasPrefix("The keywords have changed. Answer again. “Rome” already exists") == true)
    // ⌘Z right after it would mean this answer.
    #expect(model.failedChangeCount > 0)
    try await model.answer(0)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Travel > Rome"]])
    #expect(model.keywordEntry.problem == nil)
    // Known at once, also if no keyword is new and the panel is hidden.
    let given = try model.keywordID("Travel > Rome")
    #expect(model.keywordTree?.path(of: given).map(\.name.text) == ["Travel", "Rome"])
}

/// There is no Rome to move anymore. A new one isn't what I answered.
@MainActor
@Test func ifThereIsNothingLeftToAskNothingIsAdded() async throws {
    let (model, _) = try await makeModel()
    await model.addKeywords("Travel > Rome")
    try model.change { _ = try $0.delete(model.keywordID("Italy > Rome")) }
    try await model.answer(0)
    #expect(try model.paths == ["Family", "Italy"])
    #expect(model.keywordQuestions == nil)
    #expect(model.keywordEntry.text == "Travel > Rome")
    #expect(model.keywordError == .notAdded(["Travel > Rome"], .keywordsChanged))
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Travel > Rome"]])
}

/// The question before many photos stays open for long. Something can bring back a Rome that
/// the text would then make a second one of.
@MainActor
@Test func aSecondOneIsNeverCreatedWithoutAsking() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectAllItems(activating: nil)
    await model.addKeywords("Travel > Rome")
    let question = try #require(model.keywordsToConfirm)
    model.keywordsToConfirm = nil
    let item = try #require(try folder.environment.catalogStore.mediaItems(ids: [ids[0]]).first)
    try model.change { _ = try $0.add([.new(KeywordPath(KeywordName("Rome")), inside: nil)], to: [item]) }
    model.confirmKeywords(question)
    await model.newestChange?.value
    #expect(try model.paths == ["Rome"])
    #expect(model.answers.count == 2)

    // The dialog says what else happens.
    try await model.answer(0)
    #expect(model.keywordsToConfirm?.title == "Add “Rome” to 4 photos and videos?")
    #expect(model.keywordsToConfirm?.message
        == "This also moves “Rome” into “Travel”. They keep the keywords they have now.")
    #expect(try model.paths == ["Rome"])
    let again = try #require(model.keywordsToConfirm)
    model.keywordsToConfirm = nil
    model.confirmKeywords(again)
    await model.newestChange?.value
    #expect(try model.paths == ["Travel", "Travel > Rome"])
    #expect(try ids.map(model.savedKeywords(ofItem:)) == Array(repeating: ["Travel > Rome"], count: 4))
}

/// There was no Boats when I typed it. By the time that I confirm, it means the one in Travel.
@MainActor
@Test func aNameThatMeansSomethingElseByNowIsNotAdded() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg", "d.jpg"])
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    let question = try #require(model.keywordsToConfirm)
    model.keywordsToConfirm = nil
    let id = try #require(model.folderContents?.snapshot.itemIDs.first)
    let item = try #require(try folder.environment.catalogStore.mediaItems(ids: [id]).first)
    try model.change {
        let path = KeywordPath(try KeywordName("Travel"), [try KeywordName("Boats")])
        _ = try $0.add([.new(path, inside: nil)], to: [item])
    }
    model.confirmKeywords(question)
    await model.newestChange?.value
    #expect(try model.paths == ["Travel", "Travel > Boats"])
    #expect(model.keywordError == .notAdded(["Boats"], .keywordsChanged))
    #expect(model.keywordEntry.text == "Boats")
}

@MainActor
@Test func theQuestionAboutAMoveEndsWithTheSelection() async throws {
    let (model, _) = try await makeModel()
    let before = try model.paths
    await model.addKeywords("Travel > Rome")
    let question = try #require(model.keywordQuestions?.current)
    try model.select(["sunset.jpg"])
    #expect(model.keywordQuestions == nil && model.keywordEntry.text == "Travel > Rome")
    #expect(model.keywordError?.userMessage == """
        “Travel > Rome” wasn't added. The question about “Travel > Rome” wasn't answered. Add it again.
        """)
    model.pickKeyword(question.options[0], for: question.id)
    await model.newestChange?.value
    #expect(try model.paths == before)
}

/// The message says what stays, also when the photo that lost the keyword is in view.
@MainActor
@Test func iReadThatAKeywordCannotGoBack() async throws {
    let (model, _) = try await makeModel()
    await model.addKeywords("Travel > Rome")
    try await model.answer(0)
    try model.createKeywords("Italy > Rome")
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: photos) == [[], ["Family", "Travel > Rome"]])
    #expect(model.undoReport == UndoReport(text: """
        Undid “Move Keyword” for 1 photo or video. “Rome” stays where it is, because its former place is taken or gone.
        """, isShown: true, isProblem: true))
}

// MARK: - What follows

@MainActor
@Test func everythingThatUsesAMovedKeywordFollows() async throws {
    let (model, _) = try await makeModel(adding: "Italy > Rome > Forum")
    let (italy, rome) = (try model.keywordID("Italy"), try model.keywordID("Italy > Rome"))
    for id in [italy, rome] { model.keywordList.setOpen(true, id) }
    model.startChoosingKeyword()
    await model.addKeywords("Rome")
    try model.select(["beach.jpg"])
    model.filterByKeyword(rome)
    await model.waitForFilter()
    let shown = model.folderContents?.snapshot.itemIDs

    await model.addKeywords("Travel > Rome")
    try await model.answer(0)
    await model.waitForFilter()
    let travel = try model.keywordID("Travel")
    func check(_ path: String, isOpen: Bool = true) async throws {
        #expect(model.chosenKeyword?.path == path)
        #expect(FilterText.summary(model.namedFilter, in: model.filtering.keywords) == path)
        #expect(model.folderContents?.snapshot.itemIDs == shown)
        #expect(model.keywordList.rows.map(\.path).contains("\(path) > Forum") == isOpen)
        await model.readKeywords(of: model.itemsForKeywords)
        #expect(model.shownKeywords?.entries?.map(\.path) == ["Family", path])
        #expect(model.keywordList.marks?.mark(of: rome) == .onAll)
    }
    model.keywordList.setOpen(true, travel)
    try await check("Travel > Rome")
    model.filterByKeyword(rome)
    await model.waitForFilter()
    model.filterByKeyword(travel)
    await model.waitForFilter()
    #expect(model.folderContents?.snapshot.itemIDs == shown, "Travel finds what is in it now")
    model.filterByKeyword(rome)
    await model.waitForFilter()

    // The numbers of the keywords used last wait for another selection.
    let recent = model.recentKeywordIDs
    #expect(recent.first == rome)
    await model.takeBack(.undo).value
    await model.waitForFilter()
    await model.readKeywordTree()
    try await check("Italy > Rome")
    #expect(model.heldRecentKeywords == nil || model.recentKeywordIDs == recent)
}

// MARK: - The keyword for Shift-K

@MainActor
@Test(arguments: [(0, "Italy > Rome"), (1, "Travel > Rome")])
func choosingAKeywordForAKeyMovesNothing(answer: Int, chosen: String) async throws {
    let (model, _) = try await makeModel()
    let before = try model.paths
    model.startChoosingKeyword()
    await model.addKeywords("Travel > Rome")
    #expect(model.keywordQuestions?.current?.text
        == "“Rome” already exists in “Italy”. Choose it, or a new one?")
    #expect(model.answers == ["Italy > Rome", "Create a second one: Travel > Rome"])
    try await model.answer(answer)
    #expect(model.chosenKeyword?.path == chosen)
    #expect(model.chosenKeyword?.isNew == (answer == 1))
    #expect(!model.keywordEntry.isChoosing && model.keywordQuestions == nil)
    #expect(try model.paths == before)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
}

// MARK: - Speed

@MainActor
@Test func neitherTypingNorTheQuestionReadsAllKeywordsAgain() async throws {
    let (model, probe) = try await makeModel(
        adding: (1...4_000).map { "Trip \($0) > Day" }.joined(separator: ", "))
    let reads = probe.treeReads.count
    for count in 1..."Travel > Rome > Day 1".count {
        model.typeKeywords(String("Travel > Rome > Day 1".prefix(count)))
        _ = model.keywordSuggestions
    }
    #expect(probe.treeReads.count == reads)
    await model.addKeywords("Travel > Rome")
    try #require(model.keywordQuestions != nil)
    let asked = probe.treeReads.count
    for forward in [true, true, false, true] { _ = model.moveInKeywordOptions(forward: forward) }
    #expect(probe.treeReads.count == asked)
    #expect(!probe.treeReads.contains(true), "never on the main thread")
}

/// Nobody knows yet whether something is new.
@MainActor
@Test func whileTypingAPathThatWillAskNothingIsCalledNew() async throws {
    let (model, _) = try await makeModel()
    model.typeKeywords("Travel > Rom")
    #expect(model.keywordSuggestions?.new.map(\.path) == ["Travel > Rom"])
    model.typeKeywords("Travel > Rome")
    #expect(model.keywordSuggestions?.new.isEmpty == true)
}

// MARK: - In the window

extension WindowTests {
    @Test func iMoveAKeywordWithoutTheMouse() async throws {
        let (model, _) = try await makeModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField }
        for letter in "Travel > Rome\r" { try app.pressAnywhere(String(letter)) }
        await model.newestChange?.value
        try #require(model.keywordQuestions != nil)
        // Escape keeps the text, and the next one goes back to the photos.
        try await app.press(.escape)
        #expect(model.keywordQuestions == nil && app.keywordField?.stringValue == "Travel > Rome")
        #expect(app.isInKeywordField)
        #expect(try model.paths == ["Family", "Italy", "Italy > Rome"])
        try await app.press(.returnKey)
        await model.newestChange?.value
        try await app.press(.down)
        #expect(model.spokenText?.text
            == "Move Italy > Rome into the new keyword Travel. With 1 photo or video, 1 of 2")
        try await app.press(.down)
        #expect(model.spokenText?.text == "Create a second one: Travel > Rome, 2 of 2")
        try await app.press(.up)
        try await app.press(.returnKey)
        await model.newestChange?.value
        await app.settle()
        #expect(try model.savedKeywords(of: photos) == [["Travel > Rome"], ["Family", "Travel > Rome"]])
        #expect(app.isInKeywordField && app.keywordField?.stringValue == "")
        await waitUntil { (try? app.panelTexts().contains("Travel > Rome")) == true }
    }

    @Test func iMoveAKeywordWithTheMouseOrVoiceOver() async throws {
        let (model, _) = try await makeModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        let move = "Move Italy > Rome into the new keyword Travel. With 1 photo or video"
        let question = "“Rome” already exists in “Italy”. Move it, or create a second one?"
        func shows(_ texts: Set<String>) async throws {
            await waitUntil { (try? app.panelTexts().isSuperset(of: texts)) == true }
            #expect(try app.panelTexts().isSuperset(of: texts))
        }
        await model.addKeywords("Travel > Rome")
        try await shows([question, move, "Create a second one: Travel > Rome", "Cancel Picking Keywords"])
        try app.pressPanelButton("Cancel Picking Keywords")
        await waitUntil { (try? app.panelTexts().contains(question)) == false }
        #expect(model.keywordEntry.text == "Travel > Rome")

        await model.addKeywords("Travel > Rome, Travel > Family")
        try await shows([question, move])
        try app.pressPanelButton(move)
        try await shows(["Picked \(move)"])
        #expect(try model.paths == ["Family", "Italy", "Italy > Rome"])
        try app.pressPanelButton("Create a second one: Travel > Family")
        await model.newestChange?.value
        #expect(try model.paths == ["Family", "Italy", "Travel", "Travel > Family", "Travel > Rome"])
        #expect(try model.savedKeywords(of: photos) == [["Travel > Family", "Travel > Rome"], ["Family", "Travel > Rome"]])
        #expect(app.isInKeywordField)
    }
}
#endif

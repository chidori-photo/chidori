// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Filters by Rome, which these photos have.
@MainActor
func filterByRome(_ positions: [Int], in browser: ShuffledBrowser) async throws -> (rome: Int64, photos: [Int64]) {
    let photos = positions.map { browser.shown[$0] }
    let rome = try browser.add("Rome", to: photos)
    await browser.model.filter(keywords: [rome])
    try #require(browser.shown == photos)
    browser.model.selectItem(photos[0])
    return (rome, photos)
}

/// The filter never answers here, and all photos stay in view.
@MainActor
@Test func withAFilterTheNextTextNeedsNoAnswer() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (_, photos) = try await filterByRome([3, 6], in: browser)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    browser.comparison.wait = { _ in }
    for text in ["Boats", "Sea"] {
        model.keywordEntry.text = text
        model.takeKeywordText()
        #expect(model.keywordEntry.text == "" && model.keywordError == nil)
    }
    try await model.requireChangesToEnd()
    #expect(try model.savedKeywords(ofItem: photos[0]) == ["Boats", "Rome", "Sea"])
    #expect(browser.shown == photos && probe.endedCount == 0)
}

/// The question names the photos, but the answer comes while those of a refused change are read
/// again.
@MainActor
@Test func afterARefusedChangeAnAnswerWaits() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    _ = try await filterByRome([3, 6], in: browser)
    await model.addKeywords("Italy > Food, France > Food")
    await model.addKeywords("Food")
    let question = try #require(model.keywordQuestions?.current)
    model.refusedChanges.readCount = 1
    model.pickKeyword(question.options[0], for: question.id)
    #expect(model.keywordQuestions?.current?.id == question.id, "I can pick it again")
    #expect(model.keywordError == .notAdded(["Food"], .stillChanging))
    model.keywordError = nil
    let confirmed = KeywordsToConfirm(
        edit: .remove(try model.keywordID("Italy > Food")), names: ["Food"], photos: model.photosToChange, text: .init())
    model.confirmKeywords(confirmed)
    #expect(model.keywordError == .notRemoved(["Food"], .stillChanging))
    model.refusedChanges.readCount = 0
    // The message is over once the answer counts.
    try #require(model.keywordError != nil)
    model.pickKeyword(question.options[0], for: question.id)
    #expect(model.keywordError == nil)
    await model.newestChange?.value
}

/// Its keyword can be given back at once, and it only goes with Update.
@MainActor
@Test(arguments: ["button", "Delete key"])
func aPhotoThatLosesTheKeywordOfTheFilterStaysUntilUpdate(with: String) async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    browser.comparison.wait = { _ in }
    let (rome, photos) = try await filterByRome([3, 6, 9], in: browser)
    if with == "button" {
        model.changeSelectedKeyword(.remove(rome))
    } else {
        // What Delete does once the arrow keys chose Rome.
        await model.readKeywords(of: model.itemsForKeywords)
        model.keywordEntry.highlightedKeyword = (rome, model.itemsForKeywords)
        #expect(model.removeHighlightedKeyword())
    }
    await model.newestChange?.value
    await browser.finishComparing()
    #expect(browser.shown == photos && model.selection == MediaSelection(photos[0]))
    #expect(try photos.map { try model.savedKeywords(ofItem: $0) } == [[], ["Rome"], ["Rome"]])
    await model.updatePhotos()
    #expect(browser.shown == Array(photos.dropFirst()))
    #expect(model.selection == MediaSelection(photos[1]))

    await model.takeBack(.undo).value
    await browser.finishComparing()
    #expect(try photos.map { try model.savedKeywords(ofItem: $0) } == [["Rome"], ["Rome"], ["Rome"]])
    #expect(browser.shown == Array(photos.dropFirst()) && model.canUpdatePhotos)
    #expect(model.keywordError == nil)
}

/// The photo stays, so pressing ⇧K again gives it the keyword back, as without a filter.
@MainActor
@Test func theChosenKeywordGoesFromOnePhotoAfterTheOther() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (_, photos) = try await filterByRome([3, 6, 9], in: browser)
    await model.readKeywordTree()
    model.startChoosingKeyword()
    await model.addKeywords("Rome")
    try #require(model.chosenKeyword?.isNew == false)
    model.toggleChosenKeyword()
    model.stepToPhoto(forward: true)
    model.toggleChosenKeyword()
    #expect(model.keywordError == nil)
    await model.newestChange?.value
    #expect(try photos.map { try model.savedKeywords(ofItem: $0) } == [[], [], ["Rome"]])
    #expect(browser.shown == photos && model.selection == MediaSelection(photos[1]))
    model.toggleChosenKeyword()
    await model.newestChange?.value
    #expect(try photos.map { try model.savedKeywords(ofItem: $0) } == [[], ["Rome"], ["Rome"]])
    #expect(browser.shown == photos)
}

/// Delete does nothing then, and I can press it again.
@MainActor
@Test func afterARefusedChangeTheChosenKeywordStaysChosen() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (_, photos) = try await filterByRome([3, 6], in: browser)
    await model.addKeywords("Boats")
    await model.readKeywords(of: model.itemsForKeywords)
    try #require(model.moveInKeywordOptions(forward: true))
    try #require(model.highlightedKeyword?.path == "Boats")
    model.refusedChanges.readCount = 1
    #expect(!model.removeHighlightedKeyword())
    #expect(model.keywordError == .stillChanging)
    model.refusedChanges.readCount = 0
    #expect(try model.savedKeywords(ofItem: photos[0]) == ["Boats", "Rome"])
    #expect(model.removeHighlightedKeyword())
    await model.newestChange?.value
    #expect(try model.savedKeywords(ofItem: photos[0]) == ["Rome"])
}

/// After a refusal, the folder is read again, and the photos in view are looked for again.
@MainActor
@Test func afterARefusedKeywordTheNextOneWaitsForTheFilter() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (_, photos) = try await filterByRome([3, 6], in: browser)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    try browser.move(photos[0], to: browser.day)
    probe.holdNextSearch(with: gate)
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    await waitUntil { probe.searches.count == 1 }
    await model.leaveTurns()
    #expect(!model.canChangePhotos)
    #expect(model.keywordError == nil, "it isn't over yet")
    gate.open()
    await model.newestChange?.value
    #expect(model.canChangePhotos)
    #expect(model.keywordError == .notAdded(["Boats"], .itemMoved))
    #expect(try model.savedKeywords(ofItem: photos[0]) == ["Rome"])
    #expect(try model.savedKeywords(ofItem: photos[1]) == ["Rome"])
}

extension WindowTests {
    /// Otherwise "Sea" and "Family" would become one new keyword.
    @Test func afterARefusedChangeTheNextLettersReplaceATextThatWaits() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("beach.jpg")
        let rome = try #require(model.environment?.photoKeywords.all().suggestions(for: "Rome").first)
        await model.filter(keywords: [rome.id])
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { app.isInKeywordField }
        model.refusedChanges.readCount = 1
        for letter in "Sea\rBoats" { try app.pressAnywhere(String(letter)) }
        #expect(model.keywordEntry.text == "Boats")
        #expect(model.keywordError == .notAdded(["Sea"], .stillChanging))
        model.refusedChanges.readCount = 0
        try app.pressAnywhere("\r")
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["beach.jpg"]) == [["Boats", "Family", "Italy > Rome"]])
    }
}
#endif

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

/// A text that is typed and not added must neither get lost without a word nor become part
/// of the next one.
@MainActor
@Test func withAFilterTheNextTextWaitsForItsAnswer() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (_, photos) = try await filterByRome([3, 6], in: browser)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    let first = try #require(model.newestChange)
    await waitUntil { probe.searches.count == 1 }
    try #require(try model.savedKeywords(ofItem: photos[0]) == ["Boats", "Rome"])
    model.keywordEntry.text = "Sea"
    model.takeKeywordText()
    #expect(model.keywordEntry.text == "Sea")
    #expect(model.keywordError == .notAdded(["Sea"], .stillChanging))
    gate.open()
    await first.value
    await model.newestChange?.value
    #expect(try model.savedKeywords(ofItem: photos[0]) == ["Boats", "Rome"])
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(ofItem: photos[0]) == ["Boats", "Rome", "Sea"])
    #expect(model.keywordError == nil)
}

/// The question names the photos, but the answer comes while another change is running.
@MainActor
@Test func withAFilterAnAnswerWaitsForTheChangeBefore() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    _ = try await filterByRome([3, 6], in: browser)
    await model.addKeywords("Italy > Food, France > Food")
    await model.addKeywords("Food")
    let question = try #require(model.keywordQuestions?.current)
    let probe = try #require(model.probeFilter())
    let gate = AppTestGate()
    defer { gate.open() }
    probe.holdNextSearch(with: gate)
    let other = model.afterEarlierChanges { await $0.filterAfterChange(.keywords) }
    await waitUntil { probe.searches.count == 1 }
    model.pickKeyword(question.options[0], for: question.id)
    #expect(model.keywordQuestions?.current?.id == question.id, "I can pick it again")
    let confirmed = KeywordsToConfirm(
        choices: [question.options[0].choice], names: ["Food"], photos: model.photosToKeyword,
        text: KeywordEntry.Typed(text: "Food"))
    model.confirmKeywords(confirmed)
    #expect(model.keywordError == .notAdded(["Food"], .stillChanging))
    gate.open()
    await other.value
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
    @Test func withAFilterTheNextLettersReplaceATextThatWaits() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("beach.jpg")
        let rome = try #require(model.environment?.photoKeywords.all().suggestions(for: "Rome").first)
        await model.filter(keywords: [rome.id])
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { self.isInField(app) }
        let gate = AppTestGate()
        defer { gate.open() }
        let running = model.afterEarlierChanges { _ in
            await Task.detached { gate.blockUntilOpen() }.value
        }
        for letter in "Sea\rBoats" { try press(String(letter), in: app.window, model) }
        #expect(model.keywordEntry.text == "Boats")
        #expect(model.keywordError == .notAdded(["Sea"], .stillChanging))
        gate.open()
        await running.value
        try press("\r", in: app.window, model)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["beach.jpg"]) == [["Boats", "Family", "Italy > Rome"]])
    }
}
#endif

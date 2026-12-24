// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private func recent(_ model: AppModel) -> [String] { model.recentKeywords.map(\.path) }

@MainActor
@Test func theKeywordUsedLastIsTheFirstOnceISelectOtherPhotos() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    #expect(recent(model).isEmpty)
    try model.select(["harbor.jpg"])
    await model.addKeywords("rome")
    await model.addKeywords("Boats, Family")
    #expect(recent(model).isEmpty, "nothing moves while I am at these photos")
    try model.select(["forest.jpg"])
    try #require(recent(model) == ["Family", "Boats", "Italy > Rome"])
    model.addRecentKeyword(model.recentKeywords[2])
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Italy > Rome"]])
    #expect(recent(model) == ["Family", "Boats", "Italy > Rome"])
    // A refresh that finds nothing new isn't another selection.
    model.updateSelection(from: model.folderContents?.snapshot.itemIDs ?? [])
    #expect(recent(model) == ["Family", "Boats", "Italy > Rome"])
    try model.select(["harbor.jpg"])
    #expect(recent(model) == ["Italy > Rome", "Family", "Boats"])
}

@MainActor
@Test func theNumbersFollowThePhotoInLoupeView() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    try model.select(["harbor.jpg", "sunset.jpg"])
    await model.addKeywords("Boats")
    model.openLoupe()
    #expect(recent(model) == ["Boats"])
}

@MainActor
@Test func onlyNineAreRemembered() async throws {
    let name = "RecentKeywordsTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let (first, _) = try makeKeywordModel()
    let model = AppModel(loupeDefaults: defaults)
    model.environment = first.environment
    model.folderContents = first.folderContents
    await model.readKeywordTree()
    try model.select(["harbor.jpg"])
    await model.addKeywords((1...10).map { "Trip \($0)" }.joined(separator: ", "))
    try model.select(["forest.jpg"])
    #expect(recent(model) == (2...10).reversed().map { "Trip \($0)" })
    // Removing isn't using.
    let family = try #require(model.keywordTree?.suggestions(for: "Family").first)
    model.changeSelectedKeyword(.remove(family.id))
    await model.newestChange?.value
    #expect(!model.recentKeywordIDs.contains(family.id))

    let next = AppModel(loupeDefaults: defaults)
    next.environment = first.environment
    await next.readKeywordTree()
    #expect(recent(next) == (2...10).reversed().map { "Trip \($0)" }, "also when chidori opens again")
}

extension WindowTests {
    @Test func optionAndANumberAddAKeyword() async throws {
        let (model, _) = try makeKeywordModel()
        // The panel is hidden.
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try model.select(["harbor.jpg"])
        await model.addKeywords("Rome, Boats")
        try model.select(["sunset.jpg"])
        await app.settle()
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("2", .option)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Family", "Italy > Rome"]])
        // Nobody has the tenth, and other windows have keys of their own.
        try app.pressAnywhere("3", .option)
        let other = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        try app.pressAnywhere("1", .option, in: other)
        // While I type, it is a character.
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField }
        try app.pressAnywhere("1", .option)
        await model.newestChange?.value
        #expect(model.keywordEntry.text == "1")
        #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Family", "Italy > Rome"]])
        // F8 isn't one.
        try app.pressAnywhere("\u{F70B}", .function)
        #expect(model.keywordEntry.text == "1" && model.showsRightPanel)
    }

    @Test func thePanelListsTheKeywordsUsedLast() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try model.select(["harbor.jpg"])
        await model.addKeywords("Rome, Boats")
        try model.select(["sunset.jpg"])
        try #require(!model.recentKeywords.isEmpty)
        await waitUntil { (try? app.panelTexts().isSuperset(of: ["Recent Keywords", "Add Boats"])) == true }
        try app.pressPanelButton("Add Italy > Rome")
        await waitUntil { model.shownKeywords?.entries?.count == 2 }
        #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Family", "Italy > Rome"]])
    }
}
#endif

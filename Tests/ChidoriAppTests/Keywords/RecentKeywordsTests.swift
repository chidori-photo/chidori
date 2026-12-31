// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import SwiftUI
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
    #expect(recent(model) == ["Family", "Boats", "Italy > Rome"], "a number adds, it doesn't sort")
    // One that I type goes to the front, also if it has a number.
    try model.select(["beach.jpg"])
    await model.addKeywords("Rome")
    #expect(recent(model) == ["Family", "Boats", "Italy > Rome"])
    try model.select(["harbor.jpg"])
    #expect(recent(model) == ["Italy > Rome", "Family", "Boats"])
    // So does one that I tick.
    model.pressBox(of: try model.keywordID("Family"))
    await model.newestChange?.value
    model.changeSelectedKeyword(.add([.existing(try model.keywordID("Family"))]))
    await model.newestChange?.value
    try model.select(["beach.jpg"])
    #expect(recent(model) == ["Family", "Italy > Rome", "Boats"])
}

/// The keys keep their meaning from photo to photo, and `⇧K` has a key of its own.
@MainActor
@Test func theNumbersStayTheSameForTenPhotosInARow() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Trip 5, Trip 4, Trip 3, Trip 2, Trip 1")
    let trips = (1...5).map { "Trip \($0)" }
    let names = ["forest.jpg", "sunset.jpg", "beach.jpg", "harbor.jpg"]
    for number in 0..<10 {
        try model.select([names[number % names.count]])
        #expect(recent(model) == trips, "photo \(number + 1)")
        for index in [1, 4] {
            model.addRecentKeyword(model.recentKeywords[index])
            await model.newestChange?.value
        }
        #expect(recent(model) == trips, "photo \(number + 1)")
    }
    #expect(try model.savedKeywords(of: ["beach.jpg"])[0].filter { $0.hasPrefix("Trip") } == ["Trip 2", "Trip 5"])

    model.chooseKeyword(.existing(try model.keywordID("Trip 4")))
    try model.select(["beach.jpg"])
    model.toggleChosenKeyword()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["beach.jpg"])[0].contains("Trip 4"))
    try model.select(["sunset.jpg"])
    #expect(recent(model) == trips, "Shift-K doesn't move them either")
}

@MainActor
@Test func theNumbersStayInLoupeViewUntilISelectOtherPhotos() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    try model.select(["harbor.jpg", "sunset.jpg"])
    await model.addKeywords("Boats")
    model.openLoupe()
    model.stepToPhoto(forward: true)
    #expect(recent(model) == [])
    model.selectItem(model.selectedItemID)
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

/// A keyword is gone if I undo what created it. The nine from before all have a number then.
@MainActor
@Test func aKeywordThatIsGoneTakesNoNumber() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords((1...9).map { "Trip \($0)" }.joined(separator: ", "))
    let trips = (1...9).reversed().map { "Trip \($0)" }
    await model.addKeywords("Boats")
    try model.select(["forest.jpg"])
    try #require(recent(model) == ["Boats"] + trips.dropLast())
    await model.takeBack(.undo).value
    await model.readKeywordTree()
    #expect(recent(model) == trips)
    // Add the first one.
    model.addRecentKeyword(try #require(model.recentKeywords.first))
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "Trip 9"]])
}

@MainActor
@Test func theSectionForRecentKeywordsIsAsILeftIt() throws {
    let name = "RecentKeywordsTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let first = AppModel(loupeDefaults: defaults)
    #expect(first.expandsRecentKeywords)
    first.expandsRecentKeywords = false
    let second = AppModel(loupeDefaults: defaults)
    #expect(!second.expandsRecentKeywords && second.expandsKeywording && second.expandsKeywordList)
}

/// While the panel is hidden, nothing else shows what a key did.
@MainActor
@Test func withThePanelHiddenAMessageSaysWhatChanged() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    let rome = try #require(model.keywordTree?.suggestions(for: "Rome").first)
    model.seePhotos()
    try model.select(["harbor.jpg", "sunset.jpg"])
    func add() async {
        model.changeSelectedKeyword(.add([.existing(rome.id)]))
        await model.newestChange?.value
    }
    await add()
    #expect(model.keywordNotice?.text == "2 photos and videos got “Rome”.")
    // Otherwise the photos would move while I click on one.
    try model.select(["harbor.jpg"])
    #expect(model.keywordNotice != nil)
    await add()
    #expect(model.keywordNotice == nil)
    #expect(model.undoReport?.text == "Nothing changed, because it already has “Rome”.")
    // An error isn't shown beside it.
    model.selectItem(nil)
    await add()
    #expect(model.undoReport == nil)
    #expect(model.keywordError?.userMessage == KeywordText.selectFirst)

    try model.select(["harbor.jpg"])
    func addAgain() async {
        await model.takeBack(.undo).value
        #expect(model.keywordNotice == nil)
        await add()
    }
    await addAgain()
    try #require(model.keywordNotice != nil)
    model.selectItem(nil)
    await add()
    #expect(model.keywordNotice == nil)

    try model.select(["harbor.jpg"])
    await addAgain()
    try #require(model.keywordNotice != nil)
    model.toggleRightPanel()
    #expect(model.keywordNotice == nil, "the panel shows it")
    await addAgain()
    #expect(model.keywordNotice == nil)
    // Only its header is there.
    model.expandsKeywording = false
    await addAgain()
    #expect(model.keywordNotice != nil)
}

extension WindowTests {
    @Test func iCanDismissTheMessageAboutAKeyword() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try await app.select("harbor.jpg")
        await model.addKeywords("Rome")
        await app.settle()
        try #require(try app.buttons().keys.contains("Dismiss Keyword Change Message"))
        try await app.pressButton("Dismiss Keyword Change Message")
        #expect(model.keywordNotice == nil)
        #expect(try !app.buttons().keys.contains("Dismiss Keyword Change Message"))
    }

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

    @Test func theMenuAndThePanelHaveTheSameNumbers() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try model.select(["harbor.jpg"])
        await model.addKeywords("Rome, Boats, Trip")
        let numbered = ["Trip", "Boats", "Italy > Rome"]
        for name in ["beach.jpg", "forest.jpg", "beach.jpg"] {
            try await app.select(name)
            app.window.makeFirstResponder(try app.grid())
            await waitUntil { (try? app.panelTexts().isSuperset(of: numbered.map { "Add \($0)" })) == true }
            let menu = NSHostingMenu(rootView: KeywordMenuItems(model: model))
            menu.update()
            for (index, path) in numbered.enumerated() {
                // VoiceOver reads the tooltip after the name.
                #expect(try app.tooltip("Add \(path)")?.hasSuffix("(Option-\(index + 1))") == true, "\(path)")
                #expect(menu.items.first { $0.title == path }?.keyEquivalent == "\(index + 1)", "\(path)")
            }
            try app.pressAnywhere("3", .option)
            await model.newestChange?.value
            #expect(try model.savedKeywords(of: [name])[0].contains("Italy > Rome"))
        }
    }

    @Test func recentKeywordsHaveASectionOfTheirOwn() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        model.expandsKeywordList = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try await app.select("harbor.jpg")
        let sections = ["Keywording", "Recent Keywords", "Keyword List"]
        let hint = "Keywords you add appear here for the next photos."
        await waitUntil { (try? app.panelTexts().contains(KeywordText.noKeywords)) == true }
        #expect(try app.panelHeadings().map(\.name) == sections)
        #expect(try app.panelTexts().contains(hint))

        await model.addKeywords("Rome, Boats")
        try await app.select("sunset.jpg")
        await waitUntil { (try? app.panelTexts().contains("Add Boats")) == true }
        #expect(try !app.panelTexts().contains(hint))
        let before = try app.panelHeadings()
        try #require(before.map(\.name) == sections)
        try app.pressPanelTriangle(1)
        // macOS slides the rows away.
        await waitUntil { (try? app.panelTexts().contains("Add Boats")) == false }
        await app.settle()
        #expect(!model.expandsRecentKeywords && model.expandsKeywording && model.expandsKeywordList)
        let after = try app.panelHeadings()
        #expect(after.map(\.name) == sections)
        #expect(try !app.panelTexts().contains("Add Boats"))
        #expect(after.last?.top == before.last?.top, "the Keyword List has its own half")

        // The section above it doesn't take it along.
        model.expandsRecentKeywords = true
        model.expandsKeywording = false
        await app.settle()
        #expect(app.keywordField == nil)
        #expect(try app.panelTexts().contains("Add Boats"))
    }

    /// Which sections are open, or nil if the panel is hidden.
    @Test(arguments: [nil, (true, false), (false, true), (false, false)] as [(keywording: Bool, recent: Bool)?])
    func theKeysWorkWhateverISeeOfThePanel(open: (keywording: Bool, recent: Bool)?) async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = open != nil
        model.expandsKeywording = open?.keywording ?? true
        model.expandsRecentKeywords = open?.recent ?? true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try model.select(["harbor.jpg"])
        await model.addKeywords("Boats")
        model.chooseKeyword(.existing(try model.keywordID("Italy > Rome")))
        try await app.select("sunset.jpg")
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("1", .option)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Boats", "Family"]])
        try app.pressAnywhere("K", .shift)
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: ["sunset.jpg"]) == [["Boats", "Family", "Italy > Rome"]])
    }

    @Test func voiceOverSaysWhichRecentKeywordsAllPhotosHave() async throws {
        let (model, probe) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        await waitUntil { model.keywordTree != nil }
        try model.select(["harbor.jpg"])
        await model.addKeywords("Rome, Boats")
        try model.select(["beach.jpg", "sunset.jpg"])
        await waitUntil { (try? app.panelTexts().isSuperset(of: ["Add Boats", "Italy > Rome, on 1 of 2 photos and videos"])) == true }
        await app.settle()
        #expect(try app.markValue("Add Boats") == nil)
        #expect(try app.markValue("Add Italy > Rome") == nil, "one of them lacks it")
        try app.pressPanelButton("Add Boats")
        await waitUntil { (try? app.markValue("Add Boats")) == "On all 2 photos and videos" }
        try #require(app.markValue("Add Boats") == "On all 2 photos and videos")
        #expect(try app.tooltip("Add Boats") == "All of them already have “Boats” (Option-1)")
        #expect(recent(model) == ["Boats", "Italy > Rome"])

        // While chidori doesn't know what the photos have, it says nothing.
        let gate = AppTestGate()
        defer { gate.open() }
        probe.blockNextRead(with: gate)
        try await app.select("beach.jpg")
        #expect(try app.panelTexts().contains("Add Boats"))
        #expect(try app.markValue("Add Boats") == nil)
        gate.open()
        await waitUntil { (try? app.markValue("Add Boats")) == "Added" }
        #expect(try app.markValue("Add Boats") == "Added")
        #expect(try app.tooltip("Add Boats") == "Already has “Boats” (Option-1)")
    }
}
#endif

// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension LargeFolder {
    var ids: [Int64] { model.folderContents?.snapshot.itemIDs ?? [] }

    /// How many photos of the folder have each keyword.
    func counts() throws -> [String: Int] {
        let tree = try environment.photoKeywords.all()
        return try environment.photoKeywords.counts(ofSelection: Set(ids)).reduce(into: [:]) {
            $0[tree.path(of: $1.key).map(\.name.text).joined(separator: " > ")] = $1.value
        }
    }

    /// Puts another photo in the place of one, and lets the catalog notice.
    func replace(_ name: String) async throws {
        fileSystem.setListing(
            names.map { Self.file($0, modifiedAt: $0 == name ? 9_000 : 1_000) }, at: Self.photosPath)
        _ = try await environment.indexer.rescanFolder(photos.id, policy: .folderOpen)
    }

    /// Answers the question before many photos, or before some that weren't seen.
    func confirm() async throws {
        let question = try #require(model.keywordsToConfirm)
        model.keywordsToConfirm = nil
        model.confirmKeywords(question)
        await model.keywordChange?.value
    }
}

// MARK: - Typing

@MainActor
@Test func aTypedNameMeansTheKeywordThatExists() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg", "sunset.jpg"])
    await model.addKeywords("rome")
    #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg", "forest.jpg"])
        == [["Italy > Rome"], ["Family", "Italy > Rome"], ["Family"]])
    #expect(model.keywordEntry.text == "")
    #expect(model.keywordAnnouncement?.text == "Added “Rome” to 2 photos and videos")
    await model.addKeywords("Rome")
    #expect(model.keywordAnnouncement?.text == "All of them already have “Rome”")
}

@MainActor
@Test func severalAndNestedKeywordsAreAddedAtOnce() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Pisa, Boats; family")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Family", "Italy > Pisa"]])
    #expect(model.keywordAnnouncement?.text == "Added 3 keywords to 1 photo or video")
}

@MainActor
@Test func suggestionsShowWhereAKeywordBelongs() async throws {
    let (model, probe) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Romance")
    await model.readKeywords(of: model.itemsForKeywords)
    let reads = probe.treeReads
    #expect(!reads.contains(true), "never on the main thread")
    for text in ["r", "ro", "rom"] { model.keywordEntry.text = text }
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Romance", "Italy > Rome"])
    #expect(model.keywordSuggestions?.new.map(\.path) == ["rom"], "Return would create it")
    model.keywordEntry.text = "Italy > ro"
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Italy > Rome"])
    // The last part is the one being typed.
    model.keywordEntry.text = "Spain > Madrid, fam"
    #expect(model.keywordSuggestions?.options.map(\.path) == ["Family"])
    #expect(model.keywordSuggestions?.new.map(\.path) == ["Spain > Madrid", "fam"])
    #expect(probe.treeReads == reads, "typing doesn't ask the catalog")
}

@MainActor
@Test func voiceOverSaysWhenTheSuggestionsChange() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywords(of: model.itemsForKeywords)
    var said: [String?] = []
    for text in ["f", "fa", "family", "familyx", ""] {
        model.typeKeywords(text)
        said.append(model.keywordAnnouncement?.text)
    }
    #expect(said == [
        "1 suggestion, new keyword", "1 suggestion, new keyword", "1 suggestion", "0 suggestions, new keyword",
        "0 suggestions, new keyword",
    ])
    #expect(model.keywordAnnouncement?.number == 3, "the same isn't said again")
}

@MainActor
@Test func aSuggestionStandsForTheLastPartOfTheText() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Boats, ro"
    #expect(model.moveInKeywordOptions(forward: true))
    #expect(model.keywordAnnouncement?.text == "Italy > Rome, 1 of 1")
    model.takeKeywordText()
    await model.keywordChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Boats", "Italy > Rome"]])
    #expect(model.keywordEntry.text == "")
}

/// Going up again from the first option leads back to the text as typed.
@MainActor
@Test func theArrowKeysStayWithinTheSuggestions() async throws {
    let (model, _) = try makeKeywordModel()
    #expect(!model.moveInKeywordOptions(forward: true), "nothing to choose from")
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "m"
    let count = try #require(model.keywordSuggestions?.options.count)
    try #require(count == 2)
    var visited: [Int?] = []
    for forward in [true, true, true, false, false, false] {
        _ = model.moveInKeywordOptions(forward: forward)
        visited.append(model.keywordEntry.highlighted)
    }
    #expect(visited == [0, 1, 1, 0, nil, nil])
}

@MainActor
@Test func longListsSayHowManyAreMissing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords((1...11).map { "Trip \($0)" }.joined(separator: ", "))
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "trip"
    #expect(model.keywordSuggestions?.options.count == 8)
    #expect(model.keywordSuggestions?.hiddenCount == 3)
}

@MainActor
@Test func theSameNameAtTheTopIsAChoiceOfItsOwn() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "rome"
    let suggestions = try #require(model.keywordSuggestions)
    #expect(suggestions.new.isEmpty, "Return takes the one that exists")
    #expect(suggestions.options.map(KeywordText.spoken) == ["Italy > Rome", "New keyword rome"])
    model.addKeywordText(taking: suggestions.options[1])
    await model.keywordChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["rome"]])
    // Now there is one at the top.
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Rome"
    #expect(model.keywordSuggestions?.options.contains(where: \.isNew) == false)
}

@MainActor
@Test(arguments: [
    ("Italy >", "A name is missing next to “>”."),
    ("Boats, <Rome", "A keyword can't contain “<”."),
])
func textThatCantBeAKeywordStays(typed: String, problem: String) async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords(typed)
    #expect(model.keywordEntry.problem == problem)
    #expect(model.keywordAnnouncement?.text == problem)
    #expect(model.keywordEntry.text == typed)
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    model.keywordEntry.text += " P"
    #expect(model.keywordEntry.problem == nil)
}

@MainActor
@Test func withoutASelectionTheFieldSaysSo() async throws {
    let (model, _) = try makeKeywordModel()
    model.selectItem(nil)
    await model.addKeywords("Boats")
    #expect(model.keywordEntry.problem == KeywordText.selectFirst)
    #expect(model.keywordEntry.text == "Boats")
    #expect(try model.environment?.photoKeywords.all().suggestions(for: "Boats").isEmpty == true)
}

/// The second one is typed before the first one is saved.
@MainActor
@Test func quicklyTypedKeywordsAreAddedInOrder() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    model.keywordEntry.text = "Italy > Pisa"
    model.takeKeywordText()
    model.keywordEntry.text = "Pisa > Tower"
    model.takeKeywordText()
    await model.keywordChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Pisa", "Italy > Pisa > Tower"]])
}

@Test func whatITypeMeanwhileStays() {
    var entry = KeywordEntry()
    entry.text = "Rome"
    entry.text = "RomeFa"
    entry.remove("Rome")
    #expect(entry.text == "Fa")
    entry.remove("Rome")
    #expect(entry.text == "Fa")
}

// MARK: - Names that exist in several places

@MainActor
private func makeFoodModel() async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    await model.addKeywords("Italy > Food, France > Food")
    try model.select(["forest.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    return model
}

@MainActor
@Test func iPickForAllAmbiguousNamesBeforeAnythingChanges() async throws {
    let model = try await makeFoodModel()
    await model.addKeywords("Boats, Food > Pizza, Food")
    let questions = try #require(model.keywordQuestions)
    #expect(questions.questions.map(\.typed) == ["Food > Pizza", "Food"])
    #expect(questions.questions.map { $0.options.map(\.path) }
        == Array(repeating: ["Italy > Food", "France > Food"], count: 2))
    #expect(model.keywordEntry.text == "Boats, Food > Pizza, Food")
    // Nothing is chosen yet, so a second Return takes nothing.
    model.takeKeywordText()
    #expect(model.keywordQuestions?.current?.id == 1)
    _ = model.moveInKeywordOptions(forward: true)
    _ = model.moveInKeywordOptions(forward: true)
    model.takeKeywordText()
    #expect(model.keywordAnnouncement?.text == "“Food” exists in several places. Pick one.")
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family"]])
    _ = model.moveInKeywordOptions(forward: true)
    model.takeKeywordText()
    await model.keywordChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg"])
        == [["Boats", "Family", "France > Food > Pizza", "Italy > Food"]])
    #expect(model.keywordEntry.text == "")
}

@MainActor
@Test func theQuestionEndsWhenOtherPhotosAreSelected() async throws {
    let model = try await makeFoodModel()
    await model.addKeywords("Food")
    let option = try #require(model.keywordQuestions?.current?.options.first)
    try model.select(["sunset.jpg"])
    #expect(model.keywordQuestions == nil)
    model.pickKeyword(option, for: 0)
    await model.keywordChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg", "sunset.jpg"]) == [["Family"], ["Family"]])
    #expect(model.keywordEntry.text == "Food")
}

// MARK: - Which photos

@MainActor
@Test func whatISelectAfterReturnGetsNothing() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    try model.select(["forest.jpg"])
    await model.keywordChange?.value
    #expect(try model.savedKeywords(of: ["harbor.jpg", "forest.jpg"]) == [["Boats"], ["Family"]])
}

@MainActor
@Test func inLoupeViewOnlyThePhotoShownGetsTheKeyword() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg", "sunset.jpg"])
    model.openLoupe()
    await model.addKeywords("Boats")
    #expect(try model.savedKeywords(of: ["harbor.jpg", "sunset.jpg"]) == [["Boats"], ["Family"]])
}

@MainActor
@Test func inLoupeViewAPhotoIHaveNotSeenBeforeGetsTheKeyword() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selectAllItems(activating: folder.ids[5])
    try #require(folder.model.folderContents?.loadedItems[folder.ids[5]] == nil)
    folder.model.openLoupe()
    await folder.model.addKeywords("Boats")
    #expect(folder.model.keywordsToConfirm == nil, "it is a single photo that I see")
    #expect(try folder.environment.photoKeywords.counts(ofSelection: [folder.ids[5]]).count == 1)
    #expect(try folder.counts() == ["Boats": 1])
}

@MainActor
@Test func photosThatINeverScrolledToGetTheKeyword() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    #expect(model.keywordsToConfirm?.title == "Add “Boats” to 12 photos and videos?")
    #expect(try folder.counts().isEmpty)
    #expect(model.keywordEntry.text == "Boats")
    try await folder.confirm()
    #expect(try folder.counts() == ["Boats": 12])
    #expect(folder.items.count == 2, "they aren't loaded because of it")
    #expect(model.keywordEntry.text == "")
}

/// Nobody has seen the photo, so only what was read when I selected it can tell.
@MainActor
@Test(arguments: [true, false])
func aPhotoThatWasReplacedSinceISelectedItRefusesTheKeywordForAll(isLoadedLater: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    _ = await model.photosToKeyword.items()
    try await folder.replace("05.jpg")
    if isLoadedLater {
        model.loadItemsIfNeeded(ids: [folder.ids[5]])
        await waitUntil { folder.item(folder.ids[5])?.modifiedAt == 9_000 }
    }
    await model.addKeywords("Boats")
    try await folder.confirm()
    #expect(model.keywordError == .itemsMoved)
    #expect(model.keywordAnnouncement?.text == KeywordActionError.itemsMoved.userMessage)
    #expect(try folder.counts().isEmpty)
    #expect(try folder.environment.photoKeywords.all().keywords.isEmpty)
    #expect(model.keywordEntry.text == "Boats", "I can try again")
    #expect(model.selection.count == 12)

    model.takeKeywordText()
    await model.keywordChange?.value
    try await folder.confirm()
    #expect(model.keywordError == nil)
    #expect(try folder.counts() == ["Boats": 12])
}

@MainActor
@Test func aPhotoThatIsNotAsISeeItRefusesTheKeyword() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectItem(folder.ids[0])
    try await folder.replace("00.jpg")
    await model.addKeywords("Boats")
    #expect(model.keywordError == .itemMoved)
    #expect(model.keywordEntry.text == "Boats")
    #expect(try folder.counts().isEmpty)
    #expect(folder.item(folder.ids[0])?.modifiedAt == 9_000, "the window shows it as it is")
    await model.addKeywords("Boats")
    #expect(try folder.counts() == ["Boats": 1])
}

/// The item follows the photo that took its place, so I never selected what it is now.
@MainActor
@Test func anUnseenItemThatBecameAnotherPhotoIsDeselected() async throws {
    let browser = try await ShuffledBrowser(settings: ShuffledBrowser.withSubfolders)
    defer { browser.remove() }
    let model = browser.model
    let active = try #require(browser.shown.first)
    let old = try #require(try browser.ids(in: browser.trip).last {
        $0 != active && model.folderContents?.loadedItems[$0] == nil
    })
    model.selectItem(active)
    model.toggleItem(old)
    _ = await model.photosToKeyword.items()
    try browser.save(2, as: browser.item(old).displayName, in: browser.trip)
    try browser.prepareMatch(of: old, showing: 2).match()
    try #require(try browser.item(old).folderID == browser.day.id)

    await model.addKeywords("Boats")
    let question = try #require(model.keywordsToConfirm)
    model.confirmKeywords(question)
    await model.keywordChange?.value
    #expect(model.keywordError == .itemsMoved)
    #expect(model.selection.itemIDs == [active])
    #expect(try browser.environment.photoKeywords.all().keywords.isEmpty)
}

/// The window doesn't know yet that the photo has left the folder.
@MainActor
@Test func aPhotoThatJustLeftTheViewRefusesTheKeyword() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    let active = try #require(browser.shown.first)
    let gone = try #require(browser.shown.last { model.folderContents?.loadedItems[$0] == nil })
    try browser.move(gone, to: browser.day)
    model.selectItem(active)
    model.toggleItem(gone)
    await model.addKeywords("Boats")
    model.confirmKeywords(try #require(model.keywordsToConfirm))
    await model.keywordChange?.value
    #expect(model.keywordError == .itemsMoved)
    #expect(model.selection.itemIDs == [active])
    #expect(try browser.environment.photoKeywords.all().keywords.isEmpty)
}

@MainActor
@Test func onlyNewlySelectedPhotosAreRead() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = folder.ids
    let probe = BrowserReadProbe(base: folder.environment.catalogStore)
    model.environment?.catalogStore = probe
    func reads(_ change: () -> Void) async -> [[Int64]] {
        probe.resetItemReads()
        change()
        _ = await model.photosToKeyword.items()
        return probe.itemReadIDs.map { $0.sorted() }
    }
    #expect(await reads { model.selectItem(ids[0]) }.isEmpty, "it is loaded")
    #expect(await reads { model.extendSelection(to: ids[5]) } == [Array(ids[2...5])])
    #expect(await reads { model.extendSelection(to: ids[7]) } == [Array(ids[6...7])])
    #expect(await reads { model.extendSelection(to: ids[4]) }.isEmpty)
    // Selected again, it counts as it is then.
    #expect(await reads { model.extendSelection(to: ids[5]) } == [[ids[5]]])
}

@MainActor
@Test func from100PhotosOnIAmAskedFirst() async throws {
    for count in [99, 100] {
        let folder = try await LargeFolder(names: (0..<count).map { "\($0).jpg" })
        defer { folder.remove() }
        folder.model.loadItemsIfNeeded(ids: folder.ids)
        await waitUntil { folder.items.count == count }
        folder.model.selectAllItems(activating: nil)
        await folder.model.addKeywords("Boats, Sea")
        #expect((folder.model.keywordsToConfirm != nil) == (count == 100))
        #expect(try folder.counts() == (count == 100 ? [:] : ["Boats": 99, "Sea": 99]))
        if count == 100 {
            #expect(folder.model.keywordsToConfirm?.title == "Add 2 keywords to 100 photos and videos?")
        }
    }
}

@MainActor
@Test func tooManyPhotosForAKeywordAreRefused() async throws {
    let (model, probe) = try makeKeywordModel()
    let ids = (1...Int64(AppModel.labelLimit)).map { $0 + 1_000_000 }
    model.selection = MediaSelection(Set(ids), activeID: 1)
    await model.addKeywords("Boats")
    #expect(model.keywordError == .tooManyItems(100_001))
    #expect(model.keywordEntry.text == "Boats")
    await model.readKeywords(of: model.itemsForKeywords)
    #expect(probe.readCount == 0, "a read of millions would hold up the next selection")
    #expect(model.keywordTree != nil)
}

@MainActor
@Test func aPhotoWithAKeywordGetsAFingerprint() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selectItem(folder.ids[0])
    await folder.model.addKeywords("Boats")
    try #require(try folder.counts() == ["Boats": 1])
    func hasFingerprint(_ index: Int) -> Bool {
        (try? folder.environment.catalogStore.mediaItems(ids: [folder.ids[index]]).first)??.contentFingerprint != nil
    }
    await waitUntil { hasFingerprint(0) }
    #expect(hasFingerprint(0) && !hasFingerprint(1))
}

// MARK: - In the window

extension WindowTests {
    private func field(_ app: HostedApp) -> NSTextField? {
        app.views(NSTextField.self).first { $0.accessibilityLabel() == "Add Keywords" }
    }

    private func isInField(_ app: HostedApp) -> Bool {
        field(app)?.currentEditor().map { $0 === app.window.firstResponder } ?? false
    }

    /// Presses a key as macOS handles it: the menus first, then what has the keyboard.
    private func press(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow, _ model: AppModel
    ) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
        NSApplication.shared.setValue(event, forKey: "currentEvent")
        defer { NSApplication.shared.setValue(nil, forKey: "currentEvent") }
        for menu in [
            NSHostingMenu(rootView: SelectionMenuItems(model: model)),
            NSHostingMenu(rootView: GridMenuItems(model: model)),
            NSHostingMenu(rootView: KeywordMenuItems(model: model)),
        ] {
            menu.update()
            if menu.performKeyEquivalent(with: event) {
                return
            }
        }
        window.firstResponder?.keyDown(with: event)
    }

    @Test func iAddKeywordsWithoutTheMouse() async throws {
        let (model, _) = try makeKeywordModel()
        model.expandsKeywording = false
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        app.window.makeFirstResponder(try app.grid())
        try press("k", .command, in: app.window, model)
        try #require(model.showsRightPanel && model.expandsKeywording)
        await waitUntil { self.isInField(app) }
        await waitUntil { model.shownKeywords != nil }

        for letter in "rome" { try press(String(letter), in: app.window, model) }
        #expect(model.keywordEntry.text == "rome")
        await waitUntil { (try? app.panelTexts().contains("Italy > Rome")) == true }
        try await app.press(.returnKey)
        await waitUntil { (try? app.panelTexts().contains("Italy > Rome")) == true && model.keywordEntry.text == "" }
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Italy > Rome"]])
        #expect(isInField(app) && field(app)?.stringValue == "")

        // The next one, with the arrow keys.
        for letter in "fam" { try press(String(letter), in: app.window, model) }
        try await app.press(.down)
        #expect(model.keywordEntry.highlighted == 0)
        try await app.press(.returnKey)
        await waitUntil { model.shownKeywords?.entries?.count == 2 }
        #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [["Family", "Italy > Rome"]])
        #expect(isInField(app))
        try await app.press(.escape)
        #expect(app.window.firstResponder === (try app.grid()))
    }

    /// A message can be dismissed with Escape too, but not while I type.
    @Test func escapeLeavesTheFieldFirst() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { self.isInField(app) }
        model.sortError = .failed
        await app.settle()
        let escape = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: app.window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        app.window.sendEvent(escape)
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(model.sortError == .failed)
    }

    @Test func theKeyForTheFieldWorksWhileITypeButNotInOtherWindows() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        app.window.makeFirstResponder(try app.grid())
        let other = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        try press("k", .command, in: other, model)
        await app.settle()
        #expect(!isInField(app))
        let text = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        app.window.contentView?.addSubview(text)
        try #require(app.window.makeFirstResponder(text))
        try press("k", .command, in: app.window, model)
        #expect(isInField(app))
    }

    @Test func lettersBelongToTheTextWhileIType() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { self.isInField(app) }
        let selection = model.selection
        for letter in "gez/5" { try press(String(letter), in: app.window, model) }
        #expect(model.keywordEntry.text == "gez/5")
        #expect(model.loupe == nil && model.selection == selection)
    }

    /// What I typed while a keyword was being added isn't overwritten by the next letter.
    @Test func iCanTypeOnWhileAKeywordIsAdded() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordField()
        try #require(model.showsRightPanel)
        await waitUntil { self.isInField(app) }
        for letter in "RomeFa" { try press(String(letter), in: app.window, model) }
        model.keywordEntry.remove("Rome")
        await waitUntil { self.field(app)?.stringValue == "Fa" }
        try press("m", in: app.window, model)
        #expect(model.keywordEntry.text == "Fam")
    }

    @Test func voiceOverFindsWhatThePanelOffers() async throws {
        let model = try await makeFoodModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        func shows(_ texts: Set<String>) async throws {
            await waitUntil { (try? app.panelTexts().isSuperset(of: texts)) == true }
            #expect(try app.panelTexts().isSuperset(of: texts))
        }
        try #require(field(app) != nil)
        model.keywordEntry.text = "Boats, foo"
        try await shows(["Add Keywords", "New keyword Boats", "New keyword foo", "Italy > Food", "France > Food"])
        await model.addKeywords("Food")
        try await shows([KeywordText.question("Food"), "Italy > Food", "Cancel Picking Keywords"])
        // With the mouse or VoiceOver.
        let button = try #require(app.panelElements().first {
            $0.value(forKey: "accessibilityLabel") as? String == "France > Food"
        })
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await waitUntil { model.keywordQuestions == nil }
        await model.keywordChange?.value
        #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family", "France > Food"]])
        #expect(isInField(app))
        await model.addKeywords("Italy >")
        try await shows(["A name is missing next to “>”."])
        model.keywordError = .itemsMoved
        await app.settle()
        #expect(try app.buttons()["Dismiss Keyword Message"] != nil)
    }

    @Test func tooManyPhotosAreSaidInThePanel() async throws {
        let (model, _) = try makeKeywordModel()
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try #require(field(app) != nil)
        model.selection = MediaSelection(Set(1...Int64(AppModel.labelLimit + 1)), activeID: 1)
        await waitUntil { (try? app.panelTexts().contains(KeywordText.tooMany)) == true }
        #expect(try app.panelTexts().contains(KeywordText.tooMany))
    }
}
#endif

// Scenarios: "Files that chidori can't show get no keywords" in
// features/labeling/keywording-panel.feature, and those about files that can't get keywords
// in features/labeling/keyword-list.feature
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let unsupportedFile = "notes.xyz"
private let cantGetKeywords = "Files that chidori can't show can't get keywords."

@MainActor
private extension AppModel {
    func readMarks() async { await readKeywords(of: itemsForKeywords) }

    func mark(of path: String) throws -> KeywordMark? {
        keywordList.marks?.mark(of: try keywordID(path))
    }

    /// Saves the same file as another kind, as a check of the folder does. The window doesn't
    /// know it yet.
    func save(_ name: String, as kind: MediaKind) throws {
        let store = try #require(environment?.catalogStore)
        // Also those that the window hasn't loaded.
        let ids = try #require(folderContents?.snapshot.itemIDs)
        let item = try #require(try store.mediaItems(ids: ids).first { $0.displayName == name })
        let writer = try #require(store as? any CatalogWriter)
        try writer.upsertMediaItems([MediaItemDraft(
            volumeID: item.volumeID, folderID: item.folderID, kind: kind, path: item.path,
            metadata: kind == .photo ? .photo(PhotoMetadata(width: 10, height: 20)) : .unsupported,
            fileSize: item.fileSize, modifiedAt: item.modifiedAt, dateAdded: item.dateAdded
        )])
    }

    /// Gives the unsupported file a keyword that it has from when it was a photo.
    func giveUnsupportedFile(_ typed: String) throws {
        let item = try #require(folderContents?.items.first { $0.displayName == unsupportedFile })
        try save(unsupportedFile, as: .photo)
        let keywords = try #require(environment).photoKeywords
        let choices = try #require(try keywords.all().read(KeywordPath.list(in: typed)).choices)
        _ = try keywords.add(choices, to: [item])
        try save(unsupportedFile, as: .unsupported)
        #expect(try savedKeywords(of: [unsupportedFile]) == [[typed]])
    }
}

// MARK: - Photos and other files

@MainActor
@Test func onlyThePhotosOfAMixedSelectionGetTheKeyword() async throws {
    let (model, _) = try makeKeywordModel()
    model.showsRightPanel = true
    let selected = ["harbor.jpg", "sunset.jpg", unsupportedFile]
    try model.select(selected)
    await model.readMarks()
    await model.addKeywords("Boats")
    #expect(try model.savedKeywords(of: selected) == [["Boats"], ["Boats", "Family"], []])
    let message = "Added “Boats” to 2 photos and videos. 1 file was left out, because chidori can't show it."
    #expect(model.keywordNotice == KeywordNotice(kind: .problem, text: message), "also with the panel, which doesn't say it")
    #expect(model.spokenText?.text.hasPrefix("Problem: \(message.dropLast())") == true)

    // Adding ended in a check mark, so nothing is left to add.
    await model.readMarks()
    #expect(try model.mark(of: "Boats") == .onAll)
    #expect(try model.mark(of: "Family") == .onSome)
    #expect(model.shownKeywords?.entries?.map(\.count) == [2, 1])
    await model.addKeywords("Boats")
    #expect(model.undoReport?.text
        == "Nothing changed, because all of them already have “Boats”. 1 file was left out, because chidori can't show it.")
    #expect(model.undoReport?.kind == .problem, "as when something changed or was undone")
}

@MainActor
@Test func theMarkOfAMixedSelectionAddsAndThenRemovesAKeyword() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    try model.giveUnsupportedFile("Family")
    let selected = ["harbor.jpg", "sunset.jpg", unsupportedFile]
    try model.select(selected)
    await model.readMarks()
    let family = try model.keywordID("Family")
    #expect(model.keywordList.marks?.text(of: family) == "On 1 of 2 photos and videos")
    model.toggleKeyword(family)
    await model.newestChange?.value
    await model.readMarks()
    #expect(try model.savedKeywords(of: selected) == [["Family"], ["Family"], ["Family"]])
    #expect(try model.mark(of: "Family") == .onAll)
    // Also from the file that couldn't have got it.
    model.toggleKeyword(family)
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: selected) == [[], [], []])
    #expect(model.spokenText?.text == "Removed “Family” from 3 files")
}

@MainActor
@Test func shiftKAddsAndThenRemovesAKeywordOfAMixedSelection() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    model.chooseKeyword(.existing(try model.keywordID("Family")))
    let selected = ["harbor.jpg", "sunset.jpg", unsupportedFile]
    try model.select(selected)
    model.toggleChosenKeyword()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: selected) == [["Family"], ["Family"], []])
    model.toggleChosenKeyword()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: selected) == [[], [], []])
    #expect(model.spokenText?.text == "Removed “Family” from 2 photos and videos", "the other file didn't have it")
}

/// The question names what happens, and not how much is selected.
@MainActor
@Test func theQuestionBeforeManyFilesSaysHowManyKeywordsCannotReach() async throws {
    let folder = try await LargeFolder(names: ["1.jpg", "2.jpg", "3.jpg", "4.jpg", "5.nef", "6.nef"])
    defer { folder.remove() }
    let model = folder.model
    model.selectAllItems(activating: nil)
    await model.addKeywords("Boats")
    let question = try #require(model.keywordsToConfirm)
    #expect(question.title == "Add “Boats” to 4 photos and videos?")
    #expect(question.message == "They keep the keywords they have now. 2 files are left out, because chidori can't show them.")
    model.keywordsToConfirm = nil
    model.confirmKeywords(question)
    await model.newestChange?.value
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    #expect(try ids.map(model.savedKeywords) == Array(repeating: ["Boats"], count: 4) + [[], []])
    #expect(model.keywordNotice?.text
        == "Added “Boats” to 4 photos and videos. 2 files were left out, because chidori can't show them.")

    // The other files are selected too, although they don't have it.
    model.changeSelectedKeyword(.remove(try model.keywordID("Boats")))
    await model.newestChange?.value
    #expect(model.keywordsToConfirm?.title == "Remove “Boats” from 6 files?")
}

// MARK: - Only such files

/// With the panel hidden, only a message can say why a key did nothing.
@MainActor
@Test(arguments: [false, true])
func noKeyAddsAKeywordToAnUnsupportedFile(showsPanel: Bool) async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    let family = try model.keywordID("Family")
    model.chooseKeyword(.existing(family))
    model.showsRightPanel = showsPanel
    try model.select([unsupportedFile])
    if showsPanel { await model.readMarks() }
    let before = try #require(model.environment).photoKeywords.all()
    for change in [
        { model.toggleChosenKeyword() },
        { model.changeSelectedKeyword(.add([.existing(family)])) },
        { model.keywordEntry.text = "Italy > Boats"; model.takeKeywordText() },
        { if showsPanel { model.toggleKeyword(family) } else { model.toggleChosenKeyword() } },
    ] {
        model.keywordError = nil
        change()
        await model.newestChange?.value
        #expect(model.keywordError?.userMessage.hasSuffix(" wasn't added. \(cantGetKeywords)") == true)
        #expect(model.spokenText?.text == (model.keywordError?.userMessage).map { "Problem: \($0)" })
    }
    #expect(try model.savedKeywords(of: [unsupportedFile]) == [[]])
    #expect(try model.environment?.photoKeywords.all() == before)
    // A color label is something else.
    await model.setSelectedItemLabel(.red)
    #expect(model.folderContents?.items.first { $0.displayName == unsupportedFile }?.colorLabel == .red)
}

@MainActor
@Test func aKeywordThatAnUnsupportedFileStillHasCanBeRemoved() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    try model.giveUnsupportedFile("Family")
    let family = try model.keywordID("Family")
    try model.select([unsupportedFile])
    await model.readMarks()
    #expect(try model.mark(of: "Family") == .onAll)
    model.toggleKeyword(family)
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: [unsupportedFile]) == [[]])
    #expect(model.spokenText?.text == "Removed “Family” from 1 file")
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: [unsupportedFile]) == [["Family"]])
    #expect(model.undoReport?.text == "Undid “Remove Keyword” for 1 file.")
    await model.takeBack(.redo).value
    #expect(model.undoReport?.text == "Redid “Remove Keyword” for 1 file.")
    await model.takeBack(.undo).value

    // Beside a photo that lacks it, it is in the panel too.
    try model.select(["harbor.jpg", unsupportedFile])
    await model.readMarks()
    let entry = try #require(model.shownKeywords?.entries?.first)
    #expect(entry.count == 0)
    #expect(try model.mark(of: "Family") == .onNone)
    #expect(try model.mark(of: "Italy") == .onNone)
    model.changeSelectedKeyword(.remove(entry.id))
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: [unsupportedFile]) == [[]])
}

/// A keyword inside another one, which only the unsupported file has.
@MainActor
@Test func theMarksOfPhotosIgnoreWhatIsInsideAKeywordOfOtherFiles() async throws {
    let (model, _) = try makeKeywordModel()
    await model.readKeywordTree()
    try model.giveUnsupportedFile("Italy > Rome")
    try model.select(["harbor.jpg", unsupportedFile])
    await model.readMarks()
    #expect(try model.mark(of: "Italy") == .onNone)
    try model.select([unsupportedFile])
    await model.readMarks()
    #expect(try model.mark(of: "Italy") == .onlyInside)
}

/// Several such files, of which nobody saw any. Without the panel, only their details, which
/// are read when they are selected, tell what they are.
@MainActor
@Test(arguments: [false, true])
func unsupportedFilesThatINeverScrolledToGetNoKeyword(showsPanel: Bool) async throws {
    let folder = try await LargeFolder(names: (1...6).map { "\($0).nef" })
    defer { folder.remove() }
    let model = folder.model
    model.showsRightPanel = showsPanel
    model.selectAllItems(activating: nil)
    if showsPanel { await model.readMarks() }
    #expect(model.cannotGetKeywords == showsPanel, "the window has loaded only two of them")
    await model.addKeywords("Boats")
    #expect(model.keywordsToConfirm == nil, "there is nothing to ask")
    #expect(model.keywordError?.userMessage.hasSuffix(cantGetKeywords) == true)
    #expect(model.keywordEntry.text == "Boats")
    #expect(try folder.environment.photoKeywords.all().keywords.isEmpty)
}

/// The window can be behind the catalog, which decides as it is now. Too many to change without
/// a question, but nothing is asked about files that the window would leave out.
@MainActor
@Test(arguments: [false, true])
func aFileThatTheWindowStillTakesForUnsupportedGetsTheKeyword(showsPanel: Bool) async throws {
    let folder = try await LargeFolder(names: (1...6).map { "\($0).nef" })
    defer { folder.remove() }
    let model = folder.model
    model.showsRightPanel = showsPanel
    model.selectAllItems(activating: nil)
    if showsPanel { await model.readMarks() }
    try model.save("1.nef", as: .photo)
    await model.addKeywords("Boats")
    #expect(model.keywordsToConfirm == nil)
    #expect(model.keywordError == nil)
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    #expect(try ids.map(model.savedKeywords) == [["Boats"], [], [], [], [], []])
    #expect(model.keywordNotice?.text
        == "Added “Boats” to 1 photo or video. 5 files were left out, because chidori can't show them.")
}

/// The panel has read what they are by now, but the window still has the details of photos.
@MainActor
@Test func nothingIsAskedOnceThePanelKnowsThatNoFileCanGetAKeyword() async throws {
    let names = (1...6).map { "\($0).jpg" }
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.showsRightPanel = true
    model.selectAllItems(activating: nil)
    for name in names { try model.save(name, as: .unsupported) }
    await model.readMarks()
    try #require(model.cannotGetKeywords)
    await model.addKeywords("Boats")
    #expect(model.keywordsToConfirm == nil)
    #expect(model.keywordError?.userMessage == "“Boats” wasn't added. \(cantGetKeywords)")
}

/// That another file can't get keywords says nothing about the photos the change is for. They
/// are too many to change without the question, which would now be about other files.
@MainActor
@Test func selectingAnUnsupportedFileDoesNotSkipTheQuestionAboutThePhotosBefore() async throws {
    let folder = try await LargeFolder(names: ["0.nef"] + (1...6).map { "\($0).jpg" })
    defer { folder.remove() }
    let model = folder.model
    let other = try #require(folder.item(named: "0.nef")).id
    model.selectAllItems(activating: nil)
    model.toggleItem(other)
    try #require(model.selection.count == 6)
    model.keywordEntry.text = "Boats"
    model.takeKeywordText()
    model.selectItem(other)
    try #require(model.cannotGetKeywords)
    await model.newestChange?.value
    #expect(model.keywordError == .notAdded(["Boats"], .selectionChanged))
    #expect(try folder.environment.photoKeywords.all().keywords.isEmpty)
}

/// Without a question, too, and whatever adds the keyword.
@MainActor
@Test(arguments: [false, true])
func everyKeyAsksTheCatalogWhetherAFileCanGetAKeyword(showsPanel: Bool) async throws {
    for number in 0..<4 {
        let (model, _) = try makeKeywordModel()
        await model.readKeywordTree()
        let family = try model.keywordID("Family")
        model.chooseKeyword(.existing(family))
        model.recentKeywordIDs = [family]
        model.showsRightPanel = showsPanel
        try model.select([unsupportedFile])
        await model.readMarks()
        try #require(model.cannotGetKeywords)
        try model.save(unsupportedFile, as: .photo)
        switch number {
        case 0: model.toggleChosenKeyword()
        case 1: model.addRecentKeyword(try #require(model.recentKeywords.first))
        case 2: model.toggleKeyword(family)
        default:
            model.keywordEntry.text = "Family"
            model.takeKeywordText()
        }
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: [unsupportedFile]) == [["Family"]], "\(number)")
        #expect(model.keywordError == nil, "\(number)")
    }
}

/// Only the panel reads again what the selected files are.
@MainActor
@Test func whatThePanelReadDoesNotCountOnceItIsHidden() async throws {
    let (model, _) = try makeKeywordModel()
    model.showsRightPanel = true
    try model.select([unsupportedFile])
    await model.readMarks()
    try #require(model.cannotGetKeywords)
    model.toggleRightPanel()
    try model.save(unsupportedFile, as: .photo)
    await model.refreshLibrary()
    await model.addKeywords("Boats")
    #expect(try model.savedKeywords(of: [unsupportedFile]) == [["Boats"]])
}

/// "Photos and videos" would be wrong for them.
@Test func theTextsAboutKeywordsOfOnlyUnsupportedFilesCallThemFiles() throws {
    let rome = Keyword(id: 1, parentID: nil, name: try KeywordName("Rome"))
    let tree = try KeywordTree([rome])
    let two = SelectionKeywords(itemIDs: [1, 2], counts: .init(otherCount: 2, onOthers: [1: 1]), tree: tree)
    #expect(KeywordText.keywords(of: two) == "Keywords of 2 files")
    #expect(two.entries?.map { KeywordText.spoken($0, in: two) } == ["Rome, on 1 of 2 files"])
    let marks = KeywordMarks(photoCount: 2, canAdd: false, counts: [1: 1], tree: tree)
    #expect(marks.text(of: 1) == "On 1 of 2 files")
    #expect(!marks.canChange(1), "a dash adds")
    #expect(KeywordMarks(photoCount: 1, canAdd: false, counts: [1: 1], tree: tree).canChange(1))

    let mixed = SelectionKeywords(
        itemIDs: [1, 2, 3], counts: .init(photoCount: 1, otherCount: 2, onOthers: [1: 2]), tree: tree)
    #expect(KeywordText.keywords(of: mixed) == "Keywords of 1 photo or video. 2 other files can't get any.")
    let entry = try #require(mixed.entries?.first)
    #expect(KeywordText.complete(entry, mixed.total) == "Add Rome")
    #expect(KeywordText.share(entry.count, of: mixed.total) == "Only on other files")
}

/// The window still shows it as a photo.
@MainActor
@Test func aPhotoThatCannotBeShownAnymoreGetsNoKeyword() async throws {
    let (model, _) = try makeKeywordModel()
    try model.select(["harbor.jpg"])
    try model.save("harbor.jpg", as: .unsupported)
    await model.addKeywords("Boats")
    #expect(model.keywordError?.userMessage == "“Boats” wasn't added. \(cantGetKeywords)")
    #expect(model.keywordEntry.text == "Boats")
    #expect(try model.savedKeywords(of: ["harbor.jpg"]) == [[]])
    #expect(try model.environment?.photoKeywords.all().keywords.contains { $0.name.text == "Boats" } == false)
    // Now the window knows.
    #expect(model.folderContents?.items.first { $0.displayName == "harbor.jpg" }?.kind == .unsupported)
}

// MARK: - In the window

@MainActor
private extension HostedApp {
    /// The buttons of the panel with this name. A keyword of the selection has the name of its
    /// mark, but is no button.
    func panelButton(_ name: String) throws -> (isOn: Bool, help: String?) {
        let button = try #require(panelElements().first {
            $0.value(forKey: "accessibilityLabel") as? String == name
                && $0.value(forKey: "accessibilityRole") as? String == "AXButton"
        }, "\(name)")
        return (button.value(forKey: "accessibilityEnabled") as? Bool == true,
                button.value(forKey: "accessibilityHelp") as? String)
    }
}

private let addingButtons = ["Add Family", "Add or Remove Family", "Italy"]

extension WindowTests {
    private func openPanel() async throws -> (AppModel, HostedApp) {
        let (model, _) = try makeKeywordModel()
        await model.readKeywordTree()
        let family = try model.keywordID("Family")
        model.chooseKeyword(.existing(family))
        model.recentKeywordIDs = [family]
        model.showsRightPanel = true
        model.expandsKeywordList = true
        return (model, await HostedApp(model, size: NSSize(width: 1_200, height: 1_000)))
    }

    /// Returns once the panel has read the keywords of the selection and shows them.
    private func showKeywords(of model: AppModel, in app: HostedApp) async {
        await waitUntil { model.shownKeywords != nil && model.selectionKeywordsRevision == model.keywordRevision }
        await app.settle()
    }

    @Test func thePanelIsOffWhileOnlyAnUnsupportedFileCannotGetKeywords() async throws {
        let (model, app) = try await openPanel()
        defer { app.close() }
        try await app.select(unsupportedFile)
        await showKeywords(of: model, in: app)
        try #require(app.keywordField?.isEnabled == false)
        #expect(app.keywordField?.toolTip == cantGetKeywords)
        #expect(try app.panelTexts().contains(cantGetKeywords))
        for name in addingButtons {
            let button = try app.panelButton(name)
            #expect(!button.isOn, "\(name)")
            #expect(button.help == cantGetKeywords, "\(name)")
        }
        let menu = NSHostingMenu(rootView: KeywordContextMenu(model: model, keywordID: try model.keywordID("Italy")))
        menu.update()
        #expect(menu.items.first { $0.title == "Add “Italy”" }?.isEnabled == false)
        // The keyboard stays with the photos, because the field can't take it.
        app.window.makeFirstResponder(try app.grid())
        try app.pressAnywhere("k", .command)
        await app.settle()
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(model.spokenText?.text == cantGetKeywords)

        // Choosing a keyword for Shift-K changes no file.
        #expect(try app.panelButton("Choose Keyword for Shift-K").isOn)
        try app.pressAnywhere("k", [.option, .shift, .command])
        await waitUntil { app.keywordFieldNamed(KeywordText.chooseFieldName)?.isEnabled == true }
        await app.settle()
        try #require(app.keywordFieldNamed(KeywordText.chooseFieldName)?.currentEditor() != nil, "it keeps the keyboard")
        for letter in "ita" { try app.pressAnywhere(String(letter)) }
        #expect(model.keywordEntry.text == "ita")
        try await app.press(.escape)
        await waitUntil { app.keywordField?.isEnabled == false }
        #expect(app.keywordField?.isEnabled == false)

        try await app.select("harbor.jpg")
        await waitUntil { app.keywordField?.isEnabled == true && (try? app.panelButton("Italy").isOn) == true }
        #expect(app.keywordField?.isEnabled == true)
        #expect(try !app.panelTexts().contains(cantGetKeywords))
        for name in addingButtons { #expect(try app.panelButton(name).isOn, "\(name)") }
    }

    @Test func thePanelSaysHowManyFilesCannotGetKeywords() async throws {
        let (model, app) = try await openPanel()
        defer { app.close() }
        try model.select(["harbor.jpg", "sunset.jpg", unsupportedFile])
        let line = "Keywords of 2 photos and videos. 1 other file can't get any."
        await showKeywords(of: model, in: app)
        try #require(try app.panelTexts().isSuperset(of: [line, "Family, on 1 of 2 photos and videos"]))
        try app.pressPanelButton("Add Family to All 2")
        await model.newestChange?.value
        await waitUntil { (try? app.panelTexts().contains("Family, on all 2 photos and videos")) == true }
        #expect(try app.panelTexts().contains("Family, on all 2 photos and videos"))
        #expect(try !app.panelTexts().contains("Add Family to All 2"))
        #expect(try app.buttons().keys.contains("Dismiss Keyword Change Message"))
    }

    @Test func aKeywordOnlyOnTheUnsupportedFileCanBeRemovedInThePanel() async throws {
        let (model, app) = try await openPanel()
        defer { app.close() }
        try model.giveUnsupportedFile("Family")
        try model.select(["harbor.jpg", unsupportedFile])
        let text = "Family, only on files that chidori can't show"
        await showKeywords(of: model, in: app)
        try #require(try app.panelTexts().contains(text))
        // What is seen says the same. It has a line of its own below the name, and room there.
        let row = try #require(try app.panelElements().first { $0.value(forKey: "accessibilityLabel") as? String == text })
        let frame = try #require(row.value(forKey: "accessibilityFrame") as? NSRect)
        let shown = try #require(KeywordText.share(0, of: 1)) as NSString
        let size = shown.size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .callout)])
        let name = ("Family" as NSString).size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .body)])
        #expect(size.width <= frame.width && frame.width < RightPanel.width, "\(size) in \(frame)")
        #expect(frame.height >= (size.height + name.height).rounded(.down), "\(size) in \(frame)")
        try app.pressPanelButton("Remove Family")
        await model.newestChange?.value
        #expect(try model.savedKeywords(of: [unsupportedFile]) == [[]])
    }

    /// One of two such files still has a keyword, so there would be a plus button.
    @Test func onlyRemovingAKeywordIsOnForUnsupportedFiles() async throws {
        let folder = try await LargeFolder(names: ["1.nef", "2.nef"])
        defer { folder.remove() }
        let model = folder.model
        try model.save("1.nef", as: .photo)
        let boats = KeywordChoice.new(KeywordPath(try KeywordName("Boats")), inside: nil)
        _ = try folder.environment.photoKeywords.add([boats], to: Array(folder.items.prefix(1)))
        try model.save("1.nef", as: .unsupported)
        model.showsRightPanel = true
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.selectAllItems(activating: nil)
        await showKeywords(of: model, in: app)
        #expect(try app.panelTexts().isSuperset(of: ["Keywords of 2 files", "Boats, on 1 of 2 files"]))
        let plus = try app.panelButton("Add Boats to All 2")
        #expect(!plus.isOn && plus.help == cantGetKeywords)
        #expect(try app.panelButton("Remove Boats").isOn)
        try app.pressPanelButton("Remove Boats")
        await model.newestChange?.value
        #expect(try folder.environment.photoKeywords.counts(ofSelection: Set(folder.items.map(\.id))).onAll.isEmpty)
    }

    /// The window learns only from the refusal that it isn't a photo anymore.
    @Test func theKeywordFieldIsOffAfterARefusal() async throws {
        let (model, app) = try await openPanel()
        defer { app.close() }
        try await app.select("harbor.jpg")
        await showKeywords(of: model, in: app)
        try model.save("harbor.jpg", as: .unsupported)
        await model.addKeywords("Boats")
        await showKeywords(of: model, in: app)
        #expect(app.keywordField?.isEnabled == false)
        #expect(app.keywordField?.stringValue == "Boats")
    }

    /// The panel read that it is unsupported, and nothing told the window that it no longer is.
    @Test func aKeyTurnsThePanelOnAgainOnceTheFileCanGetKeywords() async throws {
        for (key, modifiers, saved) in [("1", NSEvent.ModifierFlags.option, ["Family"]), ("k", .command, [])] {
            let (model, app) = try await openPanel()
            defer { app.close() }
            try await app.select(unsupportedFile)
            await showKeywords(of: model, in: app)
            try #require(app.keywordField?.isEnabled == false)
            app.window.makeFirstResponder(try app.grid())
            try model.save(unsupportedFile, as: .photo)
            try app.pressAnywhere(key, modifiers)
            await model.newestChange?.value
            try #require(try model.savedKeywords(of: [unsupportedFile]) == [saved])
            await waitUntil { app.keywordField?.isEnabled == true }
            #expect(app.keywordField?.isEnabled == true, "\(key)")
            #expect(try app.panelButton("Italy").isOn, "\(key)")
        }
    }

    /// Something else than the user can find out that the file can't be shown.
    @Test func theKeywordFieldGoesOffWhileIType() async throws {
        let (model, app) = try await openPanel()
        defer { app.close() }
        try await app.select("harbor.jpg")
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField && model.shownKeywords != nil }
        for letter in "boa" { try app.pressAnywhere(String(letter)) }
        try #require(app.isInKeywordField)
        try model.save("harbor.jpg", as: .unsupported)
        await model.refreshLibrary()
        model.keywordRevision += 1
        await showKeywords(of: model, in: app)
        try #require(app.keywordField?.isEnabled == false)
        await waitUntil { app.window.firstResponder === (try? app.grid()) }
        #expect(app.window.firstResponder === (try app.grid()))
        #expect(model.keywordEntry.text == "boa")
        #expect(try app.panelTexts().isDisjoint(with: ["New keyword boa"]))
    }
}
#endif

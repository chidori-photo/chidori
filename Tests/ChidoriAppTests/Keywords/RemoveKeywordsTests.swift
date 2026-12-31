// Scenarios: features/labeling/keywording-panel.feature
#if DEBUG
import AppKit
import Testing
import ChidoriDomain
@testable import ChidoriServices
@testable import ChidoriApp

private let photos = ["beach.jpg", "sunset.jpg", "harbor.jpg"]

/// Beach has Rome and Family, sunset only Family, and harbor nothing.
@MainActor
private func makeSelection() async throws -> AppModel {
    let (model, _) = try makeKeywordModel()
    try model.select(photos)
    await model.readKeywords(of: model.itemsForKeywords)
    return model
}

@MainActor
private extension AppModel {
    func entry(_ path: String) throws -> SelectionKeywords.Entry {
        try #require(shownKeywords?.entries?.first { $0.path == path })
    }

    func change(_ edit: KeywordEdit) async {
        changeSelectedKeyword(edit)
        await newestChange?.value
        await readKeywords(of: itemsForKeywords)
    }
}

@MainActor
@Test func aKeywordIsRemovedFromTheWholeSelection() async throws {
    let model = try await makeSelection()
    await model.change(.remove(try model.entry("Family").id))
    #expect(try model.savedKeywords(of: photos + ["forest.jpg"]) == [["Italy > Rome"], [], [], ["Family"]])
    #expect(model.spokenText?.text == "Removed “Family” from 2 photos and videos")
    #expect(model.shownKeywords?.entries?.map(\.path) == ["Italy > Rome"])
    await model.change(.remove(try model.entry("Italy > Rome").id))
    #expect(try model.savedKeywords(of: photos) == [[], [], []])
    #expect(try model.environment?.photoKeywords.all().suggestions(for: "Rome").count == 1, "the keyword still exists")
    await model.takeBack(.undo).value
    #expect(try model.savedKeywords(of: photos) == [["Italy > Rome"], [], []])
}

@MainActor
@Test func aKeywordThatSomeHaveGoesToAll() async throws {
    let model = try await makeSelection()
    await model.change(.add([.existing(try model.entry("Italy > Rome").id)]))
    #expect(try model.savedKeywords(of: photos)
        == [["Family", "Italy > Rome"], ["Family", "Italy > Rome"], ["Italy > Rome"]])
    #expect(try model.entry("Italy > Rome").count == 3)
}

@MainActor
@Test func removingFromAPhotoThatChangedIsRefused() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    // A photo with a keyword would go missing, and then it is still the one I selected.
    model.selectItem(ids[1])
    await model.addKeywords("Boats")
    model.selectAllItems(activating: nil)
    let keyword = try #require(try folder.environment.photoKeywords.all().keywords.first)
    folder.fileSystem.setListing(
        [LargeFolder.file("a.jpg", modifiedAt: 9_000), LargeFolder.file("b.jpg")], at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    await model.readKeywords(of: model.itemsForKeywords)
    model.changeSelectedKeyword(.remove(keyword.id))
    await model.newestChange?.value
    #expect(model.keywordError == .notRemoved(["Boats"], .itemsMoved))
    #expect(model.keywordError?.userMessage.hasPrefix("“Boats” wasn't removed. Some of") == true)
    #expect(try folder.environment.photoKeywords.counts(ofSelection: Set(ids)).onAll == [keyword.id: 1])
}

/// Neither message may hide the other, and none of them came from the field.
@MainActor
@Test func everythingThatWasRefusedIsNamed() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[1])
    await model.addKeywords("Boats")
    model.selectAllItems(activating: nil)
    let keyword = try #require(try folder.environment.photoKeywords.all().keywords.first)
    folder.fileSystem.setListing(
        [LargeFolder.file("a.jpg", modifiedAt: 9_000), LargeFolder.file("b.jpg")], at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    model.keywordEntry.text = "Sea"
    model.takeKeywordText()
    // The plus and the minus button.
    model.changeSelectedKeyword(.add([.existing(keyword.id)]))
    model.changeSelectedKeyword(.remove(keyword.id))
    await model.newestChange?.value
    #expect(model.keywordError == .notChanged(added: ["Sea", "Boats"], removed: ["Boats"], .itemsMoved))
    #expect(model.keywordError?.userMessage.hasPrefix(
        "“Sea” and “Boats” weren't added. “Boats” wasn't removed. Some of") == true)
    #expect(model.keywordEntry.text == "Sea")
}

/// As for a keyword that I add.
@MainActor
@Test func removingFromManyPhotosEndsWhenOthersAreSelected() async throws {
    let folder = try await LargeFolder(names: ["a.jpg", "b.jpg", "c.jpg"])
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    await model.addKeywords("Boats")
    model.selectAllItems(activating: nil)
    await model.readKeywords(of: model.itemsForKeywords)
    let keyword = try #require(model.shownKeywords?.entries?.first)
    model.changeSelectedKeyword(.remove(keyword.id))
    model.selectItem(ids[0])
    await model.newestChange?.value
    #expect(model.keywordsToConfirm == nil)
    #expect(model.keywordError == .notRemoved(["Boats"], .selectionChanged))
    #expect(try model.savedKeywords(ofItem: ids[0]) == ["Boats"])
}

@MainActor
@Test func removingFromManyPhotosIsConfirmedFirst() async throws {
    let folder = try await LargeFolder(names: (0..<100).map { "\($0).jpg" })
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    let keywords = folder.environment.photoKeywords
    let change = try keywords.add(
        [.new(KeywordPath(KeywordName("Boats")), inside: nil)],
        to: folder.environment.catalogStore.mediaItems(ids: ids))
    let keyword = try #require(change.newKeywords.first)
    model.selectAllItems(activating: nil)
    await model.readKeywords(of: model.itemsForKeywords)
    model.changeSelectedKeyword(.remove(keyword.id))
    await model.newestChange?.value
    let question = try #require(model.keywordsToConfirm)
    #expect(question.title == "Remove “Boats” from 100 photos and videos?")
    #expect(question.button == "Remove Keyword")
    #expect(try keywords.counts(ofSelection: Set(ids)).onAll == [keyword.id: 100])
    model.confirmKeywords(question)
    await model.newestChange?.value
    #expect(try keywords.counts(ofSelection: Set(ids)).onAll.isEmpty)
    // A photo that loses a keyword needs no fingerprint for it.
    await folder.environment.indexer.waitForFingerprints()
    #expect(try folder.environment.catalogStore.mediaItems(ids: ids).allSatisfy { $0.contentFingerprint == nil })
}

/// A key held down for too long mustn't take away several.
@MainActor
@Test func theDeleteKeyRemovesOnlyTheKeywordThatIChose() async throws {
    let model = try await makeSelection()
    #expect(!model.removeHighlightedKeyword(), "none is chosen")
    #expect(model.moveInKeywordOptions(forward: true))
    #expect(model.moveInKeywordOptions(forward: true))
    #expect(model.spokenText?.text == "Italy > Rome, on 1 of 3 photos and videos")
    #expect(model.removeHighlightedKeyword())
    #expect(!model.removeHighlightedKeyword())
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: photos) == [["Family"], ["Family"], []])
}

/// The field keeps the keyboard, for example when a refresh deselects a photo.
@MainActor
@Test func theChosenKeywordIsNotForOtherPhotos() async throws {
    let model = try await makeSelection()
    try #require(model.moveInKeywordOptions(forward: true))
    // A refresh that finds nothing new isn't another selection.
    model.updateSelection(from: model.folderContents?.snapshot.itemIDs ?? [])
    #expect(model.highlightedKeyword?.path == "Family")
    try model.select(["forest.jpg"])
    await model.readKeywords(of: model.itemsForKeywords)
    try #require(try model.entry("Family").count == 1)
    #expect(model.highlightedKeyword == nil)
    #expect(!model.removeHighlightedKeyword())
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: ["forest.jpg"]) == [["Family"]])
}

/// Otherwise Return would add a keyword of the selection instead of the text.
@MainActor
@Test func theArrowKeysLeaveTheKeywordsAloneWhileIType() async throws {
    let model = try await makeSelection()
    model.keywordEntry.text = "Boats"
    try #require(model.keywordSuggestions?.options.isEmpty == true)
    #expect(!model.moveInKeywordOptions(forward: true), "the key moves in the text")
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: photos) == [["Boats", "Family", "Italy > Rome"], ["Boats", "Family"], ["Boats"]])
}

@MainActor
@Test func returnGivesTheChosenKeywordToAll() async throws {
    let model = try await makeSelection()
    _ = model.moveInKeywordOptions(forward: true)
    model.takeKeywordText()
    await model.newestChange?.value
    #expect(try model.savedKeywords(of: photos) == [["Family", "Italy > Rome"], ["Family"], ["Family"]])
    // Typing something else is about that text again.
    model.keywordEntry.text = "Boats"
    #expect(model.highlightedKeyword == nil)
}

extension WindowTests {
    @Test func iRemoveAKeywordWithTheKeyboardOrItsButton() async throws {
        let (model, _) = try makeKeywordModel()
        try model.select(photos)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField && model.shownKeywords?.entries?.count == 2 }
        try await app.press(.down)
        try #require(model.highlightedKeyword?.path == "Family")
        // Another view has the keyboard, and the photos can be others when I am back.
        app.window.makeFirstResponder(try app.grid())
        #expect(model.highlightedKeyword == nil)
        model.goToKeywordField()
        try await app.press(.down)
        try await app.press(.delete)
        await waitUntil { model.shownKeywords?.entries?.map(\.path) == ["Italy > Rome"] }
        #expect(try model.savedKeywords(of: photos) == [["Italy > Rome"], [], []])

        await app.settle()
        func press(_ name: String) throws {
            let button = try #require(app.panelElements().first {
                $0.value(forKey: "accessibilityLabel") as? String == name
            }, "\(name)")
            _ = button.perform(NSSelectorFromString("accessibilityPerformPress"))
        }
        try press("Add Italy > Rome to All 3")
        await waitUntil { model.shownKeywords?.entries?.first?.count == 3 }
        await app.settle()
        #expect(try !app.panelTexts().contains("Add Italy > Rome to All 3"), "all have it")
        try press("Remove Italy > Rome")
        await waitUntil { model.shownKeywords?.entries?.isEmpty == true }
        #expect(try model.savedKeywords(of: photos) == [[], [], []])
    }
}
#endif

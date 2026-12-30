// Scenarios: features/labeling/undo.feature (@ui)
import Foundation
import SQLite3
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@MainActor
private extension ShuffledBrowser {
    /// Trip in the order of its names, with the details of the first `count` photos.
    static func opened(loading count: Int = 4) async throws -> ShuffledBrowser {
        let browser = try await ShuffledBrowser(order: .filename)
        await browser.load(Array(browser.shown.prefix(count)))
        return browser
    }

    func load(_ ids: [Int64]) async {
        model.loadItemsIfNeeded(ids: ids)
        await waitUntil { ids.allSatisfy { self.model.folderContents?.loadedItems[$0] != nil } }
    }

    func select(_ ids: [Int64]) {
        model.selection = MediaSelection(Set(ids), activeID: ids[0])
    }

    /// The labels in the catalog.
    func savedLabels(_ ids: some Collection<Int64>) throws -> [ChidoriDomain.Label?] {
        try ids.map { try item($0).colorLabel }
    }

    /// The labels that the grid, the filmstrip and the label menu show.
    func shownLabels(_ ids: some Collection<Int64>) -> [ChidoriDomain.Label?] {
        ids.map { model.folderContents?.loadedItems[$0]?.colorLabel }
    }

    /// Makes every later change of a label fail, or only that of one photo, or work again.
    func setLabelsFail(_ fail: Bool, of itemID: Int64? = nil) throws {
        var database: OpaquePointer?
        let path = directory.appendingPathComponent("Chidori/catalog.sqlite").path
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        // A fingerprint may be written at the same time.
        sqlite3_busy_timeout(database, 60_000)
        try #require(sqlite3_exec(database, fail
            ? "CREATE TRIGGER test_failure BEFORE UPDATE OF color_label ON media_items WHEN \(itemID.map { "OLD.id = \($0)" } ?? "1") BEGIN SELECT RAISE(ABORT, 'test'); END"
            : "DROP TRIGGER test_failure", nil, nil, nil) == SQLITE_OK)
    }
}

@Test(arguments: [
    (UndoHistory.Action.setLabel(.red), "Set Red Label"), (.removeLabel, "Remove Label"),
    (.addKeywords(count: 1), "Add Keyword"), (.addKeywords(count: 3), "Add Keywords"),
    (.moveKeywords(count: 1), "Move Keyword"), (.moveKeywords(count: 2), "Move Keywords"),
    (.removeKeyword, "Remove Keyword"), (.renameKeyword, "Rename Keyword"), (.deleteKeyword, "Delete Keyword"),
])
func theMenuNamesEachChange(action: UndoHistory.Action, name: String) {
    #expect(UndoText.name(action, labels: .colors) == name)
}

@Test(arguments: [
    (0, "Couldn't undo “Move Keyword”."), (2, "Undid “Move Keyword” for 2 photos and videos."),
])
func aKeywordThatCannotGoBackIsNamed(photoCount: Int64, start: String) throws {
    let photos = (0..<photoCount).map {
        KeywordChange.Photo(itemID: $0, fileSize: 1, modifiedAt: 1, keywordIDs: [1])
    }
    var history = UndoHistory()
    history.record(.moveKeywords(count: 1), .keywords(KeywordChange(
        .added, moves: [.init(keywordID: 1, before: nil, after: 2)], matchCount: 0)))
    let japan = try KeywordName("Japan")
    let result = try #require(history.undo { _ in
        UndoneChange(change: .keywords(KeywordChange(.removed, photos: photos, matchCount: 0)), leftOutCount: 0, notMoved: [japan])
    })
    #expect(UndoText.report(result, .undo, labels: .colors)
        == "\(start) “Japan” stays where it is, because its former place is taken, gone or inside it now.")
}

/// Files that chidori can't show aren't photos or videos.
@Test(arguments: [
    (1, 0, 0, 0, "Undid “Remove Keyword” for 1 photo or video."),
    (1, 1, 0, 0, "Undid “Remove Keyword” for 1 file."),
    (3, 1, 1, 0, "Undid “Remove Keyword” for 3 files. 1 photo or video was left out, because its file, label, rating or keywords have changed since."),
    (2, 0, 1, 1, "Undid “Remove Keyword” for 2 photos and videos. 1 file was left out, because it, its label, rating or keywords have changed since."),
    (0, 0, 2, 1, "Couldn't undo “Remove Keyword”. 2 files were left out, because they, their labels, ratings or keywords have changed since."),
])
func undoCallsUnsupportedFilesFiles(count: Int64, others: Int, leftOut: Int, leftOutOthers: Int, text: String) throws {
    let photos = (0..<count).map { KeywordChange.Photo(itemID: $0, fileSize: 1, modifiedAt: 1, keywordIDs: [1]) }
    let change = KeywordChange(.added, photos: photos, matchCount: 0, otherCount: others)
    var history = UndoHistory()
    history.record(.removeKeyword, .keywords(KeywordChange(.removed, photos: [
        .init(itemID: 1, fileSize: 1, modifiedAt: 1, keywordIDs: [1]),
    ], matchCount: 0)))
    let result = try #require(history.undo { _ in
        UndoneChange(change: .keywords(change), leftOutCount: leftOut, leftOutOtherCount: leftOutOthers)
    })
    #expect(UndoText.report(result, .undo, labels: .colors) == text)
}

@MainActor
@Test func undoAndRedoShowWhatEachPhotoHadAtOnce() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = Array(browser.shown.prefix(4))
    #expect(model.undoMenu == UndoMenu(undo: nil, redo: nil))
    model.selectItem(ids[0])
    await model.setSelectedItemLabel(.red)
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label", redo: nil))
    // The last one isn't loaded.
    browser.select(ids + [browser.shown[9]])
    await model.setSelectedItemLabel(.green)
    let selection = model.selection

    await model.takeBack(.undo).value
    #expect(browser.shownLabels(ids) == [.red, nil, nil, nil])
    #expect(try browser.savedLabels(ids + [browser.shown[9]]) == [.red, nil, nil, nil, nil])
    #expect(model.folderContents?.loadedItems[browser.shown[9]] == nil, "it isn't loaded because of it")
    #expect(model.selection == selection)
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label", redo: "Set Green Label"))

    await model.takeBack(.redo).value
    #expect(browser.shownLabels(ids) == Array(repeating: .green, count: 4))
    #expect(model.undoReport?.text == "Redid “Set Green Label” for 5 photos and videos.")
    #expect(model.undoMenu == UndoMenu(undo: "Set Green Label", redo: nil))
}

@MainActor
@Test func theMenuNamesThePhotosAfterAFolderGotALabel() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.red)
    await model.setFolderLabel(.red, for: [browser.other.id])
    #expect(model.undoMenu.undo == "Set Red Label on Photos")
    // This changes nothing, so the folder's label is still newer.
    await model.setSelectedItemLabel(.red)
    #expect(model.undoMenu.undo == "Set Red Label on Photos")
    await model.takeBack(.undo).value
    #expect(try browser.savedLabels([browser.shown[0]]) == [nil])
    #expect(model.folderList.known([browser.other.id]).map(\.colorLabel) == [.red])
    #expect(model.undoMenu.redo == "Set Red Label on Photos", "the folder's label is still newer")
    await model.setSelectedItemLabel(.blue)
    #expect(model.undoMenu.undo == "Set Blue Label")
}

/// What counts is when I chose a label, not when it was saved, and not what I have undone since.
@MainActor
@Test func theMenuNamesThePhotosOnlyIfTheFolderCameAfterWhatUndoTakesBack() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(browser.shown[0])
    // The photo's label waits, and the folder's doesn't.
    let gate = AppTestGate()
    defer { gate.open() }
    model.afterEarlierChanges { _ in await gate.wait() }
    let first = Task.immediate { await model.setSelectedItemLabel(.red) }
    await model.setFolderLabel(.yellow, for: [browser.other.id])
    gate.open()
    await first.value
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label on Photos", redo: nil))

    await model.setSelectedItemLabel(.blue)
    #expect(model.undoMenu == UndoMenu(undo: "Set Blue Label", redo: nil))
    await model.takeBack(.undo).value
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label on Photos", redo: "Set Blue Label"))
    await model.takeBack(.redo).value
    #expect(model.undoMenu == UndoMenu(undo: "Set Blue Label", redo: nil))

    let folder = Task.immediate { await model.setFolderLabel(.green, for: [browser.other.id]) }
    await model.setSelectedItemLabel(.purple)
    #expect(await folder.value == 1)
    #expect(model.undoMenu.undo == "Set Purple Label")
    // It got none, so there is nothing that the menu could seem to mean.
    await model.setFolderLabel(.red, for: [999_999])
    #expect(model.undoMenu.undo == "Set Purple Label")
}

/// I press ⌘Z for the blue label, which is still being written and then fails.
@MainActor
@Test func undoingAChangeThatFailsLeavesTheOneBefore() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = Array(browser.shown.prefix(2))
    model.selectItem(ids[0])
    await model.setSelectedItemLabel(.red)
    try browser.setLabelsFail(true, of: ids[1])
    model.selectItem(ids[1])
    let labeling = Task.immediate { await model.setSelectedItemLabel(.blue) }
    let undos = [model.takeBack(.undo), model.takeBack(.undo)]
    await labeling.value
    for undo in undos { await undo.value }
    #expect(try browser.savedLabels(ids) == [.red, nil])
    #expect(model.labelError == .failed)
    #expect(model.undoReport?.text == "Nothing was undone, because the change before failed.")
    #expect(model.undoReport?.kind == .problem)
    #expect(model.undoReport?.isShown == true)
    // From now on it is about the red label again.
    await model.takeBack(.undo).value
    #expect(try browser.savedLabels(ids) == [nil, nil])
}

/// The photo with the blue label is in view, so without that nothing would say what was undone.
@MainActor
@Test(arguments: [1, 2])
func aLabelThatChangedNothingSaysSoAndLeavesNothingToUndo(count: Int) async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let all = Array(browser.shown.prefix(3))
    let ids = Array(all.prefix(count))
    model.visibleItemIDsByView[UUID()] = { all }
    let one = count == 1
    browser.select(ids)
    await model.setSelectedItemLabel(.red)
    model.selectItem(all[2])
    await model.setSelectedItemLabel(.blue)
    await model.takeBack(.undo).value
    await model.takeBack(.redo).value
    #expect(model.undoReport?.isShown == false)

    browser.select(ids)
    await model.setSelectedItemLabel(.red)
    let same = one ? "it already has a red label" : "all of them already have a red label"
    #expect(model.undoReport == UndoReport(
        text: "Nothing changed, because \(same).", isShown: true, kind: .note))
    #expect(model.spokenText?.text == "Note: Nothing changed, because \(same)")
    #expect(model.undoMenu == UndoMenu(undo: "Set Blue Label", redo: nil))

    await model.takeBack(.undo).value
    #expect(try browser.savedLabels(all) == [.red, one ? nil : .red, nil])
    #expect(model.undoReport == UndoReport(
        text: "Undid “Set Blue Label” for 1 photo or video.", isShown: true, kind: .done))
    await model.takeBack(.undo).value
    #expect(try browser.savedLabels(all) == [nil, nil, nil])
    #expect(model.undoReport?.isShown == false, "that was the last change by then")

    await model.setSelectedItemLabel(nil)
    let none = one ? "it has no label" : "none of them has a label"
    #expect(model.undoReport?.text == "Nothing changed, because \(none).")
    #expect(model.undoMenu == UndoMenu(undo: nil, redo: "Set Red Label"))
}

/// I press ⌘Z for the second red label, before anything could tell me that it did nothing.
@MainActor
@Test func undoingALabelThatChangesNothingLeavesTheOneBefore() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let id = browser.shown[0]
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    for _ in 1...2 {
        let labeling = Task.immediate { await model.setSelectedItemLabel(.red) }
        let undos = [model.takeBack(.undo), model.takeBack(.undo)]
        await labeling.value
        for undo in undos { await undo.value }
        #expect(try browser.savedLabels([id]) == [.red])
        #expect(model.undoReport == UndoReport(
            text: "Nothing was undone, because the change before didn't change anything.",
            isShown: true, kind: .note))
    }
    // Now I could read it.
    await model.takeBack(.undo).value
    #expect(try browser.savedLabels([id]) == [nil])
    #expect(model.undoReport?.text == "Undid “Set Red Label” for 1 photo or video.")
}

/// The second ⌘Z is for the red label that changes nothing. It must not reach the one before.
@MainActor
@Test func undoBeforeAnEarlierChangeTurnsOutToChangeNothingUndoesNothing() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let environment = browser.environment
    let ids = Array(browser.shown.prefix(2))
    // Undo shows no text for photos that are in view.
    model.visibleItemIDsByView[UUID()] = { ids }
    model.selectItem(ids[0])
    await model.setSelectedItemLabel(.red)
    let photos = try ids.map { try browser.item($0) }
    for (photo, label) in zip(photos, [ChidoriDomain.Label.red, .blue]) {
        model.afterEarlierChanges {
            _ = try? await $0.changePhotos(using: environment) { try $0.setColorLabels([photo], label: label) }
        }
    }
    let undos = [model.takeBack(.undo), model.takeBack(.undo)]
    for undo in undos {
        await undo.value
    }
    #expect(try browser.savedLabels(ids) == [.red, .blue])
    #expect(model.undoReport?.text == "Nothing was undone, because the change before didn't change anything.")
    #expect(model.undoReport?.kind == .note)
    #expect(model.undoReport?.isShown == true)
    // From now on it is about the newest one again.
    await model.takeBack(.undo).value
    #expect(try browser.savedLabels(ids) == [.red, nil])
    #expect(model.undoMenu == UndoMenu(undo: "Set Red Label", redo: "Set Blue Label"))
}

/// It doesn't go through the changes that can be undone, which take the message away themselves.
@MainActor
@Test func aLabelThatIsRefusedAtOnceEndsTheMessagesBeforeIt() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.red)
    await model.setSelectedItemLabel(.red)
    try #require(model.undoReport != nil)
    model.keywordNotice = KeywordNotice(kind: .done, text: "1 photo or video got “Rome”.")
    // I was asked about another photo than the one that is selected by now.
    await model.confirmLabel(.init(label: .blue, photos: model.photosToChange(MediaSelection(browser.shown[1]))))
    #expect(model.labelError == .itemsMoved)
    #expect(model.undoReport == nil)
    #expect(model.keywordNotice == nil)
}

/// A new change takes the message away, whether it works or not.
@MainActor
@Test(arguments: [false, true])
func theNextChangeEndsTheMessageAboutAnUndo(fails: Bool) async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(browser.shown[0])
    await model.setSelectedItemLabel(.red)
    await model.takeBack(.undo).value
    #expect(model.undoReport != nil)
    if fails { try browser.setLabelsFail(true) }
    await model.setSelectedItemLabel(.blue)
    #expect(model.undoReport == nil)
    #expect(model.labelError == (fails ? .failed : nil))
}

@MainActor
@Test func aMessageSaysWhatWasUndoneWhereICannotSeeIt() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = Array(browser.shown.prefix(2))
    model.visibleItemIDsByView[UUID()] = { [weak model] in
        Array(model?.folderContents?.snapshot.itemIDs.prefix(4) ?? [])
    }
    browser.select(ids)
    await model.setSelectedItemLabel(.red)
    await model.takeBack(.undo).value
    #expect(model.undoReport?.text == "Undid “Set Red Label” for 2 photos and videos.")
    #expect(model.undoReport?.isShown == false, "the photos show it")
    let said = model.undoReportSequence

    await model.takeBack(.redo).value
    await model.selectFolder(browser.other.id)
    #expect(model.undoReport == nil)
    await model.takeBack(.undo).value
    #expect(model.undoReport?.isShown == true)
    #expect(model.undoReport?.kind == .done)
    #expect(model.undoReportSequence == said + 2)
    #expect(browser.shown.allSatisfy { !ids.contains($0) })

    await model.selectFolder(browser.trip.id)
    #expect(browser.shownLabels(ids) == [nil, nil])
}

/// The window starts to open the folder before the undo and shows it after that.
@MainActor
@Test func aFolderThatOpensDuringAnUndoShowsTheResult() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = Array(browser.shown.prefix(2))
    browser.select(ids)
    await model.setSelectedItemLabel(.red)
    await model.selectFolder(browser.other.id)
    let gate = ReadGate()
    browser.pages.afterNextItemsRead { gate.pass() }
    let opening = Task { await model.selectFolder(browser.trip.id) }
    await waitUntil { gate.didEnter }
    await model.takeBack(.undo).value
    // What the poll of a job does. It doesn't forget the labels that the read lacks.
    await model.loadLibrary(using: browser.environment)
    gate.release()
    await opening.value
    #expect(browser.shownLabels(ids) == [nil, nil])
}

@MainActor
@Test func aPhotoThatLoadsDuringAnUndoShowsTheResult() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let id = browser.shown[7]
    model.selectItem(id)
    await browser.load([id])
    await model.setSelectedItemLabel(.red)
    model.selectItem(nil)
    await model.selectFolder(browser.other.id)
    await model.selectFolder(browser.trip.id)
    await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
    try #require(model.folderContents?.loadedItems[id] == nil)
    let gate = ReadGate()
    defer { gate.release() }
    browser.items.afterNextItemsRead { gate.pass() }
    model.loadItemsIfNeeded(ids: [id])
    await waitUntil { gate.didEnter }
    try #require(model.pendingItemLoads == [id])
    await model.takeBack(.undo).value
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
    #expect(browser.shownLabels([id]) == [nil])
}

/// The refresh read the file before that. The window goes by what the catalog has saved since, although
/// the file couldn't get it now.
@MainActor
@Test(arguments: [UndoDirection.undo, .redo])
func aRatingComesBackToAnUnsupportedFileWhileItsFolderLoads(direction: UndoDirection) async throws {
    let (folder, id) = try await folderWithAnUnsupportedFile { await $0.rate(.stars(.two)) }
    defer { folder.remove() }
    let model = folder.model
    if direction == .undo { await model.rate(.unrated) } else { await model.takeBack(.undo).value }
    #expect(folder.item(id)?.rating == .unrated)
    try await folder.refresh { await model.takeBack(direction).value }
    #expect(folder.item(id)?.rating == .stars(.two))
    #expect(try model.savedRatings([id]) == [.stars(.two)])
}

@MainActor
@Test(arguments: [UndoDirection.undo, .redo])
func aKeywordComesBackToAnUnsupportedFileWhileItsFolderLoads(direction: UndoDirection) async throws {
    let (folder, id) = try await folderWithAnUnsupportedFile { await $0.addKeywords("Boats") }
    defer { folder.remove() }
    let model = folder.model
    if direction == .undo {
        model.changeSelectedKeyword(.remove(try model.keywordID("Boats")))
        await model.newestChange?.value
    } else {
        await model.takeBack(.undo).value
    }
    #expect(folder.item(id)?.hasKeywords == false)
    try await folder.refresh {
        // As in a large folder, where the window lets go of the details of photos far away.
        model.folderContents?.loadedItems.remove(id)
        await model.takeBack(direction).value
    }
    #expect(folder.item(id)?.hasKeywords == true)
    #expect(try model.savedKeywords(ofItem: id) == ["Boats"])
}

/// A folder with one selected file that got something as a photo, and that chidori can't show since.
@MainActor
private func folderWithAnUnsupportedFile(
    after change: (AppModel) async -> Void
) async throws -> (folder: LargeFolder, id: Int64) {
    let folder = try await LargeFolder(names: ["1.jpg"])
    let model = folder.model
    let id = try #require(folder.item(named: "1.jpg")).id
    model.selectItem(id)
    await change(model)
    try model.save("1.jpg", as: .unsupported)
    await model.refreshLibrary()
    await waitUntil { folder.item(id)?.kind == .unsupported }
    return (folder, id)
}

@MainActor
@Test func photosThatChangedSinceAreLeftOutAndCounted() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = Array(browser.shown.prefix(2))
    model.visibleItemIDsByView[UUID()] = { ids }
    browser.select(ids)
    await model.setSelectedItemLabel(.red)
    await model.setSelectedItemLabel(nil)
    // Without a label, the item stands for whatever photo has its name.
    try browser.save(2, as: browser.item(ids[0]).displayName, in: browser.trip)
    await model.takeBack(.undo).value
    #expect(try browser.savedLabels(ids) == [nil, .red])
    #expect(model.undoReport == UndoReport(
        text: "Undid “Remove Label” for 1 photo or video. 1 photo or video was left out, because its file, label, rating or keywords have changed since.",
        isShown: true, kind: .problem))

    // Nothing is left that this could take back.
    try browser.save(3, as: browser.item(ids[0]).displayName, in: browser.trip)
    // Before I select it, because the window shows the photo from before until then.
    await model.refreshLibrary()
    model.selectItem(ids[0])
    await model.setSelectedItemLabel(.blue)
    await model.setSelectedItemLabel(nil)
    try browser.save(4, as: browser.item(ids[0]).displayName, in: browser.trip)
    await model.takeBack(.undo).value
    #expect(model.undoReport?.text == "Couldn't undo “Remove Label”. 1 photo or video was left out, because its file, label, rating or keywords have changed since.")
    #expect(model.undoMenu.redo == nil)
}

@MainActor
@Test func anUndoThatFailsCanBeTriedAgain() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let id = browser.shown[0]
    model.selectItem(id)
    await model.setSelectedItemLabel(.red)
    try browser.setLabelsFail(true)
    await model.takeBack(.undo).value
    #expect(model.undoReport == UndoReport(
        text: "Couldn't undo “Set Red Label”. Try again.", isShown: true, kind: .problem))
    #expect(browser.shownLabels([id]) == [.red])
    #expect(model.undoMenu.undo == "Set Red Label")
    try browser.setLabelsFail(false)
    await model.takeBack(.undo).value
    #expect(browser.shownLabels([id]) == [nil])
}

@MainActor
@Test func undoDuringARunningLabelTakesThatLabelBack() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = [browser.shown[0], browser.shown[8]]
    // Of the second photo only the ID is known, so selecting it reads it, and the label waits.
    let gate = ReadGate()
    browser.store.afterNextItemsRead { gate.pass() }
    browser.select(ids)
    let labeling = Task { await model.setSelectedItemLabel(.red) }
    // Selecting the photo can start that read before the label is there, and undo would then come first.
    await waitUntil { gate.didEnter && model.undoMenu == UndoMenu(undo: "", redo: "") }
    let undo = model.takeBack(.undo)
    gate.release()
    await undo.value
    await labeling.value
    #expect(try browser.savedLabels(ids) == [nil, nil])
    #expect(model.undoMenu == UndoMenu(undo: nil, redo: "Set Red Label"))

    // Pressed faster than they are done.
    model.takeBack(.redo)
    model.takeBack(.undo)
    await model.takeBack(.redo).value
    #expect(try browser.savedLabels(ids) == [.red, .red])
    #expect(browser.shownLabels([ids[0]]) == [.red])
}

@MainActor
@Test func changesNeverRunAtOnce() async throws {
    let model = PreviewFixtures.makeModel()
    var steps: [String] = []
    for name in ["first", "second"] {
        model.afterEarlierChanges { _ in
            steps.append("\(name) starts")
            // Leaves plenty of turns to the other one.
            for _ in 0..<100 { await Task.yield() }
            steps.append("\(name) ends")
        }
    }
    await model.afterEarlierChanges { _ in steps.append("third") }.value
    #expect(steps == ["first starts", "first ends", "second starts", "second ends", "third"])
}

/// The photos are chosen when the user chooses the label, not when its turn comes.
@MainActor
@Test func aLabelDuringARunningUndoGoesToThePhotosIChose() async throws {
    let browser = try await ShuffledBrowser.opened()
    defer { browser.remove() }
    let model = browser.model
    let ids = Array(browser.shown.prefix(3))
    model.selectItem(ids[0])
    await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
    await model.setSelectedItemLabel(.red)
    // Undo reads the photo again to show it, away from the main thread.
    let gate = ReadGate()
    defer { gate.release() }
    browser.items.afterNextItemsRead {
        if Thread.isMainThread {
            Issue.record("the window waits for the catalog")
        } else {
            gate.pass()
        }
    }
    let undo = model.takeBack(.undo)
    await waitUntil { gate.didEnter }
    let second = model.takeBack(.undo)
    model.selectItem(ids[1])
    let labeling = Task.immediate { await model.setSelectedItemLabel(.blue) }
    model.selectItem(ids[2])
    #expect(try browser.savedLabels(ids) == [nil, nil, nil], "it waits for the undo")
    gate.release()
    await undo.value
    await second.value
    await labeling.value
    #expect(try browser.savedLabels(ids) == [nil, .blue, nil])
    #expect(browser.shownLabels(ids) == [nil, .blue, nil])
    #expect(model.undoMenu == UndoMenu(undo: "Set Blue Label", redo: nil))
}

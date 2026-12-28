// Scenarios: features/labeling/color-labels.feature
#if DEBUG
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension LargeFolder {
    /// The positions of the photos that have this label in the catalog.
    func labeled(_ label: ChidoriDomain.Label) throws -> [Int] {
        let ids = try #require(model.folderContents?.snapshot.itemIDs)
        let items = try environment.catalogStore.mediaItems(ids: ids)
        return ids.indices.filter { index in
            items.contains { $0.id == ids[index] && $0.colorLabel == label }
        }
    }

    /// Selects a photo whose details don't arrive before the gate opens.
    ///
    /// - Parameter keepsSelection: The photo is one of those selected, which all stay selected.
    func selectWhileLoading(_ itemID: Int64, keepsSelection: Bool = false) async throws -> ReadGate {
        // Saving the selection reads the paths of its photos with the same probe.
        await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
        let gate = ReadGate()
        probe.afterNextItemsRead { gate.pass() }
        model.loadItemsIfNeeded(ids: [itemID])
        await waitUntil { gate.didEnter }
        if keepsSelection {
            model.chooseItem(itemID)
        } else {
            model.selectItem(itemID)
        }
        let isLoading = model.selectedItem == nil && model.pendingItemLoads == [itemID]
        // Otherwise the read would hold up its thread after the test has failed.
        if !isLoading { gate.release() }
        try #require(isLoading)
        return gate
    }
}

@MainActor
@Test func withoutASelectionNothingCanBeLabeled() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    folder.model.selection = MediaSelection()
    #expect(!folder.model.canLabelSelectedItem)
}

@MainActor
@Test(arguments: [true, false])
func aLabelReachesThePhotoWhoseDetailsAreStillLoading(isLoupe: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    if isLoupe {
        model.openLoupe()
        try #require(model.loupe != nil)
    }
    let gate = try await folder.selectWhileLoading(ids[6])
    defer { gate.release() }
    #expect(model.canLabelSelectedItem, "the menus are enabled")
    await model.chooseSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try folder.labeled(.red) == [6])
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
    #expect(model.selectedItemID == ids[6])
    #expect(model.selectedItem?.colorLabel == .red, "what was read before doesn't replace it")
}

/// More than can get a label or keyword at once, so nothing was read when I selected them.
private let tooMany = (0...Int64(AppModel.labelLimit)).map { $0 + 1_000_000 }

@MainActor
@Test(arguments: ["a label", "a keyword"])
func thePhotoInLoupeViewCanBeChangedWhileItLoadsHoweverManyAreSelected(change: String) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selection = MediaSelection(Set(ids + tooMany), activeID: ids[0])
    model.openLoupe()
    try #require(model.loupe != nil)
    let gate = try await folder.selectWhileLoading(ids[6], keepsSelection: true)
    defer { gate.release() }
    let count = model.selection.count
    if change == "a label" {
        await model.chooseSelectedItemLabel(.red)
        #expect(model.labelError == nil)
        #expect(try folder.labeled(.red) == [6])
    } else {
        await model.addKeywords("Boats")
        #expect(model.keywordError == nil && model.keywordsToConfirm == nil)
        let keywords = folder.environment.photoKeywords
        #expect(try ids.filter { try keywords.counts(ofSelection: [$0]).onAll.count == 1 } == [ids[6]])
    }
    #expect(model.selection.count == count)
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
}

/// The photo left the folder for a moment, so the window forgot it. When it is back it is another
/// one, but I still mean the one that I saw.
@MainActor
@Test func thePhotoInLoupeViewThatIsBackAsAnotherOneGetsNoLabelHoweverManyAreSelected() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let item = browser.shown[0]
    model.selection = MediaSelection(Set(browser.shown + tooMany), activeID: item)
    model.openLoupe()
    try #require(model.loupe != nil && model.selectedItem != nil)
    model.folderContents?.loadedItems.markAllOutdated()
    try browser.prepareMatch(of: item, showing: 2, in: browser.other).match()
    model.loadItemsIfNeeded(ids: [item])
    await waitUntil { model.selectedItem == nil }
    // As a check does with another photo of the selection.
    model.deselectItems([browser.shown[5]])
    try browser.prepareMatch(of: item, showing: 2, as: "back.jpg", in: browser.trip).match()

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemMoved)
    #expect(try browser.item(item).colorLabel == nil)
    #expect(!model.selection.contains(item))
}

/// I saw the first photo and went on, so long that the window forgot it. Then another file was saved in its
/// place. When I go back and press a key at once, I still mean the photo that I saw.
@MainActor
@Test func aPhotoThatISawEarlierInLoupeViewGetsNoLabelOnceItIsAnotherOne() async throws {
    let folder = try await LargeFolder(names: names, loadedItemLimit: 3)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selection = MediaSelection(Set(ids + tooMany), activeID: ids[0])
    model.openLoupe()
    try #require(model.loupe != nil && model.selectedItem != nil, "I see it")
    for id in ids[1...8] {
        model.stepToPhoto(forward: true)
        await waitUntil { model.selectedItem?.id == id }
    }
    try #require(model.folderContents?.loadedItems[ids[0]] == nil)
    folder.fileSystem.setListing(
        names.map { LargeFolder.file($0, modifiedAt: $0 == names[0] ? 2_000 : 1_000) }, at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    let gate = try await folder.selectWhileLoading(ids[0], keepsSelection: true)
    defer { gate.release() }

    await model.chooseSelectedItemLabel(.red)
    let labeled = try folder.labeled(.red)
    withKnownIssue("With so many photos selected, nothing remembers what I saw (AppModel.photosToChange, #1045).") {
        #expect(labeled == [])
        #expect(model.labelError == .itemMoved)
    }
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
}

@MainActor
@Test func aLabelStaysWithThePhotoThatWasShownWhenIChoseIt() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.openLoupe()
    let gate = try await folder.selectWhileLoading(ids[6])
    defer { gate.release() }
    // As the menus do it.
    let labeling = Task.immediate { await model.chooseSelectedItemLabel(.red) }
    model.stepToPhoto(forward: true)
    try #require(model.selectedItemID == ids[7])
    gate.release()
    await labeling.value
    #expect(model.labelError == nil)
    #expect(try folder.labeled(.red) == [6])
}

/// The menu bar opens Loupe view also while the question is open.
@MainActor
@Test func aQuestionFromTheGridIsAnsweredForItsPhotosInLoupeView() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectItem(ids[0])
    model.extendSelection(to: ids[7])
    await model.chooseSelectedItemLabel(.green)
    let question = try #require(model.labelToConfirm)
    model.openLoupe()
    try #require(model.loupe != nil)
    await model.confirmLabel(question)
    #expect(model.labelError == nil)
    #expect(try folder.labeled(.green) == Array(0...7))
    #expect(model.selection.count == 8)

    // Another selection isn't what the question named, also if only its active photo is.
    model.selectItem(ids[0])
    await model.confirmLabel(.init(label: .red, selection: question.selection))
    #expect(model.labelError == .itemsMoved)
    #expect(try folder.labeled(.red) == [])
}
#endif

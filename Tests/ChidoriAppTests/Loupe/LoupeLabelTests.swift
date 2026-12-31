// Scenarios: features/labeling/color-labels.feature, features/labeling/photo-i-see.feature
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
@Test(arguments: ["a label", "a rating", "a keyword"])
func tooManyPhotosAreRefusedInLoupeViewTooUntilISelectOnlyTheOneShown(change: String) async throws {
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
    func give() async {
        switch change {
        case "a label": await model.chooseSelectedItemLabel(.red)
        case "a rating":
            model.rateSelectedPhotos(.rejected)
            await model.newestChange?.value
        default: await model.addKeywords("Boats")
        }
    }
    func changed() throws -> [Int] {
        let items = try folder.environment.catalogStore.mediaItems(ids: ids)
        return ids.indices.filter { index in items.contains { $0.id == ids[index] && $0.isAnnotated } }
    }
    await give()
    let messages = [model.labelError?.userMessage, model.ratingError?.userMessage, model.keywordError?.userMessage]
    #expect(messages.compactMap(\.self).contains { $0.contains(count.formatted()) }, "\(messages)")
    #expect(try changed() == [])
    #expect(model.selection.count == count)

    model.selectItem(ids[6])
    await give()
    #expect(model.labelError == nil && model.ratingError == nil && model.keywordError == nil)
    #expect(try changed() == [6], "its details are still loading")
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
}

/// How I give many photos something in Loupe view.
private enum Way: CaseIterable {
    case labelKey, labelMenu, ratingKey, ratingMenu
}

/// With Shift, only the photo after the one shown is selected then, but not before I have answered.
@MainActor
@Test(arguments: Way.allCases, [false, true])
private func inLoupeViewIAmAskedBeforeItGoesToPhotosThatINeverSaw(way: Way, goesOn: Bool) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectAllItems(activating: ids[0])
    model.openLoupe()
    try #require(model.loupe != nil && model.selection.count == 12)
    let photos = way == .labelKey || way == .ratingKey
        ? model.photosNow : model.photosInMenu(model.selection, areSelected: true, clicked: model.selectedItem).meant
    switch way {
    case .labelKey, .labelMenu: await model.chooseLabel(.green, for: photos, goesOn: goesOn)
    case .ratingKey, .ratingMenu: model.chooseRating(.rejected, for: photos, goesOn: goesOn)
    }
    await model.newestChange?.value
    func changedCount() throws -> Int {
        try folder.environment.catalogStore.mediaItems(ids: ids).count(where: \.isAnnotated)
    }
    #expect(try changedCount() == 0)
    #expect(model.selection.count == 12)
    if let question = model.labelToConfirm {
        #expect(question.title(.colors).contains("12 photos"))
        await model.confirmLabel(question)
    } else {
        let question = try #require(model.ratingToConfirm)
        #expect(question.title.contains("12 photos"))
        model.confirmRating(question)
    }
    await model.newestChange?.value
    #expect(try changedCount() == 12)
    #expect(goesOn ? model.selection == MediaSelection(ids[1]) : model.selection.count == 12)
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

    model.selectItem(item)
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemMoved)
    #expect(try browser.item(item).colorLabel == nil)
    #expect(!model.selection.contains(item))
}

@MainActor
private extension LargeFolder {
    /// I see the first photo in Loupe view, with too many selected, and go on for so long that the window
    /// forgets it. Then another file is saved in its place, and a check finds it. Returns all photos.
    ///
    /// - Parameter beginsWithTwo: I selected so many only after I saw the photo, which was one of two.
    func goOnFromAPhotoThatIsReplaced(beginsWithTwo: Bool = false) async throws -> [Int64] {
        let ids = try #require(model.folderContents?.snapshot.itemIDs)
        model.selection = MediaSelection(Set(beginsWithTwo ? Array(ids[...1]) : ids + tooMany), activeID: ids[0])
        model.openLoupe()
        try #require(model.loupe != nil && model.selectedItem != nil, "I see it")
        for id in ids[1...8] {
            if id == ids[2] { model.selection = MediaSelection(Set(ids + tooMany), activeID: ids[1]) }
            model.stepToPhoto(forward: true)
            await waitUntil { model.selectedItem?.id == id }
        }
        try #require(model.folderContents?.loadedItems[ids[0]] == nil)
        fileSystem.setListing(
            names.map { LargeFolder.file($0, modifiedAt: $0 == names[0] ? 2_000 : 1_000) }, at: LargeFolder.photosPath)
        _ = try await environment.indexer.rescanFolder(photos.id, policy: .folderOpen)
        return ids
    }
}

/// When I go back, select only this one and press a key at once, I still mean the photo that I saw.
@MainActor
@Test func aPhotoThatISawEarlierInLoupeViewGetsNoLabelOnceItIsAnotherOne() async throws {
    let folder = try await LargeFolder(names: names, loadedItemLimit: 3)
    defer { folder.remove() }
    let model = folder.model
    let ids = try await folder.goOnFromAPhotoThatIsReplaced()
    let gate = try await folder.selectWhileLoading(ids[0], keepsSelection: true)
    defer { gate.release() }

    model.selectItem(ids[0])
    await model.chooseSelectedItemLabel(.red)
    #expect(try folder.labeled(.red) == [])
    #expect(model.labelError == .itemMoved)
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
}

/// How the window reads the details of a photo again before I go back to it.
private enum ReadAgain: CaseIterable {
    /// Its cell comes into view in the filmstrip, or Loupe view shows the photo next to it.
    case nextToTheOneShown
    /// A check found something, or I chose Refresh.
    case refresh
    /// The photos in view stay, but are read again.
    case filter
    /// As the first one, but I saw it before I selected so many.
    case beforeISelectedMore
}

/// The same, but its details are there before I go back to it, and its picture isn't.
@MainActor
@Test(arguments: ReadAgain.allCases)
private func norOnceItsDetailsAreReadAgain(way: ReadAgain) async throws {
    let folder = try await LargeFolder(names: names, loadedItemLimit: 3)
    defer { folder.remove() }
    let model = folder.model
    let ids = try await folder.goOnFromAPhotoThatIsReplaced(beginsWithTwo: way == .beforeISelectedMore)
    switch way {
    case .nextToTheOneShown, .beforeISelectedMore: break
    case .refresh: await model.refreshLibrary()
    case .filter:
        model.setFilter(MediaFilter(labels: [nil]))
        await model.waitForAnswer(to: model.filtering.request)
    }
    model.loadItemsIfNeeded(ids: [ids[0]])
    // They can be released again right away.
    await waitUntil { model.queuedItemLoadIDs.isEmpty && model.pendingItemLoads.isEmpty }

    // In Loupe view, I stay among the selected ones.
    for _ in 1...8 { model.stepToPhoto(forward: false) }
    model.selectItem(model.selectedItemID)
    await model.chooseSelectedItemLabel(.red)
    #expect(try !folder.labeled(.red).contains(0), "label reached the other photo")
    #expect(!model.selection.contains(ids[0]))
}

/// The same, but it is still the photo that I saw, only somewhere else.
@MainActor
@Test func aPhotoThatISawEarlierInLoupeViewGetsTheLabelAlthoughItWasMoved() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let item = browser.shown[0]
    model.selection = MediaSelection(Set(browser.shown + tooMany), activeID: item)
    model.openLoupe()
    try #require(model.loupe != nil && model.selectedItem != nil, "I see it")
    model.stepToPhoto(forward: true)
    // As if I had looked at thousands of others.
    model.folderContents?.loadedItems.remove(item)
    try browser.move(item, to: browser.day)

    model.stepToPhoto(forward: false)
    try #require(model.selectedItemID == item && model.selectedItem == nil)
    model.selectItem(item)
    await model.chooseSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try browser.item(item).colorLabel == .red)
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
    await model.confirmLabel(.init(label: .red, photos: question.photos))
    #expect(model.labelError == .itemsMoved)
    #expect(try folder.labeled(.red) == [])
}
#endif

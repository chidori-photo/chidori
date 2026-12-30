// Scenarios: features/labeling/color-labels.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension ShuffledBrowser {
    /// A labeled photo of Trip is missing and appears in Day. The window has loaded
    /// neither item. Returns both, and what a check does once it recognizes the photo.
    func prepareMatchOfUnseen() async throws -> (old: Int64, new: Int64, match: @Sendable () -> Void) {
        let active = try #require(shown.first)
        let old = try #require(try ids(in: trip).last {
            $0 != active && model.folderContents?.loadedItems[$0] == nil
        })
        try save(1, as: item(old).displayName, in: trip)
        let writer = try #require(store.base as? any CatalogWriter)
        _ = try writer.setMediaItemColorLabels([item(old)], label: .red)
        let (new, match) = try prepareMatch(of: old, showing: 1)
        await model.refreshLibrary()
        try #require(model.folderContents?.loadedItems[old] == nil)
        return (old, new, match)
    }

    func labels() throws -> [Int64: ChidoriDomain.Label?] {
        try Dictionary(uniqueKeysWithValues: shown.map { ($0, try item($0).colorLabel) })
    }
}

/// With photos of subfolders, the new item was selected too, and is gone. Without
/// them, the labeled one leaves the view.
@MainActor
@Test(arguments: [true, false], [true, false])
func aMatchAfterSelectingAllRefusesTheLabelOnce(showsSubfolders: Bool, wasRead: Bool) async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: showsSubfolders)
    defer { browser.remove() }
    let model = browser.model
    let (old, _, match) = try await browser.prepareMatchOfUnseen()
    model.selectAllItems(activating: nil)
    try #require(model.selectedItem != nil)
    // The details of the unseen photos, which are read when they are selected.
    if wasRead { _ = await model.photosToChange.details().items }
    match()

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(try browser.item(old).folderID == browser.day.id, "it was matched")
    #expect(try browser.labels().values.allSatisfy { $0 == nil || $0 == .red })
    #expect(try browser.item(old).colorLabel == .red)

    model.selectAllItems(activating: nil)
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try browser.labels().values.allSatisfy { $0 == .blue })
    #expect(try browser.item(old).colorLabel == (showsSubfolders ? .blue : .red))
}

/// The item is another one after the match, but it stands for the same photo. It has another place
/// than when I selected it, so a label is refused once, as a keyword is.
@MainActor
@Test func aMissingPhotoThatIHaveNotSeenKeepsItsPlaceInTheSelection() async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let (old, new, match) = try await browser.prepareMatchOfUnseen()
    let active = try #require(browser.shown.first)
    model.selectItem(active)
    model.toggleItem(old)
    _ = await model.photosToChange.details().items
    match()
    await model.refreshLibrary()
    #expect(model.selection.itemIDs == [active, old])
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(model.selection.itemIDs == [active, old])
    #expect(try browser.item(old).colorLabel == .red)
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try browser.item(old).colorLabel == .blue)
    #expect(!browser.shown.contains(new))
}

@MainActor
@Test func aLabelReachesSelectedPhotosThatWereNeverLoaded() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    func labels() throws -> [ChidoriDomain.Label?] {
        try folder.environment.catalogStore.mediaItems(ids: ids).map(\.colorLabel)
    }
    model.selectItem(ids[0])
    model.extendSelection(to: ids[7])
    #expect(folder.items.count == 2)
    await model.setSelectedItemLabel(.green)
    #expect(model.labelError == nil)
    #expect(try labels() == Array(repeating: .green, count: 8) + Array(repeating: nil, count: 4))
    #expect(model.selection.count == 8)
    #expect(model.selectedItem?.colorLabel == .green)
    #expect(folder.items.count == 2, "they aren't loaded because of it")

    await model.setSelectedItemLabel(nil)
    #expect(try labels() == Array(repeating: nil, count: 12))
}

/// The window has the details of the item, so reading them again tells.
@MainActor
@Test(arguments: [true, false])
func aReplacedPhotoThatIHaveSeenLeavesTheOthersSelected(isActive: Bool) async throws {
    let browser = try await ShuffledBrowser(showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let old = try await browser.selectPhotoThatIsReplacedAndMoved()
    let others = browser.shown.prefix(2).filter { $0 != old }
    model.selection = MediaSelection(Set(others + [old]), activeID: isActive ? old : others[0])
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(model.selection.itemIDs == Set(others))
    #expect(try browser.labels().values.allSatisfy { $0 == nil })
}

/// The window forgets what it had loaded of an item once that has left the folder.
@MainActor
@Test(arguments: [true, false])
func anItemThatIsBackWithAnotherPhotoGetsNoLabel(wasLoaded: Bool) async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let active = browser.shown[0]
    let item = try #require(try browser.ids(in: browser.trip).last)
    func load(_ isThere: @escaping (MediaItem?) -> Bool) async {
        model.loadItemsIfNeeded(ids: [item])
        await waitUntil { isThere(model.folderContents?.loadedItems[item]) }
    }
    if wasLoaded { await load { $0 != nil } }
    model.selectItem(active)
    model.toggleItem(item)
    _ = await model.photosToChange.details().items
    try #require((model.folderContents?.loadedItems[item] != nil) == wasLoaded)
    try browser.save(2, as: browser.item(item).displayName, in: browser.trip)
    if !wasLoaded {
        try browser.prepareMatch(of: item, showing: 2).match()
        await load { $0?.fileSize == 2 }
    }
    // Reads what is loaded again, as after a check.
    model.folderContents?.loadedItems.markAllOutdated()
    try browser.prepareMatch(of: item, showing: 2, in: browser.other).match()
    await load { $0 == nil }
    try browser.prepareMatch(of: item, showing: 2, as: "back.jpg", in: browser.trip).match()

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(model.selection.itemIDs == [active])
    #expect(try browser.item(item).colorLabel == nil)
}

/// Holds up the first read of exactly these photos, whatever is read before.
private func hold(_ gate: ReadGate, afterReading ids: [Int64], in store: BrowserReadProbe) {
    store.afterNextItemsRead {
        if store.itemReadIDs.last == ids {
            gate.pass()
        } else {
            hold(gate, afterReading: ids, in: store)
        }
    }
}

/// After a refused label, the window compares what it has read again. One photo leaves the folder
/// just then, and is back as another one later.
@MainActor
@Test func aPhotoThatLeavesWhileTheOthersAreComparedIsStillTheOneISaw() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    let (seen, unseen) = (browser.shown[0], browser.shown[6])
    try browser.save(1, as: browser.item(unseen).displayName, in: browser.trip)
    await model.refreshLibrary()
    model.selectItem(seen)
    model.toggleItem(unseen)
    model.chooseItem(seen)
    _ = await model.photosToChange.details().items
    try #require(model.selectedItem != nil && model.folderContents?.loadedItems[unseen] == nil)
    // It is only moved, so the label is refused, but both stay selected.
    try browser.prepareMatch(of: unseen, showing: 1).match()
    let gate = ReadGate()
    defer { gate.release() }
    // The refresh before the comparison can read photos too.
    hold(gate, afterReading: [unseen], in: browser.store)
    let labeling = Task { await model.setSelectedItemLabel(.blue) }
    await waitUntil { gate.didEnter }
    model.folderContents?.loadedItems.markAllOutdated()
    try browser.prepareMatch(of: seen, showing: 2, in: browser.other).match()
    model.loadItemsIfNeeded(ids: [seen])
    await waitUntil { model.selectedItem == nil }
    gate.release()
    await labeling.value
    #expect(model.labelError == .itemsMoved)
    try #require(model.selection.itemIDs == [seen, unseen])
    try browser.prepareMatch(of: seen, showing: 2, as: "back.jpg", in: browser.trip).match()

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(model.selection.itemIDs == [unseen])
    #expect(try browser.labels().values.allSatisfy { $0 == nil })
}

/// The active photo is loaded, and one that I saw was replaced meanwhile.
@MainActor
@Test func oneChangedPhotoRefusesTheLabelForAll() async throws {
    // So few details stay in memory, but those of selected photos do.
    let folder = try await LargeFolder(names: names, loadedItemLimit: 3)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectAllItems(activating: nil)
    model.loadItemsIfNeeded(ids: ids)
    await waitUntil { folder.items.count == ids.count }
    folder.fileSystem.setListing(
        names.map { LargeFolder.file($0, modifiedAt: $0 == "05.jpg" ? 2_000 : 1_000) }, at: LargeFolder.photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)

    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .itemsMoved)
    #expect(try folder.environment.catalogStore.mediaItems(ids: ids).allSatisfy { $0.colorLabel == nil })
    #expect(model.selection.itemIDs == Set(ids).subtracting([ids[5]]))

    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    for item in try folder.environment.catalogStore.mediaItems(ids: ids) + folder.items {
        #expect(item.colorLabel == (item.id == ids[5] ? nil : .red))
    }
}

@MainActor
@Test func aPhotoThatLoadsWhileItGetsALabelShowsTheLabel() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    model.selectAllItems(activating: nil)
    // Saving the selection reads the paths of its photos with the same probe.
    await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
    let gate = ReadGate()
    defer { gate.release() }
    folder.probe.afterNextItemsRead { gate.pass() }
    model.loadItemsIfNeeded(ids: [ids[6]])
    await waitUntil { gate.didEnter }
    try #require(model.pendingItemLoads == [ids[6]])
    await model.setSelectedItemLabel(.red)
    gate.release()
    await waitUntil { model.pendingItemLoads.isEmpty }
    #expect(folder.item(ids[6])?.colorLabel == .red)
}

@MainActor
@Test func tooManyPhotosForOneLabelAreRefused() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    let others = (1...Int64(AppModel.labelLimit)).map { $0 + 1_000_000 }
    model.selection = MediaSelection(Set(others), activeID: ids[0])
    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == .tooManyItems(AppModel.labelLimit + 1))
    let message = try #require(model.labelError?.userMessage)
    #expect(message.contains(100_001.formatted()) && message.contains(100_000.formatted()))
    #expect(try folder.environment.catalogStore.mediaItems(ids: ids).allSatisfy { $0.colorLabel == nil })
}

@MainActor
@Test func labelingPhotosIHaveNotSeenIsConfirmedFirst() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    func labeled() throws -> Int {
        try folder.environment.catalogStore.mediaItems(ids: ids).count { $0.colorLabel == .green }
    }
    // One photo that I see needs no question.
    model.selectItem(ids[0])
    await model.chooseSelectedItemLabel(.green)
    #expect(model.labelToConfirm == nil)
    #expect(try labeled() == 1)

    model.extendSelection(to: ids[7])
    await model.chooseSelectedItemLabel(.green)
    let question = try #require(model.labelToConfirm)
    #expect(question.title(.colors) == "Set the color label Green for 8 photos and videos?")
    #expect(try labeled() == 1)
    await model.confirmLabel(question)
    #expect(try labeled() == 8)

    // The selection changed while the question was open.
    model.selectItem(ids[1])
    model.extendSelection(to: ids[3])
    await model.confirmLabel(.init(label: nil, photos: question.photos))
    #expect(model.labelError == .itemsMoved)
    #expect(try labeled() == 8)
}

// Scenarios: features/labeling/color-labels.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let names = (0..<12).map { String(format: "%02d.jpg", $0) }

@MainActor
private extension ShuffledBrowser {
    /// Makes one photo of Trip replace a labeled one, which then appears in Day.
    /// Returns its item, and what a check does once it recognizes the labeled photo.
    func prepareSwap() async throws -> (old: Int64, new: Int64, swap: @Sendable () -> Void) {
        let active = try #require(shown.first)
        let old = try #require(try ids(in: trip).last {
            $0 != active && model.folderContents?.loadedItems[$0] == nil
        })
        let writer = try #require(store.base as? any CatalogWriter)
        let name = try item(old).displayName
        func save(_ number: Int64, in folder: Folder, isProvisional: Bool = false) throws {
            try writer.upsertMediaItems([MediaItemDraft(
                volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
                path: try RelativePath("\(folder.path.displayPath)/\(name)"),
                metadata: .photo(try PhotoMetadata(captureDate: number)),
                fileSize: number, modifiedAt: number * 1_000, dateAdded: 1,
                contentFingerprint: try ContentFingerprint(
                    fileSize: number, sha256: String(repeating: "a", count: 64)),
                isProvisional: isProvisional)])
        }
        try save(1, in: trip)
        _ = try writer.setMediaItemColorLabels([item(old)], label: .red)
        try save(2, in: trip)
        try save(1, in: day, isProvisional: true)
        let new = try #require(try ids(in: day).first { try item($0).displayName == name })
        await model.refreshLibrary()
        try #require(model.folderContents?.loadedItems[old] == nil)
        return (old, new, { _ = try? writer.swapReplacedMediaItems(oldItemID: old, provisionalItemID: new) })
    }

    func labels() throws -> [Int64: ChidoriDomain.Label?] {
        try Dictionary(uniqueKeysWithValues: shown.map { ($0, try item($0).colorLabel) })
    }
}

/// With or without photos of subfolders. Without them, the swapped item leaves the view.
@MainActor
@Test(arguments: [true, false], [true, false])
func aSwapAfterSelectingAllRefusesTheLabelOnce(showsSubfolders: Bool, isWhileSaving: Bool) async throws {
    let browser = try await ShuffledBrowser(settings: showsSubfolders ? ShuffledBrowser.withSubfolders : .uniform)
    defer { browser.remove() }
    let model = browser.model
    let (old, _, swap) = try await browser.prepareSwap()
    model.selectAllItems(activating: nil)
    try #require(model.selectedItem != nil)
    if isWhileSaving {
        // The unseen photos were just read, but nothing is written yet.
        browser.items.afterNextItemsRead(swap)
    } else {
        swap()
    }

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(try browser.item(old).folderID == browser.day.id, "it was swapped")
    #expect(try browser.labels().values.allSatisfy { $0 == nil || $0 == .red })
    #expect(try browser.item(old).colorLabel == .red)

    model.selectAllItems(activating: nil)
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try browser.labels().values.allSatisfy { $0 == .blue })
    #expect(try browser.item(old).colorLabel == (showsSubfolders ? .blue : .red))
}

/// The refresh of a stored order reads other lists than that of a random one.
@MainActor
@Test func aSwapInAnotherSortOrderRefusesTheLabelOnce() async throws {
    let browser = try await ShuffledBrowser(order: .filename)
    defer { browser.remove() }
    let model = browser.model
    let (old, new, swap) = try await browser.prepareSwap()
    model.selectAllItems(activating: nil)
    swap()
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(browser.shown.contains(new) && !browser.shown.contains(old))
    model.selectAllItems(activating: nil)
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try browser.item(new).colorLabel == .blue)
    #expect(try browser.item(old).colorLabel == .red)

    // A random order that is worked out later has the swap already.
    await model.setFolderSortOrder(.random)
    try #require(model.folderContents?.loadedItems[new] == nil)
    model.selectAllItems(activating: nil)
    await model.setSelectedItemLabel(.green)
    #expect(model.labelError == nil)
    #expect(try browser.labels().values.allSatisfy { $0 == .green })
}

/// The photo that I selected is another item now, and the selected item another photo.
@MainActor
@Test(arguments: [true, false])
func aSwappedPhotoThatIHaveNotSeenLeavesTheSelection(isSeenBeforeTheRefresh: Bool) async throws {
    let browser = try await ShuffledBrowser(settings: ShuffledBrowser.withSubfolders)
    defer { browser.remove() }
    let model = browser.model
    let (old, new, swap) = try await browser.prepareSwap()
    let active = try #require(browser.shown.first)
    model.selectItem(active)
    model.toggleItem(old)
    swap()
    if isSeenBeforeTheRefresh {
        model.loadItemsIfNeeded(ids: [old])
        await waitUntil { model.folderContents?.loadedItems[old] != nil }
    } else {
        await model.refreshLibrary()
    }
    #expect(model.selection == MediaSelection(active))

    // From now on it is what the window shows.
    await model.refreshLibrary()
    model.toggleItem(old)
    await model.refreshLibrary()
    #expect(model.selection.contains(old))

    // Both photos of a pair are still selected if both items were.
    #expect(browser.shown.contains(new))
}

@MainActor
@Test func bothPhotosOfASwapStaySelected() async throws {
    let browser = try await ShuffledBrowser(settings: ShuffledBrowser.withSubfolders)
    defer { browser.remove() }
    let model = browser.model
    let (_, _, swap) = try await browser.prepareSwap()
    model.selectAllItems(activating: nil)
    let before = model.selection
    swap()
    await model.refreshLibrary()
    #expect(model.selection == before)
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

/// The window has the details of the swapped item, so reading them again tells.
@MainActor
@Test(arguments: [true, false])
func aSwappedPhotoThatIHaveSeenLeavesTheOthersSelected(isActive: Bool) async throws {
    let browser = try await ShuffledBrowser(settings: ShuffledBrowser.withSubfolders)
    defer { browser.remove() }
    let model = browser.model
    let (old, _, swap) = try await browser.prepareSwap()
    let others = browser.shown.prefix(2).filter { $0 != old }
    model.loadItemsIfNeeded(ids: [old])
    await waitUntil { model.folderContents?.loadedItems[old] != nil }
    model.selection = MediaSelection(Set(others + [old]), activeID: isActive ? old : others[0])
    swap()
    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .itemsMoved)
    #expect(model.selection.itemIDs == Set(others))
    #expect(try browser.labels().values.allSatisfy { $0 == nil || $0 == .red })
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
    #expect(model.selection.count == ids.count)
    #expect(folder.item(ids[5])?.modifiedAt == 2_000)

    await model.setSelectedItemLabel(.red)
    #expect(model.labelError == nil)
    #expect(try folder.environment.catalogStore.mediaItems(ids: ids).allSatisfy { $0.colorLabel == .red })
    #expect(folder.items.allSatisfy { $0.colorLabel == .red })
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

/// Its label is for the photo that was there before.
@MainActor
@Test func aPhotoThatReplacedALabeledOneIsLeftOutUntilILookAtIt() async throws {
    let browser = try await ShuffledBrowser()
    defer { browser.remove() }
    let model = browser.model
    model.selectItem(try #require(browser.shown.first))
    let (old, _, _) = try await browser.prepareSwap()
    model.selectAllItems(activating: nil)
    let count = model.selection.count
    #expect(model.selection.contains(old))

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == .labelsOfReplacedPhotos(1))
    #expect(!model.selection.contains(old))
    #expect(try browser.labels().values.allSatisfy { $0 != .blue })

    await model.setSelectedItemLabel(.blue)
    #expect(model.labelError == nil)
    #expect(try browser.labels().values.count { $0 == .blue } == count - 1)
    #expect(try browser.item(old).colorLabel == .red)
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
    #expect(question.title == "Set the color label Green for 8 photos and videos?")
    #expect(try labeled() == 1)
    await model.confirmLabel(question)
    #expect(try labeled() == 8)

    // The selection changed while the question was open.
    model.selectItem(ids[1])
    model.extendSelection(to: ids[3])
    await model.confirmLabel(.init(label: nil, selection: question.selection))
    #expect(model.labelError == .itemsMoved)
    #expect(try labeled() == 8)
}

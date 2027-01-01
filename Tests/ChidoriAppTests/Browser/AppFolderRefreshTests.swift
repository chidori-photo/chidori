import AppKit
import Dispatch
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for features/browsing/folder-refresh.feature, and for folders that couldn't be
// loaded in features/browsing/library-window.feature.

private let photosPath = LargeFolder.photosPath

private func file(_ name: String, modifiedAt: Int64 = 1_000) -> FileEntry {
    LargeFolder.file(name, modifiedAt: modifiedAt)
}

private let names = ["b.jpg", "c.jpg", "d.jpg", "e.jpg", "f.jpg"]

@MainActor
@Test(arguments: Refresh.rescans)
private func refreshKeepsSelectionLoadedItemsAndThumbnails(_ refresh: Refresh) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let thumbnails = folder.model.thumbnails.states
    #expect(thumbnails.count == names.count)

    // The new files move every other file to another position.
    folder.fileSystem.setListing(
        (["a.jpg", "a2.jpg"] + names).map { file($0) },
        at: photosPath
    )
    try await folder.refresh(refresh)

    #expect(folder.model.folderContents?.snapshot.itemIDs.count == names.count + 2)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.shownNames == ["a.jpg", "a2.jpg"] + names)
    #expect(folder.model.thumbnails.states == thumbnails)
}

@MainActor
@Test func scrollingDuringTheFolderOpenRescanIsKept() async throws {
    let gate = AppTestGate()
    defer { gate.open() }
    let folder = try await LargeFolder(names: names, decoderGate: gate)
    defer { folder.remove() }
    await folder.model.selectFolder(folder.travel.id)
    folder.fileSystem.setListing((names + ["new.jpg"]).map { file($0) }, at: photosPath)

    let opening = Task { await folder.model.selectFolder(folder.photos.id) }
    await waitUntil {
        folder.model.isRescanning && folder.model.folderContents?.folder?.id == folder.photos.id
    }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let thumbnails = folder.model.thumbnails.states
    gate.open()
    await opening.value

    #expect(folder.model.folderContents?.snapshot.itemIDs.count == names.count + 1)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.shownNames == names)
    #expect(folder.model.thumbnails.states == thumbnails)
}

@MainActor
@Test(arguments: Refresh.allCases, ["b.jpg", "e.jpg"])
private func aReplacedPhotoIsDeselectedAndShowsItsNewDetailsAndThumbnail(
    _ refresh: Refresh,
    selecting name: String
) async throws {
    // b.jpg is on the first page, which every refresh reads; e.jpg isn't.
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect(name)
    let oldThumbnail = try #require(folder.thumbnail(of: selected.id))
    var others = folder.model.thumbnails.states
    others.removeValue(forKey: selected.id)

    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == name ? 2_000 : 1_000) },
        at: photosPath
    )
    try await folder.refresh(refresh)
    await waitUntil { folder.item(selected.id)?.modifiedAt == 2_000 }

    // Nobody chose the photo that is there now.
    #expect(folder.model.selection.isEmpty)
    let changed = try #require(folder.item(selected.id))
    #expect(changed.modifiedAt == 2_000)
    // The old thumbnail is gone, so the grid requests a new one.
    #expect(folder.model.thumbnails.states == others)
    folder.model.requestThumbnail(for: changed)
    await waitUntil { folder.thumbnail(of: selected.id) != nil }
    #expect(folder.thumbnail(of: selected.id) != oldThumbnail)
}

/// Then nobody can tell whether it is another photo.
@MainActor
@Test(arguments: Refresh.allCases)
private func aPhotoWhoseSizeOrTimeTheNASDoesNotSayStaysSelected(_ refresh: Refresh) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    folder.fileSystem.setListing(
        names.map { $0 == "e.jpg" ? FileEntry(name: $0, kind: .regularFile) : file($0) } + [file("new.jpg")],
        at: photosPath)
    try await folder.refresh(refresh)
    folder.model.loadItemsIfNeeded(ids: [selected.id])
    await waitUntil { folder.model.queuedItemLoadIDs.isEmpty && folder.model.pendingItemLoads.isEmpty }
    #expect(folder.model.folderContents?.snapshot.itemIDs.count == names.count + 1)
    #expect(folder.model.selectedItemID == selected.id)
}

@MainActor
@Test func selectionFollowsARenamedPhotoToItsOldItem() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    // The first scheduled rescan stores the fingerprints that later tell
    // chidori that e.jpg became z.jpg. Opening the folder doesn't compare
    // them, so until the next scheduled rescan z.jpg is an item of its own.
    try await folder.refresh(.scheduled)
    let remaining = ["b.jpg", "c.jpg", "d.jpg", "f.jpg"]
    folder.fileSystem.setListing((remaining + ["z.jpg"]).map { file($0) }, at: photosPath)
    try await folder.refresh(.folderOpen)
    try await folder.scrollThroughFolder(expectingThumbnailsOf: remaining + ["z.jpg"])
    let renamed = try #require(folder.item(named: "e.jpg"))
    let selected = try #require(folder.item(named: "z.jpg"))
    #expect(renamed.isMissing)
    folder.model.selectItem(selected.id)

    try await folder.refresh(.scheduled)
    // Its cell reads the renamed photo again.
    folder.model.loadItemsIfNeeded(ids: [renamed.id])
    await waitUntil { folder.item(renamed.id)?.displayName == "z.jpg" }

    #expect(folder.model.folderContents?.snapshot.itemIDs.contains(selected.id) == false)
    #expect(folder.model.selectedItemID == renamed.id)
    #expect(folder.item(selected.id) == nil)
    #expect(folder.model.thumbnails[selected.id] == nil)
    #expect(remaining.allSatisfy { name in
        folder.item(named: name).map { folder.thumbnail(of: $0.id) != nil } == true
    })
}

@MainActor
@Test(arguments: Refresh.rescans)
private func refreshDoesNotScrollBackToTheSelection(_ refresh: Refresh) async throws {
    let manyNames = (0..<100).map { String(format: "%03d.jpg", $0) }
    let folder = try await LargeFolder(names: manyNames)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("050.jpg")
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    let offsetOfSelection = grid.offset
    #expect(offsetOfSelection > 0)
    grid.scrollToEnd()
    let offset = grid.offset
    #expect(offset > offsetOfSelection)

    folder.fileSystem.setListing((manyNames + ["new.jpg"]).map { file($0) }, at: photosPath)
    try await folder.refresh(refresh)
    grid.update()

    #expect(folder.model.folderContents?.snapshot.itemIDs.count == manyNames.count + 1)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(grid.coordinator.selectedIndexPath == IndexPath(item: 50, section: 0))
    #expect(grid.offset == offset)
}

@MainActor
@Test func changingTheSortOrderScrollsToTheSelection() async throws {
    let manyNames = (0..<100).map { String(format: "%03d.jpg", $0) }
    let folder = try await LargeFolder(names: manyNames)
    defer { folder.remove() }
    _ = try await folder.scrollAndSelect("050.jpg")
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    grid.scrollToEnd()

    await folder.model.setFolderSortOrder(.random)
    grid.update()

    let index = try #require(grid.coordinator.selectedIndexPath)
    let frame = try #require(grid.collectionView.layoutAttributesForItem(at: index)?.frame)
    #expect(grid.scrollView.contentView.bounds.intersects(frame))
}

@MainActor
@Test func onlyItemsInViewAreReadAgainAndOthersWhenScrolledTo() async throws {
    let manyNames = (0..<100).map { String(format: "%03d.jpg", $0) }
    let folder = try await LargeFolder(names: manyNames)
    defer { folder.remove() }
    try await folder.scrollThroughFolder()
    let near = try #require(folder.item(named: "003.jpg"))
    let far = try #require(folder.item(named: "099.jpg"))
    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    grid.update()
    let oldThumbnail = folder.thumbnail(of: far.id)

    folder.fileSystem.setListing(
        manyNames.map { file($0, modifiedAt: ["003.jpg", "099.jpg"].contains($0) ? 2_000 : 1_000) },
        at: photosPath
    )
    folder.probe.resetItemReads()
    try await folder.refresh(.scheduled)
    grid.update()
    await waitUntil { folder.item(near.id)?.modifiedAt == 2_000 }

    #expect(folder.item(near.id)?.modifiedAt == 2_000)
    #expect(folder.probe.readItemIDs.count < manyNames.count / 2)
    #expect(!folder.probe.readItemIDs.contains(far.id))
    // Not in view, so nothing has changed for it yet.
    #expect(folder.thumbnail(of: far.id) == oldThumbnail)

    grid.update()
    grid.scrollToEnd()
    await waitUntil { folder.item(far.id)?.modifiedAt == 2_000 }
    #expect(folder.item(far.id)?.modifiedAt == 2_000)
    #expect(folder.thumbnail(of: far.id) == nil)
    grid.update()
    await waitUntil { folder.thumbnail(of: far.id) != nil }
    #expect(folder.thumbnail(of: far.id) != oldThumbnail)

    // Each item is read once per refresh, however often it is shown.
    let reads = folder.probe.itemReadCount
    grid.update()
    grid.scrollToStart()
    grid.scrollToEnd()
    folder.model.loadItemsIfNeeded(ids: [999_999])
    await waitUntil { folder.model.unavailableItemIDs.contains(999_999) }
    #expect(folder.probe.itemReadCount == reads + 1)
    #expect(folder.item(far.id)?.modifiedAt == 2_000)
}

@MainActor
@Test func itemsAboutToAppearAreReadAgain() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    try await folder.scrollThroughFolder()
    let last = try #require(folder.item(named: "f.jpg"))
    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == "f.jpg" ? 2_000 : 1_000) },
        at: photosPath
    )
    try await folder.refresh(.scheduled)

    let grid = SmallGrid(model: folder.model)
    defer { grid.coordinator.tearDown() }
    // Without a collection view no cell is displayed, only prefetched.
    grid.coordinator.collectionView = nil
    grid.update()
    grid.coordinator.collectionView(
        grid.collectionView,
        prefetchItemsAt: [IndexPath(item: names.count - 1, section: 0)]
    )

    await waitUntil { folder.item(last.id)?.modifiedAt == 2_000 }
    #expect(folder.item(last.id)?.modifiedAt == 2_000)
}

@MainActor
@Test func failedReadKeepsOldDetailsUntilTheItemIsShownAgain() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == "e.jpg" ? 2_000 : 1_000) },
        at: photosPath
    )
    folder.probe.resetItemReads()
    folder.probe.setItemReadsFail(true)
    try await folder.refresh(.scheduled)
    await waitUntil { folder.probe.itemReadCount == 1 }
    await waitUntil { folder.model.pendingItemLoads.isEmpty }

    #expect(folder.probe.itemReadCount == 1)
    #expect(folder.item(selected.id) != nil)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.model.unavailableItemIDs.isEmpty)

    folder.probe.setItemReadsFail(false)
    folder.model.loadItemsIfNeeded(ids: [selected.id])
    await waitUntil { folder.item(selected.id)?.modifiedAt == 2_000 }
    #expect(folder.item(selected.id)?.modifiedAt == 2_000)
}

@MainActor
@Test func itemThatIsGoneWhenReadAgainBecomesUnavailable() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    try await folder.refresh(.scheduled)
    let remaining = ["b.jpg", "c.jpg", "d.jpg", "f.jpg"]
    folder.fileSystem.setListing((remaining + ["z.jpg"]).map { file($0) }, at: photosPath)
    try await folder.refresh(.folderOpen)
    try await folder.scrollThroughFolder(expectingThumbnailsOf: remaining + ["z.jpg"])
    let gone = try #require(folder.item(named: "z.jpg"))
    await folder.model.refreshLibrary()

    // This rescan removes z.jpg from the catalog, but the browser hasn't been
    // refreshed yet when the item is read again.
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .scheduled)
    folder.model.loadItemsIfNeeded(ids: [gone.id])
    await waitUntil { folder.model.unavailableItemIDs == [gone.id] }

    #expect(folder.model.unavailableItemIDs == [gone.id])
    #expect(folder.item(gone.id) == nil)
    #expect(folder.model.thumbnails[gone.id] == nil)
}

@MainActor
@Test func failingToOpenAnotherFolderKeepsMyPlaceWithCurrentDetails() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let last = try #require(folder.item(named: "f.jpg"))
    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == "f.jpg" ? 2_000 : 1_000) },
        at: photosPath
    )
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)

    await folder.model.selectFolder(999_999)
    #expect(folder.model.browserError == .folderNotFound)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.shownNames == names)

    folder.model.loadItemsIfNeeded(ids: [last.id])
    await waitUntil { folder.item(last.id)?.modifiedAt == 2_000 }
    #expect(folder.item(last.id)?.modifiedAt == 2_000)
}

// These show the whole window, whose announcements other tests would get.
extension WindowTests {
    /// Scenario "Opening a folder again that couldn't be loaded" in
    /// features/browsing/library-window.feature.
    @Test func tryingAgainOpensTheFolderThatCouldNotBeLoaded() async throws {
        let folder = try await LargeFolder(names: names)
        defer { folder.remove() }
        let model = folder.model
        await model.selectFolder(folder.travel.id)
        folder.pageProbe.setItemReadsFail(true)
        await model.selectFolder(folder.photos.id)
        #expect(model.browserError == .loadFailed)
        #expect(model.folderContents?.folder?.id == folder.travel.id)
        // VoiceOver reads the same error again.
        let errors = model.browserErrorSequence
        await model.loadFailedFolderAgain()
        #expect(model.browserError == .loadFailed)
        #expect(model.browserErrorSequence == errors + 1)

        folder.pageProbe.setItemReadsFail(false)
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }
        try #require(window.pressButton("Try Again to Load the Folder"))
        await waitUntil { model.browserError == nil }
        #expect(model.browserError == nil)
        #expect(model.folderContents?.folder?.id == folder.photos.id)
    }

    /// The same when no folder is shown, because the open one couldn't be loaded again.
    @Test func tryingAgainOpensTheFolderThatIsNoLongerShown() async throws {
        let folder = try await LargeFolder(names: names)
        defer { folder.remove() }
        let model = folder.model
        folder.pageProbe.setItemReadsFail(true)
        await model.refreshLibrary()
        #expect(model.browserError == .loadFailed)
        #expect(model.folderContents == nil)

        folder.pageProbe.setItemReadsFail(false)
        let window = OffscreenWindow(AppShellView(model: model))
        defer { window.close() }
        try #require(window.pressButton("Try Again to Load the Folder"))
        await waitUntil { model.browserError == nil }
        #expect(model.browserError == nil)
        #expect(model.folderContents?.folder?.id == folder.photos.id)
    }
}

/// The open folder left the library, and the root folder in its place can't be loaded.
@MainActor
@Test func tryingAgainOpensTheFolderThatShouldHaveReplacedMine() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let model = folder.model
    model.selectedSource = .folder(999_999)
    folder.pageProbe.setOrderReadsFail(true)
    await model.refreshLibrary()
    #expect(model.browserError == .loadFailed)
    folder.pageProbe.setOrderReadsFail(false)
    await model.loadFailedFolderAgain()
    #expect(model.browserError == nil)
    #expect(model.folderContents?.folder?.isRoot == true)
}

@MainActor
@Test func colorLabelSetDuringARefreshStaysAndKeepsTheThumbnail() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let thumbnails = folder.model.thumbnails.states
    folder.fileSystem.setListing((names + ["g.jpg"]).map { file($0) }, at: photosPath)
    let gate = ReadGate()
    defer { gate.release() }
    folder.probe.afterNextItemsRead { gate.pass() }
    try await folder.refresh(.scheduled)
    await waitUntil { gate.didEnter }

    // The read that is still on its way has the photo without the label.
    await folder.model.setSelectedItemLabel(.red)
    gate.release()
    await waitUntil { folder.model.pendingItemLoads.isEmpty }

    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.item(selected.id)?.colorLabel == .red)
    #expect(folder.model.thumbnails.states == thumbnails)
}

/// The refresh after the refused label only reads the first page, where the photo
/// isn't.
@MainActor
@Test func labelIsSetRightAfterOneThatWasRefused() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("f.jpg")
    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == "f.jpg" ? 2_000 : 1_000) },
        at: photosPath
    )
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    func savedLabel() throws -> Label? {
        try folder.environment.catalogStore.mediaItems(ids: [selected.id]).first?.colorLabel
    }

    await folder.model.setSelectedItemLabel(.red)
    #expect(folder.model.labelError == .itemMoved)
    #expect(try savedLabel() == nil)
    // The label is for what the window shows, so it has to show the new file first.
    #expect(folder.item(selected.id)?.modifiedAt == 2_000)
    #expect(folder.model.selection.isEmpty, "I didn't choose that one")

    folder.model.selectItem(selected.id)
    await folder.model.setSelectedItemLabel(.red)
    #expect(folder.model.labelError == nil)
    #expect(try savedLabel() == .red)
}

@MainActor
@Test func photoISelectWhileALabelIsRefusedStaysSelected() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    // Another place and another file than the refused one.
    folder.fileSystem.setListing(names.map { file($0, modifiedAt: $0 == "e.jpg" ? 3_000 : 1_000) }, at: photosPath)
    try await folder.refresh(.folderOpen)
    let selected = try await folder.scrollAndSelect("f.jpg")
    let other = try #require(folder.item(named: "e.jpg"))
    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == "f.jpg" ? 2_000 : $0 == "e.jpg" ? 3_000 : 1_000) },
        at: photosPath
    )
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    let gate = ReadGate()
    folder.pageProbe.afterNextItemsRead { gate.pass() }
    let labeling = Task { await folder.model.setSelectedItemLabel(.red) }
    await waitUntil { gate.didEnter }
    folder.model.selectItem(other.id)
    gate.release()
    await labeling.value

    #expect(folder.model.labelError == .itemMoved)
    #expect(folder.model.selectedItem?.id == other.id)
    let items = try folder.environment.catalogStore.mediaItems(ids: [selected.id, other.id])
    #expect(items.map(\.colorLabel) == [nil, nil])
}

/// The photo is beyond the first page, and no cell has asked for it yet.
@MainActor
@Test func labelReachesAPhotoThatWasNeverLoaded() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let last = try #require(folder.model.folderContents?.snapshot.itemIDs.last)
    folder.fileSystem.setListing((names + ["g.jpg"]).map { file($0) }, at: photosPath)
    _ = try await folder.environment.indexer.rescanFolder(folder.photos.id, policy: .folderOpen)
    folder.model.selectItem(last)
    #expect(folder.model.selectedItem == nil)

    await folder.model.setSelectedItemLabel(.red)
    #expect(folder.model.labelError == nil)
    #expect(try folder.environment.catalogStore.mediaItems(ids: [last]).map(\.colorLabel) == [.red])
    await waitUntil { folder.model.selectedItem != nil }
    #expect(folder.model.selectedItem?.displayName == "f.jpg")
    #expect(folder.model.selectedItem?.colorLabel == .red)
}

/// Starts a refresh and returns once it has read the first page, but before it
/// shows it. The refresh goes on when the test releases the gate.
@MainActor
private func startRefresh(
    _ refresh: Refresh,
    of folder: LargeFolder
) async -> (gate: ReadGate, task: Task<Void, any Error>) {
    let gate = ReadGate()
    folder.pageProbe.afterNextItemsRead { gate.pass() }
    let task = Task { try await folder.refresh(refresh) }
    await waitUntil { gate.didEnter }
    #expect(gate.didEnter)
    return (gate, task)
}

@MainActor
@Test(arguments: [Refresh.manual, .scheduled])
private func colorLabelSetWhileARefreshReadsThePhotoStays(_ refresh: Refresh) async throws {
    // b.jpg is on the first page, which the refresh reads.
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("b.jpg")
    let thumbnails = folder.model.thumbnails.states
    folder.fileSystem.setListing((names + ["g.jpg"]).map { file($0) }, at: photosPath)

    let running = await startRefresh(refresh, of: folder)
    await folder.model.setSelectedItemLabel(.red)
    running.gate.release()
    try await running.task.value

    #expect(folder.item(selected.id)?.colorLabel == .red)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.model.thumbnails.states == thumbnails)
    // The refresh still shows what it found.
    #expect(folder.model.folderContents?.snapshot.itemIDs.count == names.count + 1)
}

@MainActor
@Test func colorLabelsSetDuringSeveralRefreshesStay() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("b.jpg")

    // `nil` clears the label, which must last as well.
    for label in [Label.red, .green, nil] {
        folder.pageProbe.resetItemReads()
        let running = await startRefresh(.manual, of: folder)
        await folder.model.setSelectedItemLabel(label)
        running.gate.release()
        try await running.task.value

        #expect(folder.item(selected.id)?.colorLabel == label)
        // Starting over for every label would keep a refresh of a huge folder
        // from ever ending while I label photos.
        #expect(folder.pageProbe.itemReadCount == 1)
    }

    // The second refresh starts and ends while the first one is still reading.
    let first = await startRefresh(.manual, of: folder)
    await folder.model.setSelectedItemLabel(.red)
    await folder.model.refreshLibrary()
    #expect(folder.item(selected.id)?.colorLabel == .red)
    first.gate.release()
    try await first.task.value
    #expect(folder.item(selected.id)?.colorLabel == .red)
    await folder.model.refreshLibrary()
    #expect(folder.item(selected.id)?.colorLabel == .red)
}

@MainActor
@Test func folderColorLabelSetDuringARefreshStaysInTheTreeAndTheHeader() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }

    let running = await startRefresh(.manual, of: folder)
    await folder.model.setFolderLabel(.red, for: [folder.photos.id])
    running.gate.release()
    try await running.task.value

    let row = folder.model.folderRows.first { $0.folder.id == folder.photos.id }
    #expect(row?.folder.colorLabel == .red)
    #expect(folder.model.folderContents?.folder?.colorLabel == .red)
}

@MainActor
@Test func laterRefreshShowsTheColorLabelsInTheCatalog() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("b.jpg")
    await folder.model.setSelectedItemLabel(.red)
    await folder.model.setFolderLabel(.red, for: [folder.photos.id])
    // A rescan can also change a label, when it finds that a file was renamed.
    _ = try await folder.environment.undoableChanges.setColorLabels(
        try folder.environment.catalogStore.mediaItems(ids: [selected.id]), label: .green)
    _ = try await folder.environment.undoableChanges.setFolderLabels([folder.photos.id], label: .green)

    await folder.model.refreshLibrary()

    #expect(folder.item(selected.id)?.colorLabel == .green)
    #expect(folder.model.folderContents?.folder?.colorLabel == .green)
}

@MainActor
@Test func colorLabelSetElsewhereAppearsWithoutANewThumbnail() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("b.jpg")
    let thumbnails = folder.model.thumbnails.states
    _ = try await folder.environment.undoableChanges.setColorLabels(
        try folder.environment.catalogStore.mediaItems(ids: [selected.id]), label: .green)

    await folder.model.refreshLibrary()

    #expect(folder.item(selected.id)?.colorLabel == .green)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.model.thumbnails.states == thumbnails)
}

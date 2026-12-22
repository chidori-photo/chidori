import AppKit
import Dispatch
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for features/browsing/folder-refresh.feature.

private let photosPath = "/Volumes/Test/Library/Photos"
private let travelPath = "/Volumes/Test/Library/Travel"

private func file(_ name: String, modifiedAt: Int64 = 1_000) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: modifiedAt)
}

/// The ways an open folder is refreshed.
private enum Refresh: CaseIterable {
    case folderOpen
    case manual
    case scheduled
    case reindex

    static let rescans: [Refresh] = [.folderOpen, .manual, .scheduled]
}

/// Gives every file its own fingerprint, except that z.jpg has the content of
/// e.jpg, so z.jpg can stand for e.jpg after a rename.
private struct NameHasher: ContentHasher {
    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        let fileName = path.split(separator: "/").last.map(String.init) ?? path
        let name = fileName == "z.jpg" ? "e.jpg" : fileName
        let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
        let padding = String(repeating: "0", count: max(0, 64 - hex.count))
        return try ContentFingerprint(fileSize: 100, sha256: String((padding + hex).suffix(64)))
    }
}

/// Returns different bytes on every call, so a test can tell a new thumbnail
/// from one that was kept.
private final class NumberedThumbnailGenerator: ThumbnailGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: UInt8 = 0

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        let number = lock.withLock {
            calls += 1
            return calls
        }
        return Data([0xFF, 0xD8, 0xFF, 0xE0, number, 0xFF, 0xD9])
    }
}

/// Reads `new.jpg` only after the gate opens, which keeps a rescan running.
private struct GatedDecoder: ImageDecoder {
    let gate: AppTestGate

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        if path.hasSuffix("new.jpg") {
            await gate.wait()
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

/// Photos is open and shows its first two files; Travel is empty. Both are
/// indexed, and the page size is two.
@MainActor
private struct LargeFolder {
    let model: AppModel
    let environment: AppEnvironment
    let probe: BrowserReadProbe
    let fileSystem: FakeFileSystem
    let photos: Folder
    let travel: Folder
    let directory: URL

    init(names: [String], decoderGate: AppTestGate? = nil) async throws {
        directory = try makeTemporaryDirectory()
        fileSystem = FakeFileSystem([photosPath: names.map { file($0) }, travelPath: []])
        let gate = decoderGate ?? AppTestGate()
        if decoderGate == nil {
            gate.open()
        }
        let base = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            decoder: GatedDecoder(gate: gate),
            hasher: NameHasher(),
            thumbnailGenerator: NumberedThumbnailGenerator(),
            folderPageSize: 2
        )
        try addLibraryRoot(to: base)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try base.chooseIndexSubtrees.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Travel")),
        ])
        _ = try await base.indexer.runNextJob()
        let folders = try base.catalogStore.folders()
        photos = try #require(folders.first { $0.path.displayPath == "Library/Photos" })
        travel = try #require(folders.first { $0.path.displayPath == "Library/Travel" })

        // Only reads of single items go through the probe, not folder pages.
        let probe = BrowserReadProbe(base: base.catalogStore)
        let environment = AppEnvironment(
            catalogStore: base.catalogStore,
            folderLocationResolver: base.folderLocationResolver,
            addRootFolder: base.addRootFolder,
            chooseIndexScope: base.chooseIndexScope,
            chooseIndexSubtrees: base.chooseIndexSubtrees,
            getIndexCoverage: base.getIndexCoverage,
            getVolumeStatus: base.getVolumeStatus,
            getLibrarySnapshot: base.getLibrarySnapshot,
            getLibraryFolders: base.getLibraryFolders,
            getFolderContents: base.getFolderContents,
            getFolderContentsPage: base.getFolderContentsPage,
            getMediaItems: GetMediaItems(store: probe),
            setFolderColorLabel: base.setFolderColorLabel,
            setMediaItemColorLabels: base.setMediaItemColorLabels,
            reshuffleFolderOrder: base.reshuffleFolderOrder,
            resolveMediaItemAction: base.resolveMediaItemAction,
            mediaItemActionPerformer: base.mediaItemActionPerformer,
            indexer: base.indexer,
            thumbnailService: base.thumbnailService,
            thumbnailRequestBuilder: base.thumbnailRequestBuilder
        )
        self.probe = probe
        self.environment = environment
        model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
        await model.start()
        await model.selectFolder(photos.id)
    }

    /// Loads every file's details and thumbnail, as scrolling to the end does.
    /// Missing files never get a thumbnail, so a test with one says which do.
    func scrollThroughFolder(expectingThumbnailsOf names: [String]? = nil) async throws {
        let ids = try #require(model.folderContents?.snapshot.itemIDs)
        model.loadItemsIfNeeded(ids: ids)
        await waitUntil { model.folderContents?.items.count == ids.count }
        for item in model.folderContents?.items ?? [] {
            model.requestThumbnail(for: item)
        }
        let expected = items.filter { names?.contains($0.displayName) ?? true }
        await waitUntil { expected.allSatisfy { thumbnail(of: $0.id) != nil } }
    }

    /// Scrolls through the folder and selects the file called `name`.
    func scrollAndSelect(_ name: String) async throws -> MediaItem {
        try await scrollThroughFolder()
        let selected = try #require(item(named: name))
        model.selectItem(selected.id)
        return selected
    }

    func refresh(_ kind: Refresh) async throws {
        switch kind {
        case .folderOpen:
            await model.selectFolder(photos.id)
        case .manual:
            // A manual refresh reads the catalog again but not the disk, so
            // the change has to reach the catalog first.
            _ = try await environment.indexer.rescanFolder(photos.id, policy: .folderOpen)
            await model.refreshLibrary()
        case .scheduled:
            await model.rescanIndexedFolders(policy: .scheduled)
        case .reindex:
            await model.indexFolder(photos.id)
        }
    }

    var items: [MediaItem] { model.folderContents?.items ?? [] }
    var shownNames: [String] { items.map(\.displayName) }

    func item(named name: String) -> MediaItem? {
        items.first { $0.displayName == name }
    }

    func item(_ id: Int64) -> MediaItem? {
        items.first { $0.id == id }
    }

    func thumbnail(of id: Int64) -> Data? {
        if case .loaded(let data)? = model.thumbnailStates[id] {
            return data
        }
        return nil
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

private let names = ["b.jpg", "c.jpg", "d.jpg", "e.jpg", "f.jpg"]

@MainActor
@Test(arguments: Refresh.rescans)
private func refreshKeepsSelectionLoadedItemsAndThumbnails(_ refresh: Refresh) async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let thumbnails = folder.model.thumbnailStates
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
    #expect(folder.model.thumbnailStates == thumbnails)
}

@MainActor
@Test func scrollingDuringTheFolderOpenRescanIsKept() async throws {
    let gate = AppTestGate()
    let folder = try await LargeFolder(names: names, decoderGate: gate)
    defer { folder.remove() }
    await folder.model.selectFolder(folder.travel.id)
    folder.fileSystem.setListing((names + ["new.jpg"]).map { file($0) }, at: photosPath)

    let opening = Task { await folder.model.selectFolder(folder.photos.id) }
    await waitUntil {
        folder.model.isRescanning && folder.model.folderContents?.folder.id == folder.photos.id
    }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let thumbnails = folder.model.thumbnailStates
    gate.open()
    await opening.value

    #expect(folder.model.folderContents?.snapshot.itemIDs.count == names.count + 1)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.shownNames == names)
    #expect(folder.model.thumbnailStates == thumbnails)
}

@MainActor
@Test(arguments: Refresh.allCases, ["b.jpg", "e.jpg"])
private func changedSelectedFileStaysSelectedWithNewDetailsAndThumbnail(
    _ refresh: Refresh,
    selecting name: String
) async throws {
    // b.jpg is on the first page, which every refresh reads; e.jpg isn't.
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect(name)
    let oldThumbnail = try #require(folder.thumbnail(of: selected.id))
    var others = folder.model.thumbnailStates
    others.removeValue(forKey: selected.id)

    folder.fileSystem.setListing(
        names.map { file($0, modifiedAt: $0 == name ? 2_000 : 1_000) },
        at: photosPath
    )
    try await folder.refresh(refresh)
    await waitUntil { folder.item(selected.id)?.modifiedAt == 2_000 }

    #expect(folder.model.selectedItemID == selected.id)
    let changed = try #require(folder.item(selected.id))
    #expect(changed.modifiedAt == 2_000)
    // The old thumbnail is gone, so the grid requests a new one.
    #expect(folder.model.thumbnailStates == others)
    folder.model.requestThumbnail(for: changed)
    await waitUntil { folder.thumbnail(of: selected.id) != nil }
    #expect(folder.thumbnail(of: selected.id) != oldThumbnail)
    #expect(folder.model.selectedItemID == selected.id)
}

@MainActor
@Test func selectedItemThatLeftTheFolderIsDeselected() async throws {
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
    await waitUntil { folder.item(renamed.id)?.displayName != "e.jpg" }

    #expect(folder.model.folderContents?.snapshot.itemIDs.contains(selected.id) == false)
    #expect(folder.model.selectedItemID == nil)
    #expect(folder.item(selected.id) == nil)
    #expect(folder.model.thumbnailStates[selected.id] == nil)
    #expect(remaining.allSatisfy { name in
        folder.item(named: name).map { folder.thumbnail(of: $0.id) != nil } == true
    })
}

/// Shows the folder in a real collection view that is only tall enough for a
/// few rows, and passes model changes on as SwiftUI would. It doesn't prefetch,
/// so a test sees what displaying a cell does by itself.
@MainActor
private final class SmallGrid {
    let model: AppModel
    let coordinator: ThumbnailGridView.Coordinator
    let collectionView = ThumbnailCollectionView()
    let scrollView = NSScrollView()
    /// Never shown. AppKit only lays out cells while scrolling in a window.
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
        styleMask: .borderless,
        backing: .buffered,
        defer: true
    )

    init(model: AppModel) {
        self.model = model
        coordinator = ThumbnailGridView.Coordinator(model: model, layout: .grid)
        let flowLayout = NSCollectionViewFlowLayout()
        flowLayout.itemSize = NSSize(width: 168, height: 198)
        collectionView.collectionViewLayout = flowLayout
        collectionView.register(
            ThumbnailCollectionItem.self,
            forItemWithIdentifier: ThumbnailCollectionItem.identifier
        )
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        scrollView.documentView = collectionView
        coordinator.collectionView = collectionView
        window.contentView = scrollView
    }

    func update() {
        guard let contents = model.folderContents else {
            return
        }
        coordinator.update(
            folderID: contents.folder.id,
            snapshot: contents.snapshot,
            snapshotRevision: model.folderSnapshotRevision,
            items: contents.items,
            states: model.thumbnailStates,
            unavailableItemIDs: model.unavailableItemIDs,
            selectedItemID: model.selectedItemID,
            accessibilityLabel: "Items"
        )
        collectionView.layoutSubtreeIfNeeded()
    }

    /// How far down the grid is scrolled.
    var offset: CGFloat { scrollView.contentView.bounds.origin.y }

    func scrollToEnd() {
        scroll(toOffset: collectionView.frame.height - 300)
    }

    func scrollToStart() {
        scroll(toOffset: 0)
    }

    private func scroll(toOffset y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        collectionView.layoutSubtreeIfNeeded()
    }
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
    #expect(grid.collectionView.selectionIndexPaths == [IndexPath(item: 50, section: 0)])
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
    #expect(folder.model.thumbnailStates[gone.id] == nil)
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

@MainActor
@Test func colorLabelSetDuringARefreshStaysAndKeepsTheThumbnail() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("e.jpg")
    let thumbnails = folder.model.thumbnailStates
    folder.fileSystem.setListing((names + ["g.jpg"]).map { file($0) }, at: photosPath)
    let readFinished = DispatchSemaphore(value: 0)
    let entered = OpenCounter()
    folder.probe.afterNextItemsRead {
        entered.increment()
        readFinished.wait()
    }
    try await folder.refresh(.scheduled)
    await waitUntil { entered.value == 1 }
    #expect(entered.value == 1)

    // The read that is still on its way has the photo without the label.
    await folder.model.setSelectedItemLabel(.red)
    readFinished.signal()
    await waitUntil { folder.model.pendingItemLoads.isEmpty }

    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.item(selected.id)?.colorLabel == .red)
    #expect(folder.model.thumbnailStates == thumbnails)
}

@MainActor
@Test func colorLabelSetElsewhereAppearsWithoutANewThumbnail() async throws {
    let folder = try await LargeFolder(names: names)
    defer { folder.remove() }
    let selected = try await folder.scrollAndSelect("b.jpg")
    let thumbnails = folder.model.thumbnailStates
    _ = try folder.environment.setMediaItemColorLabels.execute(ids: [selected.id], label: .green)

    await folder.model.refreshLibrary()

    #expect(folder.item(selected.id)?.colorLabel == .green)
    #expect(folder.model.selectedItemID == selected.id)
    #expect(folder.model.thumbnailStates == thumbnails)
}

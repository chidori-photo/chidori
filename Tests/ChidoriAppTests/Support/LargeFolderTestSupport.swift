import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let travelPath = "/Volumes/Test/Library/Travel"

@MainActor
extension OpenFolderContents {
    /// The loaded items in the order of the folder. The app itself never needs
    /// all of them, and looking up every ID would take long in a huge folder.
    var items: [MediaItem] { snapshot.itemIDs.compactMap { loadedItems[$0] } }
}

@MainActor
extension AppModel {
    /// Whether a folder waits to be checked, or is being checked.
    var isAboutToCheck: Bool {
        var waiting = waitingFolderChecks
        return isRescanning || waiting.takeNext() != nil
    }
}

/// The ways an open folder is refreshed.
enum Refresh: CaseIterable {
    case folderOpen
    case manual
    case scheduled
    case reindex

    static let rescans: [Refresh] = [.folderOpen, .manual, .scheduled]
}

/// Gives every file its own fingerprint, except that z.jpg has the content of
/// e.jpg, so z.jpg can stand for e.jpg after a rename.
private struct NameHasher: ContentHasher {
    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let fileName = path.split(separator: "/").last.map(String.init) ?? path
        let name = fileName == "z.jpg" ? "e.jpg" : fileName
        let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
        let padding = String(repeating: "0", count: max(0, 64 - hex.count))
        return try ContentFingerprint(fileSize: size, sha256: String((padding + hex).suffix(64)))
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
        spec: ThumbnailSpec,
        cancellation: ReadCancellation
    ) throws -> Data {
        let number = lock.withLock {
            calls += 1
            return calls
        }
        return Data([0xFF, 0xD8, 0xFF, 0xE0, number, 0xFF, 0xD9])
    }
}

/// Photos is open and shows its first two files; Travel is empty unless a test says
/// otherwise. Both are indexed, and the page size is two.
@MainActor
struct LargeFolder {
    nonisolated static let photosPath = "/Volumes/Test/Library/Photos"

    nonisolated static func file(_ name: String, modifiedAt: Int64 = 1_000) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: modifiedAt)
    }

    let model: AppModel
    let environment: AppEnvironment
    /// Sees the reads of single items, but not those of folder pages.
    let probe: BrowserReadProbe
    /// Sees the reads of a folder's order and first page.
    let pageProbe: BrowserReadProbe
    let fileSystem: FakeFileSystem
    let photos: Folder
    let travel: Folder
    let directory: URL

    init(
        names: [String],
        travelNames: [String] = [],
        decoderGate: AppTestGate? = nil,
        // The same, and it says when the rescan has listed the folder.
        newPhotoGate: ReadGate? = nil,
        hasher: (any ContentHasher)? = nil,
        thumbnailGenerator: any ThumbnailGenerator = NumberedThumbnailGenerator(),
        thumbnailDecoder: any ThumbnailDecoder = FakeThumbnailDecoder(),
        maxDecodes: Int = 4,
        largePhotoLoader: any LargePhotoLoader = NumberedPhotoLoader(),
        clock: any CatalogClock = FakeClock(1_234),
        thumbnailMountResolver: (any VolumeMountResolver)? = nil,
        memoryPressure: FakeMemoryPressure = FakeMemoryPressure(),
        userWaits: UserWaits? = nil,
        // Runs inside each change that gave photos something, in place of what the app does then.
        newlyAnnotated: (@Sendable (CatalogIndexer, [Int64]) -> Void)? = nil,
        loadedItemLimit: Int = 5_000,
        labelLimit: Int = AppModel.labelLimit,
        thumbnailLimit: Int = 4_096,
        thumbnailByteLimit: Int64 = 1 << 30
    ) async throws {
        directory = try makeTemporaryDirectory()
        fileSystem = FakeFileSystem([Self.photosPath: names.map { Self.file($0) }, travelPath: travelNames.map { Self.file($0) }])
        let gate = decoderGate ?? AppTestGate()
        if decoderGate == nil {
            gate.open()
        }
        let base = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            // A closed gate keeps a rescan running.
            decoder: FakeDecoder(before: {
                if $0.hasSuffix("new.jpg") {
                    gate.blockUntilOpen()
                    newPhotoGate?.pass()
                }
            }),
            hasher: hasher ?? NameHasher(),
            userWaits: userWaits,
            clock: clock,
            thumbnailGenerator: thumbnailGenerator,
            largePhotoLoader: largePhotoLoader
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

        var undoableChanges = base.undoableChanges
        if let newlyAnnotated {
            let database = try #require(base.catalogStore as? any CatalogWriter & KeywordCatalog)
            undoableChanges = UndoableChanges(keywords: database, writer: database, eventLog: nil) { [indexer = base.indexer] in
                newlyAnnotated(indexer, $0)
            }
        }
        let probe = BrowserReadProbe(base: base.catalogStore)
        let pageProbe = BrowserReadProbe(base: base.catalogStore)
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
            listSubfolders: base.listSubfolders,
            getFolderContents: base.getFolderContents,
            getFolderContentsPage: GetFolderContentsPage(store: pageProbe, pageSize: 2),
            getMediaItems: GetMediaItems(store: probe),
            setFolderColorLabel: base.setFolderColorLabel,
            undoableChanges: undoableChanges,
            photoKeywords: base.photoKeywords,
            filterMediaItems: base.filterMediaItems,
            shuffle: base.shuffle,
            resolveMediaItemAction: base.resolveMediaItemAction,
            mediaItemActionPerformer: base.mediaItemActionPerformer,
            indexer: base.indexer,
            clock: base.clock,
            thumbnailService: base.thumbnailService,
            // One of its own, so that it doesn't know the mount path yet, as after a launch.
            thumbnailRequestBuilder: thumbnailMountResolver.map {
                ThumbnailRequestBuilder(store: base.catalogStore, mountResolver: $0)
            } ?? base.thumbnailRequestBuilder,
            thumbnailDecoding: ThumbnailDecoding(decoder: thumbnailDecoder, maxDecodes: maxDecodes),
            largePhotos: base.largePhotos,
            observeMemoryPressure: memoryPressure.observe
        )
        self.probe = probe
        self.pageProbe = pageProbe
        self.environment = environment
        model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            thumbnailMemoryByteLimit: thumbnailByteLimit,
            thumbnailMemoryCountLimit: thumbnailLimit,
            loadedItemLimit: loadedItemLimit,
            labelLimit: labelLimit
        )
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
            // the change has to reach the catalog first. A check that began because
            // a thumbnail showed another file would be ended by this one.
            await waitUntil { !model.isAboutToCheck }
            _ = try await environment.indexer.rescanFolder(photos.id, policy: .folderOpen)
            await model.refreshLibrary()
        case .scheduled:
            await model.rescanIndexedFolders()
            // It leaves indexed photos to later.
            try await environment.readPhotosThatAreLeft()
        case .reindex:
            await model.indexFolders([photos.id], again: true)
        }
    }

    /// Reads the open folder again, and does this once its photos are read but not shown yet.
    func refresh(meanwhile doNext: () async throws -> Void) async throws {
        // Saving the selection reads the paths of its photos with the same probe.
        await waitUntil { model.browserStatePendingKeyFetches.isEmpty }
        let gate = ReadGate()
        defer { gate.release() }
        pageProbe.afterNextItemsRead { gate.pass() }
        let refresh = Task { await model.refreshLibrary() }
        await waitUntil { gate.didEnter }
        try await doNext()
        gate.release()
        await refresh.value
    }

    var items: [MediaItem] { model.folderContents?.items ?? [] }
    var shownNames: [String] { items.map(\.displayName) }

    func item(named name: String) -> MediaItem? {
        items.first { $0.displayName == name }
    }

    func item(_ id: Int64) -> MediaItem? {
        items.first { $0.id == id }
    }

    /// The pixels of a photo's thumbnail.
    func thumbnail(of id: Int64) -> Data? {
        if case .loaded(let thumbnail)? = model.thumbnails[id] {
            return thumbnail.photo.pixels
        }
        return nil
    }

    /// Whether every one of these photos can be shown with its name and thumbnail.
    func showsDetailsAndThumbnails(of ids: [Int64]) -> Bool {
        !ids.isEmpty && ids.allSatisfy { item($0) != nil && thumbnail(of: $0) != nil }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Shows the folder in a real collection view that is only tall enough for a
/// few rows, and passes model changes on as SwiftUI would. It doesn't prefetch,
/// so a test sees what displaying a cell does by itself.
@MainActor
final class SmallGrid {
    let model: AppModel
    let coordinator: ThumbnailGridView.Coordinator
    let collectionView = ThumbnailCollectionView()
    let scrollView = NSScrollView()
    /// Never shown. AppKit only lays out cells while scrolling in a window.
    let window: NSWindow

    init(model: AppModel, layout: ThumbnailGridViewLayout = .grid) {
        self.model = model
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: layout == .grid
                ? 300 : ThumbnailGridMetrics.filmstripHeight(
                    side: ThumbnailGridMetrics.defaultFilmstripSide, scrollerStyle: .overlay)),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        coordinator = ThumbnailGridView.Coordinator(model: model, layout: layout)
        let flowLayout = NSCollectionViewFlowLayout()
        flowLayout.itemSize = NSSize(width: 168, height: 198)
        collectionView.collectionViewLayout = layout == .filmstrip
            ? FilmstripLayout(side: ThumbnailGridMetrics.defaultFilmstripSide) : flowLayout
        collectionView.register(
            ThumbnailCollectionItem.self,
            forItemWithIdentifier: ThumbnailCollectionItem.identifier
        )
        collectionView.coordinator = coordinator
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        scrollView.documentView = collectionView
        coordinator.collectionView = collectionView
        coordinator.place.observeScroll(in: scrollView)
        window.contentView = scrollView
    }

    func update(layingOut: Bool = true) {
        guard let contents = model.folderContents else {
            return
        }
        coordinator.update(
            source: contents.source,
            snapshot: contents.snapshot,
            snapshotRevision: model.folderSnapshotRevision,
            loadedItems: contents.loadedItems,
            unavailableItemIDs: model.unavailableItemIDs,
            selection: model.selection,
            thumbnailSize: coordinator.layout == .grid ? model.thumbnailSize : model.filmstripSize.drawn,
            accessibilityLabel: "Items"
        )
        if layingOut {
            collectionView.layoutSubtreeIfNeeded()
        }
    }

    /// The photos in view, in their order. AppKit returns a set, whose order changes from one
    /// call to the next.
    var shownItemIDs: [Int64] {
        let ids = model.folderContents?.snapshot.itemIDs ?? []
        return collectionView.indexPathsForVisibleItems().sorted().map { ids[$0.item] }
    }

    /// Scrolls the filmstrip sideways.
    func scroll(toDistance x: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: x, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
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

    func scroll(toOffset y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        collectionView.layoutSubtreeIfNeeded()
    }
}

extension AppEnvironment {
    /// Reads the photos that have no fingerprint yet, as chidori does minutes after a check.
    func readPhotosThatAreLeft() async throws {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        try await indexer.rescanScheduledFolders(&rescan)
    }
}

@MainActor
extension AppModel {
    /// Shows a folder as if it had just been read from the catalog.
    func showFolderContents(_ loaded: FolderContents) {
        showFolderContents(ReadPhotos(loaded), readAfter: replacedItems.now)
    }
}

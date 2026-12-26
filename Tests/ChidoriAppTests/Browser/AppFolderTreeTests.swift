import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for "Folder tree follows changes while the user browses" and "Progress
// stays current while the folder tree catches up" in
// features/browsing/library-browser.feature.

/// Where the array keeps its elements in memory. Two arrays share an address
/// only while one is an unmodified copy of the other, so this tells a reused
/// tree from an equal one that was built again.
private func storageAddress(of nodes: [OutlineNodeSnapshot<Int64>]) -> UnsafeRawPointer? {
    nodes.withUnsafeBytes { $0.baseAddress }
}

@MainActor
@Test func selectingAFolderReusesTheFolderTree() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photos = FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000)
    let zebras = FileEntry(name: "Zebras", kind: .directory, fileSize: nil, modifiedAt: 1_000)
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library": [photos, zebras]])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
    await model.start()

    let before = model.folderNodes
    #expect(before.first?.children.map(\.title) == ["Photos", "Zebras"])
    let photosID = try #require(before.first?.children.first?.id)

    await model.selectFolder(photosID)
    #expect(model.selectedFolderID == photosID)
    #expect(storageAddress(of: model.folderNodes) == storageAddress(of: before))

    // A tree that is kept must still follow every change to the folders.
    await model.setFolderLabel(.red, for: [photosID])
    #expect(model.folderNodes.first?.children.first?.accessibilityLabel == "Photos, Indexed, Red label")

    let added = FileEntry(name: "Added", kind: .directory, fileSize: nil, modifiedAt: 1_000)
    fileSystem.setListing([added, photos, zebras], at: "/Volumes/Test/Library")
    let rootID = try #require(before.first?.id)
    await model.selectFolder(rootID)
    #expect(model.folderNodes.first?.children.map(\.title) == ["Added", "Photos", "Zebras"])
    #expect(model.folderNodes.first?.children.first?.mark?.text == "Not indexed")
    #expect(model.folderNodes.first?.mark?.text == "Partly indexed")

    let addedID = try #require(model.folderNodes.first?.children.first?.id)
    await model.indexFolders([addedID])
    #expect(model.folderNodes.first?.children.first?.mark?.text == "Indexed")
    #expect(model.folderNodes.first?.mark?.text == "Indexed")
}

/// Reads files whose path contains `marker` only after the gate opens.
private struct HeldDecoder: ImageDecoder {
    let marker: String
    let gate: AppTestGate

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        if path.contains(marker) {
            gate.blockUntilOpen()
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

/// Indexing that found the folders First and Second in the root folder, has
/// finished all but Second, and waits there until the gate opens.
@MainActor
private struct HeldIndexing {
    let model: AppModel
    let gate = AppTestGate()
    let directory: URL
    let job: Task<Void, Never>

    init(folderListInterval: Duration) async throws {
        directory = try makeTemporaryDirectory()
        let photo = FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem([
                "/Volumes/Test/Library": ["First", "Second"].map {
                    FileEntry(name: $0, kind: .directory, fileSize: nil, modifiedAt: 1_000)
                },
                "/Volumes/Test/Library/First": [photo],
                "/Volumes/Test/Library/Second": [photo],
            ]),
            decoder: HeldDecoder(marker: "Second", gate: gate)
        )
        try addLibraryRoot(to: environment)
        let model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            folderListInterval: folderListInterval,
            scheduledRescansEnabled: false
        )
        await model.start()
        self.model = model
        job = Task { await model.indexEverything() }
        await waitUntil { model.currentSnapshot?.coverage?.indexedFolderCount == 2 }
    }

    var treeMarks: [String?] {
        guard let root = model.folderNodes.first else {
            return []
        }
        // As the rows show them.
        return ([root] + root.children).map { (model.indexingMarks[$0.id] ?? $0.mark)?.text }
    }

    func finish() async {
        gate.open()
        await job.value
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Test func countsChangeWithoutReloadingTheFolderList() async throws {
    let indexing = try await HeldIndexing(folderListInterval: .seconds(3_600))
    let model = indexing.model

    let coverage = model.currentSnapshot?.coverage
    #expect(coverage?.indexedFolderCount == 2)
    #expect(coverage?.indexingFolderCount == 1)
    // The tree still shows what was known when indexing started.
    #expect(indexing.treeMarks == ["Indexing"])
    // The open folder has no photos of its own, so only its state changed.
    await waitUntil { model.folderContents?.folder?.indexState == .indexed }
    #expect(model.folderContents?.folder?.indexState == .indexed)
    #expect(!model.isReadingOpenFolder)
    // A folder inside it is being read, although the tree doesn't show that one yet.
    #expect(model.openFolderMark == .indexing)

    await indexing.finish()
    #expect(indexing.treeMarks == ["Indexed", "Indexed", "Indexed"])
}

@MainActor
@Test func folderListCatchesUpAlthoughTheCountsNoLongerChange() async throws {
    let indexing = try await HeldIndexing(folderListInterval: .milliseconds(200))

    await waitUntil { indexing.treeMarks == ["Indexing", "Indexed", "Indexing"] }
    #expect(indexing.model.isIndexing)
    #expect(indexing.treeMarks == ["Indexing", "Indexed", "Indexing"])
    await indexing.finish()
}

/// A label set while the folder list is being read isn't lost when the older
/// list arrives.
@MainActor
@Test func labelSetDuringAFolderListReadStays() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let base = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    try addLibraryRoot(to: base)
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
        getLibraryFolders: GetLibraryFolders(store: probe),
        listSubfolders: base.listSubfolders,
        getFolderContents: base.getFolderContents,
        getFolderContentsPage: base.getFolderContentsPage,
        getMediaItems: base.getMediaItems,
        setFolderColorLabel: base.setFolderColorLabel,
        undoableChanges: base.undoableChanges,
        photoKeywords: base.photoKeywords,
        filterMediaItems: base.filterMediaItems,
        shuffle: base.shuffle,
        resolveMediaItemAction: base.resolveMediaItemAction,
        mediaItemActionPerformer: base.mediaItemActionPerformer,
        indexer: base.indexer,
        thumbnailService: base.thumbnailService,
        thumbnailRequestBuilder: base.thumbnailRequestBuilder,
        thumbnailDecoding: base.thumbnailDecoding,
        largePhotos: base.largePhotos
    )
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
    await model.start()
    let rootID = try #require(model.folderNodes.first?.id)

    // Changes the row that the read returns, so the list isn't just equal.
    _ = try base.chooseIndexScope.execute(.everything)
    let gate = AppTestGate()
    let readReached = OpenCounter()
    probe.afterNextFolderListRead {
        readReached.increment()
        gate.blockUntilOpen()
    }
    let reading = Task { await model.refreshLibrary() }
    await waitUntil { readReached.value == 1 }
    await model.setFolderLabel(.red, for: [rootID])
    gate.open()
    await reading.value

    #expect(model.folderNodes.first?.accessibilityLabel == "Library, Waiting to be indexed, Red label")
}

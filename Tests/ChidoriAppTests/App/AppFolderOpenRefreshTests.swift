import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for the "refreshes only what changed" scenarios in
// features/app/folder-open-rescans.feature.

private let photosPath = "/Volumes/Test/Library/Photos"
private let otherPath = "/Volumes/Test/Library/Other"

private func file(_ name: String, size: Int64 = 100) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: 1_000)
}

private func directory(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

/// Holds metadata reads while closed, which keeps a rescan running until the
/// test opens it.
private final class HeldDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var held = false
    private var waiting = false

    var isWaiting: Bool { lock.withLock { waiting } }

    func setHeld(_ value: Bool) {
        lock.withLock { held = value }
    }

    private func beginWait() -> Bool {
        lock.withLock {
            waiting = held
            return held
        }
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        while beginWait() {
            Thread.sleep(forTimeInterval: 0.002)
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

/// A started app model over a catalog with two indexed folders, Photos
/// (`a.jpg`) and Other (`o.jpg`).
@MainActor
private struct OpenedLibrary {
    let model: AppModel
    let environment: AppEnvironment
    let probe: BrowserReadProbe
    let fileSystem: FakeFileSystem
    let decoder: HeldDecoder
    let mountResolver: MutableMountResolver
    let generator: FakeThumbnailGenerator
    let photos: Folder
    let other: Folder
    let directory: URL

    init() async throws {
        directory = try makeTemporaryDirectory()
        fileSystem = FakeFileSystem([photosPath: [file("a.jpg")], otherPath: [file("o.jpg")]])
        decoder = HeldDecoder()
        mountResolver = MutableMountResolver("/Volumes/Test")
        generator = FakeThumbnailGenerator()
        let base = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            decoder: decoder,
            mountResolver: mountResolver,
            thumbnailGenerator: generator
        )
        try addLibraryRoot(to: base)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try base.chooseIndexSubtrees.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Other")),
        ])
        _ = try await base.indexer.runNextJob()
        let folders = try base.catalogStore.folders()
        photos = try #require(folders.first { $0.path.displayPath == "Library/Photos" })
        other = try #require(folders.first { $0.path.displayPath == "Library/Other" })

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
            getFolderContentsPage: GetFolderContentsPage(store: probe),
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
        self.probe = probe
        self.environment = environment
        model = AppModel(openEnvironment: { environment })
        await model.start()
    }

    /// Opens a folder and reports how often the grid was reloaded. Showing the
    /// folder's cataloged items is one reload; a refresh after the rescan adds
    /// another.
    func open(_ folder: Folder) async -> Int {
        probe.resetFolderListReads()
        let before = model.folderSnapshotRevision
        await model.selectFolder(folder.id)
        return model.folderSnapshotRevision - before
    }

    var shownNames: [String]? { model.folderContents?.items.map(\.displayName) }

    func row(_ path: String) -> Folder? {
        model.folderRows.map(\.folder).first { $0.path.displayPath == path }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Test func openingUnchangedFolderRefreshesNothingAfterTheRescan() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }

    let gridReloads = await library.open(library.photos)

    #expect(library.fileSystem.listedPaths.last == photosPath)
    #expect(library.probe.folderListReads == 0)
    #expect(gridReloads == 1)
    #expect(library.shownNames == ["a.jpg"])
    #expect(!library.model.isRescanning)
}

@MainActor
@Test func openingFolderWithItemChangesReloadsOnlyItsContents() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }

    // Added.
    library.fileSystem.setListing([file("a.jpg"), file("b.jpg")], at: photosPath)
    #expect(await library.open(library.photos) == 2)
    #expect(library.probe.folderListReads == 0)
    #expect(library.shownNames == ["a.jpg", "b.jpg"])

    // Changed.
    library.fileSystem.setListing([file("a.jpg", size: 250), file("b.jpg")], at: photosPath)
    #expect(await library.open(library.photos) == 2)
    #expect(library.probe.folderListReads == 0)
    #expect(library.model.folderContents?.items.map(\.fileSize) == [250, 100])

    // Missing.
    library.fileSystem.setListing([file("a.jpg", size: 250)], at: photosPath)
    #expect(await library.open(library.photos) == 2)
    #expect(library.probe.folderListReads == 0)
    #expect(library.model.folderContents?.items.map(\.isMissing) == [false, true])

    // Restored, with the same size and modification date as before.
    library.fileSystem.setListing([file("a.jpg", size: 250), file("b.jpg")], at: photosPath)
    #expect(await library.open(library.photos) == 2)
    #expect(library.probe.folderListReads == 0)
    #expect(library.model.folderContents?.items.map(\.isMissing) == [false, false])
}

@MainActor
@Test func openingFolderWithNewSubfolderReloadsOnlyTheFolderList() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setListing([file("a.jpg"), directory("New")], at: photosPath)
    let notIndexedBefore = library.model.currentSnapshot?.coverage?.notIndexedFolderCount

    let gridReloads = await library.open(library.photos)

    // Nothing else can run on the main actor until the next `await`, so this is
    // still the state before chidori indexes the new folder.
    #expect(library.row("Library/Photos/New")?.indexState == .notIndexed)
    #expect(library.probe.folderListReads == 1)
    #expect(gridReloads == 1)
    // Coverage counts the new folder too.
    let notIndexedAfter = library.model.currentSnapshot?.coverage?.notIndexedFolderCount
    #expect(notIndexedAfter == notIndexedBefore.map { $0 + 1 })

    // Indexing the new folder leaves the open one alone.
    let revision = library.model.folderSnapshotRevision
    await waitUntil {
        library.row("Library/Photos/New")?.indexState == .indexed && !library.model.isIndexing
    }
    #expect(library.row("Library/Photos/New")?.indexState == .indexed)
    #expect(library.model.folderSnapshotRevision == revision)
}

@MainActor
@Test func openingFolderWithNewSubfolderAndItemReloadsBoth() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setListing(
        [file("a.jpg"), file("b.jpg"), directory("New")],
        at: photosPath
    )

    let gridReloads = await library.open(library.photos)

    #expect(library.row("Library/Photos/New") != nil)
    #expect(library.shownNames == ["a.jpg", "b.jpg"])
    #expect(library.probe.folderListReads == 1)
    #expect(gridReloads == 2)
}

@MainActor
@Test func openingAFolderThatWaitsForAPausedJobDoesNotCheckIt() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    _ = try library.environment.chooseIndexSubtrees.execute([
        FolderLocation(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            relativePath: library.photos.path),
    ])
    _ = try writer.startNextIndexJob()
    _ = try writer.interruptActiveIndexJob()
    await library.model.refreshLibrary()
    #expect(library.row("Library/Photos")?.indexState == .stale)
    library.fileSystem.resetCalls()

    #expect(await library.open(library.photos) == 1, "the photos are shown once")
    #expect(library.fileSystem.listedPaths.isEmpty)
    #expect(library.model.folderContents?.folder?.indexState == .stale)
}

@MainActor
@Test func openingAFolderDuringAnOutageLeavesItsStateAlone() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.mountResolver.setPath(nil)

    _ = await library.open(library.photos)

    #expect(library.model.rescanError == .volumeUnavailable)
    #expect(library.row("Library/Photos")?.indexState == .indexed)
    #expect(library.model.folderContents?.folder?.indexState == .indexed)
    #expect(library.shownNames == ["a.jpg"])
}

@MainActor
@Test func cancelledFolderOpenRescanLeavesTheStateAlone() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setListing([file("a.jpg"), file("b.jpg")], at: photosPath)
    library.decoder.setHeld(true)
    // Canceling doesn't end the read itself.
    defer { library.decoder.setHeld(false) }

    let opening = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { library.decoder.isWaiting }
    opening.cancel()
    await opening.value

    #expect(library.row("Library/Photos")?.indexState == .indexed)
    #expect(library.model.folderContents?.folder?.indexState == .indexed)
    #expect(library.model.rescanError == nil)
    #expect(!library.model.isRescanning)
}

@MainActor
@Test func openingAFolderThatMayHaveChangedChecksItAtOnce() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setFailure(.permissionDenied, at: photosPath)
    _ = await library.open(library.photos)
    #expect(library.row("Library/Photos")?.indexState == .stale)
    _ = await library.open(library.other)

    // Also without any other change.
    library.fileSystem.setFailure(nil, at: photosPath)
    _ = await library.open(library.photos)
    #expect(library.row("Library/Photos")?.indexState == .indexed)
    #expect(library.model.folderContents?.folder?.indexState == .indexed)
    #expect(library.model.rescanError == nil)
}

@MainActor
@Test func openingAFolderWithARecordedFailureReadsNothing() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    _ = try writer.recordFolderFailure(folderID: library.photos.id, failure: .permissionDenied)
    await library.model.refreshLibrary()
    library.fileSystem.setFailure(.permissionDenied, at: photosPath)
    library.fileSystem.resetCalls()

    #expect(await library.open(library.photos) == 1, "the photos are shown once")
    #expect(library.fileSystem.listedPaths.isEmpty)
    #expect(library.probe.folderListReads == 0)
    #expect(library.model.rescanError == nil)
    #expect(library.model.folderContents?.folder?.indexState == .stale)
    #expect(library.model.folderContents?.folder?.failure == .permissionDenied)
}

@MainActor
@Test func folderThatChangedStateWhileOpeningShowsItsCurrentState() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let location = FolderLocation(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        relativePath: library.photos.path)
    // The items are read while the folder is indexed; it is queued for indexing before
    // the rescan starts, which then fails with an index-state conflict.
    library.probe.afterNextItemIDsRead { [chooseFolders = library.environment.chooseIndexSubtrees] in
        _ = try? chooseFolders.execute([location])
    }

    _ = await library.open(library.photos)

    #expect(library.row("Library/Photos")?.indexState == .indexing)
    #expect(library.model.folderContents?.folder?.indexState == .indexing)
    #expect(library.model.rescanError == nil)
}

@MainActor
@Test func reopeningUnchangedFolderRetriesFailedThumbnailsWithoutReloadingTheGrid() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.generator.setFailure(ImageDecodingError.unreadable)
    _ = await library.open(library.photos)
    let item = try #require(library.model.folderContents?.items.first)
    library.model.requestThumbnail(for: item)
    await waitUntil { library.model.thumbnailStates[item.id] == .unavailable }

    library.generator.setFailure(nil)
    #expect(await library.open(library.photos) == 1)
    library.model.requestThumbnail(for: item)

    await waitUntil { ![nil, .loading].contains(library.model.thumbnailStates[item.id]) }
    guard case .loaded(let thumbnail)? = library.model.thumbnailStates[item.id] else {
        Issue.record("expected a loaded thumbnail")
        return
    }
    #expect(thumbnail.photo.pixels == FakeThumbnailDecoder.pixels(of: library.generator.thumbnailJPEGTestData))
}

@MainActor
@Test func changesInFolderTheUserLeftDoNotReloadTheOpenFolder() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setListing([file("a.jpg"), file("b.jpg")], at: photosPath)
    library.decoder.setHeld(true)
    let openingPhotos = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { library.decoder.isWaiting }

    // Showing Other is the only reload; its own rescan waits for Photos'.
    #expect(await library.open(library.other) == 1)
    let revision = library.model.folderSnapshotRevision
    library.decoder.setHeld(false)
    await openingPhotos.value

    #expect(library.model.selectedFolderID == library.other.id)
    #expect(library.shownNames == ["o.jpg"])
    #expect(library.model.folderSnapshotRevision == revision)
    #expect(library.probe.folderListReads == 0)

    _ = await library.open(library.photos)
    #expect(library.shownNames == ["a.jpg", "b.jpg"])
}

@MainActor
@Test func slowReopenCannotReplaceRescannedContentsWithOlderOnes() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setListing([file("a.jpg"), file("b.jpg")], at: photosPath)
    library.decoder.setHeld(true)
    let firstOpen = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { library.decoder.isWaiting }

    // The second open reads the items before the first rescan writes b.jpg,
    // but gets its result only after the first rescan has shown b.jpg.
    let gate = ReadGate()
    library.probe.afterNextItemIDsRead { gate.pass() }
    let secondOpen = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { gate.didEnter }
    library.decoder.setHeld(false)
    await firstOpen.value
    #expect(library.shownNames == ["a.jpg", "b.jpg"])
    gate.release()
    await secondOpen.value

    #expect(library.shownNames == ["a.jpg", "b.jpg"])
}

@MainActor
@Test func folderLabelSetWhileTheFolderReopensStaysInItsHeader() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    await library.model.selectFolder(library.photos.id)
    let gate = ReadGate()
    library.probe.afterNextItemIDsRead { gate.pass() }
    let reopening = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { gate.didEnter }

    // The reopening read already has the folder without the label.
    await library.model.setFolderLabel(.red, for: [library.photos.id])
    gate.release()
    await reopening.value

    #expect(library.model.folderContents?.folder?.colorLabel == .red)
}

@MainActor
@Test func photoLabelSetWhileTheFolderReopensStays() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    await library.model.selectFolder(library.photos.id)
    let photo = try #require(library.model.folderContents?.items.first)
    library.model.selectItem(photo.id)
    let gate = ReadGate()
    library.probe.afterNextItemsRead { gate.pass() }
    let reopening = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { gate.didEnter }

    // The reopening read already has the photo without the label.
    await library.model.setSelectedItemLabel(.red)
    gate.release()
    await reopening.value

    #expect(library.model.folderContents?.items.first?.colorLabel == .red)
}

@MainActor
@Test func newSubfolderAppearsWhenTheSortOrderChangesDuringTheRefresh() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.fileSystem.setListing([file("a.jpg"), directory("New")], at: photosPath)
    let gate = ReadGate()
    library.probe.afterNextFolderListRead { gate.pass() }
    let opening = Task { await library.model.selectFolder(library.photos.id) }
    await waitUntil { gate.didEnter }

    await library.model.setFolderSortOrder(.dateAdded)
    gate.release()
    await opening.value

    // Later opens find nothing new, so this refresh must not be lost.
    #expect(library.row("Library/Photos/New") != nil)
    #expect(library.model.folderSortOrder == .dateAdded)
}

/// A check of all folders shows what it found at any time, so another load can
/// overtake it.
@MainActor
@Test func newerLoadTakesOverWhatAnOlderOneHadToRefresh() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    // The coverage doesn't change with the spelling, so only `.folderList` tells.
    _ = try writer.upsertFolder(
        volumeID: library.photos.volumeID, parentID: library.photos.parentID,
        path: try RelativePath("Library/PHOTOS"), foundBy: .other
    )
    let gate = ReadGate()
    library.probe.afterNextFolderListRead { gate.pass() }
    let older = Task {
        _ = await library.model.loadLibrary(using: library.environment, refreshing: .folderList)
    }
    await waitUntil { gate.didEnter }
    await library.model.loadLibrary(using: library.environment)
    gate.release()
    await older.value

    #expect(library.row("Library/PHOTOS") != nil)
}

@MainActor
@Test func checkingAllFoldersRetriesFailedThumbnailsWithoutReloadingTheGrid() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.generator.setFailure(ImageDecodingError.unreadable)
    _ = await library.open(library.photos)
    let item = try #require(library.model.folderContents?.items.first)
    library.model.requestThumbnail(for: item)
    await waitUntil { library.model.thumbnailStates[item.id] == .unavailable }
    #expect(library.model.thumbnailStates[item.id] == .unavailable)
    let revision = library.model.folderSnapshotRevision

    #expect(await library.model.rescanIndexedFolders())

    #expect(library.model.thumbnailStates[item.id] == nil)
    #expect(library.model.folderSnapshotRevision == revision)
}

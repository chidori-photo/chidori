// Covers features/indexing/chosen-folders.feature, and a scenario in
// features/app/voiceover.feature.
import Foundation
import SQLite3
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let libraryPath = "/Volumes/Test/Library"

private func file(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

private func directory(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

/// Holds reads of the photos in `New` until it is opened.
private final class HeldDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = true
    private var waiting = false

    var isWaiting: Bool { lock.withLock { waiting } }

    func setOpen(_ value: Bool) {
        lock.withLock {
            isOpen = value
            waiting = false
        }
    }

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        if path.contains("/New/") {
            while lock.withLock({
                waiting = !isOpen
                return waiting
            }) {
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

/// An opened library where the user indexed `Photos`, but not `Other`. Then the
/// folder `New` was added to `Photos` on the NAS.
@MainActor
private struct OpenedLibrary {
    let model: AppModel
    let environment: AppEnvironment
    let fileSystem: FakeFileSystem
    let decoder = HeldDecoder()
    let mountResolver = MutableMountResolver("/Volumes/Test")
    let directoryURL: URL

    init() async throws {
        directoryURL = try makeTemporaryDirectory()
        fileSystem = FakeFileSystem([
            libraryPath + "/Photos": [file("a.jpg")],
            libraryPath + "/Photos/New": [file("n.jpg")],
            libraryPath + "/Other": [file("o.jpg")],
        ])
        let environment = try makeTestEnvironment(
            databaseURL: directoryURL.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            decoder: decoder,
            mountResolver: mountResolver
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        let writer = try #require(environment.catalogStore as? any CatalogWriter)
        for name in ["Photos", "Other"] {
            _ = try writer.upsertFolder(
                volumeID: 1,
                parentID: 1,
                path: try RelativePath("Library/" + name),
                foundBy: .other
            )
        }
        model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            scheduledRescansEnabled: false
        )
        await model.start()
        await model.indexFolders([try folder("Library/Photos").id])
        fileSystem.setListing([file("a.jpg"), directory("New")], at: libraryPath + "/Photos")
    }

    func remove() {
        decoder.setOpen(true)
        try? FileManager.default.removeItem(at: directoryURL)
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try environment.catalogStore.folders().first { $0.path.displayPath == path })
    }

    func state(_ path: String) -> IndexState? {
        try? environment.catalogStore.folders().first { $0.path.displayPath == path }?.indexState
    }

    var job: IndexJob? { model.currentSnapshot?.coverage?.activeJob }

    func openPhotos() async throws {
        await model.selectFolder(try folder("Library/Photos").id)
    }

    /// Lets chidori find `New` and pauses while it reads the photo in it.
    func pauseAutomaticIndexing() async throws {
        decoder.setOpen(false)
        try await openPhotos()
        await waitUntil { decoder.isWaiting }
        model.cancelIndexing()
        await waitUntil { !model.isIndexing }
        #expect(job?.status == .interrupted)
        decoder.setOpen(true)
    }

    /// Makes every later change of this kind fail, such as "INSERT ON index_jobs".
    func refuse(_ change: String) throws {
        var database: OpaquePointer?
        let path = directoryURL.appendingPathComponent("Chidori/catalog.sqlite").path
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 60_000)
        try #require(sqlite3_exec(
            database,
            "CREATE TRIGGER test_failure BEFORE \(change) BEGIN SELECT RAISE(ABORT, 'test'); END",
            nil, nil, nil) == SQLITE_OK)
    }
}

@MainActor
@Test(arguments: [false, true])
func newFolderIsIndexedByItselfWithVisibleProgress(byScheduledRescan: Bool) async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.decoder.setOpen(false)

    // Neither waits for the job, which can't finish yet.
    if byScheduledRescan {
        #expect(await library.model.rescanIndexedFolders())
    } else {
        try await library.openPhotos()
    }
    #expect(!library.model.isRescanning)
    await waitUntil { library.decoder.isWaiting && library.job?.status == .running }
    #expect(library.model.isIndexing)
    #expect(library.job?.isAutomatic == true)
    #expect(await !library.model.rescanIndexedFolders())
    // The message about the user's own job is gone, and progress is shown.
    #expect(library.model.finishedIndexing == nil)
    await waitUntil { library.model.indexProgress != nil }
    #expect(library.model.indexProgress?.foundFolderCount == 1)
    let coverage = try #require(library.model.currentSnapshot?.coverage)
    let status = LibraryStatus(
        coverage: coverage,
        volume: .available,
        isIndexing: library.model.isIndexing,
        isRescanning: false
    )
    #expect(status.controls == [.pause])

    library.decoder.setOpen(true)
    await waitUntil { !library.model.isIndexing }
    #expect(library.state("Library/Photos/New") == .indexed)
    #expect(library.job == nil)
    #expect(library.state("Library/Other") == .notIndexed)
    #expect(library.model.indexingError == nil)
    #expect(library.model.indexProgress == nil)
    #expect(library.model.finishedIndexing?.processedFolderCount == 1)
    #expect(library.model.finishedIndexing?.indexed?.names == ["New"])
}

/// The NAS is there, so indexing can work although the check couldn't.
@MainActor
@Test func newFolderIsIndexedAlsoIfACheckFailed() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let photos = try library.folder("Library/Photos")
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    _ = try writer.upsertFolder(
        volumeID: photos.volumeID, parentID: photos.id,
        path: try RelativePath("Library/Photos/New"), foundBy: .other
    )
    // The first photo has changed, and the check can't save its fingerprint.
    library.fileSystem.setListing([
        FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 9_000), directory("New"),
    ], at: libraryPath + "/Photos")
    try library.refuse("UPDATE OF quick_hash ON media_items")

    #expect(await library.model.rescanIndexedFolders())
    #expect(library.model.rescanError == .failed)
    await waitUntil { library.state("Library/Photos/New") == .indexed && !library.model.isIndexing }
    #expect(library.model.finishedIndexing?.processedFolderCount == 1)
}

@MainActor
@Test func abandonedAutomaticIndexingIsNotStartedAgain() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    try await library.pauseAutomaticIndexing()

    await library.model.abandonIndexing()
    #expect(library.job == nil)
    try await library.openPhotos()
    #expect(await library.model.rescanIndexedFolders())

    #expect(try library.environment.catalogStore.activeIndexJob() == nil)
    #expect(library.state("Library/Photos/New") == .notIndexed)

    await library.model.indexFolders([try library.folder("Library/Photos/New").id])
    #expect(library.state("Library/Photos/New") == .indexed)
}

@MainActor
@Test(arguments: [false, true])
func usersFolderIsIndexedBeforeTheAutomaticOnes(afterCrash: Bool) async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    try await library.pauseAutomaticIndexing()
    if afterCrash {
        let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
        _ = try writer.startNextIndexJob()
        await library.model.refreshLibrary()
    }
    let coverage = try #require(library.model.currentSnapshot?.coverage)
    #expect(!coverage.hasUserJob)

    await library.model.indexFolders([try library.folder("Library/Other").id])
    #expect(library.model.indexingError == nil)
    #expect(library.state("Library/Other") == .indexed)

    await waitUntil { library.state("Library/Photos/New") == .indexed && !library.model.isIndexing }
    #expect(library.state("Library/Photos/New") == .indexed)
    let listings = library.fileSystem.listedPaths
    let other = try #require(listings.lastIndex(of: libraryPath + "/Other"))
    #expect(listings.lastIndex(of: libraryPath + "/Photos/New").map { $0 > other } == true)
}

@MainActor
@Test func usersPausedJobIsNeitherReplacedNorResumedNorInTheWayOfChecks() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    _ = try library.environment.chooseIndexScope.execute(
        try .folders([library.folder("Library/Other").id])
    )
    _ = try writer.startNextIndexJob()
    let paused = try #require(try writer.interruptActiveIndexJob())
    await library.model.refreshLibrary()

    try await library.openPhotos()
    #expect(library.state("Library/Photos/New") == .notIndexed)
    library.fileSystem.setListing(
        [file("a.jpg"), file("b.jpg"), directory("New")],
        at: libraryPath + "/Photos"
    )
    #expect(await library.model.rescanIndexedFolders())
    #expect(library.model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    #expect(!library.model.isIndexing)
    #expect(library.job == paused)
    #expect(library.state("Library/Other") == .notIndexed)
    #expect(library.state("Library/Photos/New") == .notIndexed)
}

@MainActor
@Test func nothingIsQueuedWithoutTheVolume() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    let writer = try #require(library.environment.catalogStore as? any CatalogWriter)
    let photos = try library.folder("Library/Photos")
    let new = try writer.upsertFolder(
        volumeID: photos.volumeID,
        parentID: photos.id,
        path: try RelativePath("Library/Photos/New"),
        foundBy: .other
    )
    #expect(new.isChosen)

    library.mountResolver.setPath(nil)
    try await library.openPhotos()

    #expect(library.model.rescanError == .volumeUnavailable)
    #expect(!library.model.isIndexing)
    #expect(try library.environment.catalogStore.activeIndexJob() == nil)
}

/// The job could only finish because the volume is there again.
@MainActor
@Test func finishedAutomaticIndexingEndsTheMessageAboutADisconnect() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.model.indexingError = .volumeDisconnected

    try await library.openPhotos()
    await waitUntil { library.state("Library/Photos/New") == .indexed && !library.model.isIndexing }

    #expect(library.model.indexingError == nil)
    #expect(library.model.finishedIndexing?.processedFolderCount == 1)
}

@MainActor
@Test func automaticIndexingKeepsAnEarlierMessage() async throws {
    let library = try await OpenedLibrary()
    defer { library.remove() }
    library.model.indexingError = .notUnderRoot

    try await library.openPhotos()
    await waitUntil { library.state("Library/Photos/New") == .indexed && !library.model.isIndexing }

    #expect(library.state("Library/Photos/New") == .indexed)
    #expect(library.model.indexingError == .notUnderRoot)
    // Both messages close with Escape, so only one is shown.
    #expect(library.model.finishedIndexing == nil)
}

extension WindowTests {
    /// Scenario: The same error without my doing anything in features/app/voiceover.feature.
    @Test func voiceOverSaysOnlyOnceWhyIndexingByItselfFails() async throws {
        let library = try await OpenedLibrary()
        defer { library.remove() }
        let model = library.model
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        let app = await HostedApp(model)
        defer { app.close() }
        let error = AppModel.IndexingActionError.failed.userMessage
        func saysWhy() async -> Bool {
            await announcements.said(in: app).joined().contains(error)
        }
        // Index jobs fail before they start.
        try library.refuse("INSERT ON index_jobs")

        // Chidori notices the new folder.
        try await library.openPhotos()
        await waitUntil { model.indexingError != nil && !model.isIndexing }
        #expect(model.indexingError == .failed)
        #expect(await saysWhy())

        // As after the next check. It only starts the job, which reads the library
        // again once it has failed.
        await model.indexNewChosenFolders(using: library.environment)
        let loads = model.loadGeneration
        await waitUntil { model.loadGeneration > loads && !model.isIndexing }
        #expect(model.indexingError == .failed)
        #expect(await !saysWhy())

        await model.indexFolders([try library.folder("Library/Photos/New").id])
        #expect(model.indexingError == .failed)
        #expect(await saysWhy())
    }
}

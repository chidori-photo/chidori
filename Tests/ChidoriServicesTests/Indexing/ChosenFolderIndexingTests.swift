// Covers features/indexing/chosen-folders.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A library where the user indexed `Library/A`, but not `Library/Other`.
private struct Library {
    let nas = FakeNAS()
    let catalog: TestCatalog
    let indexer: CatalogIndexer
    var database: CatalogDatabase { catalog.database }

    /// `decoder` can block reads of photos; without one they always succeed.
    init(decoder: FakeDecoder? = nil) async throws {
        catalog = try makeCatalog()
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: decoder ?? nas.decoder,
            connection: nas,
            contentHasher: nas
        )
        nas.addFolders("Library/A", "Library/Other")
        nas.addFile("Library/A/a.jpg")
        nas.addFile("Library/Other/o.jpg")
        let a = try find("Library/A")
        try find("Library/Other")
        try choose(a.id)
        _ = try await indexer.runNextJob()
    }

    /// Registers a folder below the root folder as a listing of it does.
    @discardableResult
    func find(_ path: String) throws -> Folder {
        try database.upsertFolder(
            volumeID: catalog.root.volumeID,
            parentID: catalog.root.id,
            path: try RelativePath(path),
            foundBy: .other
        )
    }

    func choose(_ id: Int64) throws {
        _ = try ChooseIndexScope(store: database, writer: catalog.writer).execute(try .folders([id]))
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try database.folders().first { $0.path.displayPath == path })
    }

    /// Rescans `Library/A`, which finds new folders inside it.
    func rescan(_ policy: RescanPolicy = .scheduled) async throws {
        _ = try await indexer.rescanFolder(folder("Library/A").id, policy: policy)
    }

    /// Indexes new folders as the app does. Returns false if there were none.
    @discardableResult
    func indexAutomatically() async throws -> Bool {
        let hasNewFolders = try await indexer.hasNewChosenFolders()
        let isQueued = try await indexer.queueAutomaticJob() != nil
        #expect(isQueued == hasNewFolders)
        guard isQueued else {
            return false
        }
        return try await indexer.runNextJob() != nil
    }
}

// The time limit only ends a test whose expected read never starts.
@Suite(.timeLimit(.minutes(1)))
struct ChosenFolderIndexingTests {
    @Test(arguments: [RescanPolicy.folderOpen, .scheduled])
    func newFolderInsideAChosenOneIsIndexedWithEverythingInIt(policy: RescanPolicy) async throws {
        let library = try await Library()
        library.nas.addFolders("Library/A/New", "Library/A/New/Deep")
        library.nas.addFile("Library/A/New/n.jpg")
        library.nas.addFile("Library/A/New/Deep/d.jpg")

        try await library.rescan(policy)
        #expect(try library.folder("Library/A/New").indexState == .notIndexed)
        #expect(try await library.indexAutomatically())

        for path in ["Library/A/New", "Library/A/New/Deep"] {
            let folder = try library.folder(path)
            #expect(folder.indexState == .indexed)
            #expect(try library.database.mediaItems(inFolder: folder.id).count == 1)
        }
        #expect(try library.database.activeIndexJob() == nil)
        #expect(!library.nas.listings.contains("Library/Other"))
        #expect(try await !library.indexAutomatically())
    }

    @Test func neverChosenFolderStaysNotIndexedHoweverItIsFound() async throws {
        let library = try await Library()
        // By a listing of the folder above it, as in the setup, and by coming
        // back.
        #expect(try await !library.indexAutomatically())
        _ = try library.database.markFolderMissing(folderID: library.folder("Library/Other").id)
        try await library.indexer.rescanScheduledFolders()
        #expect(try !library.folder("Library/Other").isMissing)

        #expect(try await !library.indexAutomatically())
        #expect(try library.folder("Library/Other").indexState == .notIndexed)
        #expect(!library.nas.listings.contains("Library/Other"))
    }

    /// The user abandoned `Sub`, but chidori still has to index the folder above
    /// it, and finds `Sub` there.
    @Test(arguments: [false, true])
    func automaticJobSkipsAFolderThatIsNotChosen(isMissing: Bool) async throws {
        let library = try await Library()
        library.nas.addFolders("Library/A/New", "Library/A/New/Sub")
        library.nas.addFile("Library/A/New/n.jpg")
        try await library.rescan()
        let new = try library.folder("Library/A/New")
        let sub = try library.database.upsertFolder(
            volumeID: new.volumeID,
            parentID: new.id,
            path: try RelativePath("Library/A/New/Sub"),
            foundBy: .other
        )
        try library.choose(sub.id)
        #expect(try await library.indexer.abandonJob())
        if isMissing {
            _ = try library.database.markFolderMissing(folderID: sub.id)
        }

        #expect(try await library.indexAutomatically())

        #expect(try library.folder("Library/A/New").indexState == .indexed)
        #expect(try library.folder("Library/A/New/Sub").indexState == .notIndexed)
        #expect(try !library.folder("Library/A/New/Sub").isMissing)
        #expect(!library.nas.listings.contains("Library/A/New/Sub"))
        #expect(try await !library.indexAutomatically())
    }

    @Test func folderThatFailedIsNotTriedAgain() async throws {
        let library = try await Library()
        library.nas.addFolders("Library/A/New", "Library/A/New/Deep")
        try await library.rescan()
        library.nas.failListing(of: "Library/A/New", .permissionDenied)
        #expect(try await library.indexAutomatically())
        #expect(try library.folder("Library/A/New").failure == .permissionDenied)

        library.nas.failListing(of: "Library/A/New", nil)
        let listings = library.nas.listings.count
        try await library.rescan()
        #expect(try await !library.indexAutomatically())
        #expect(library.nas.listings.dropFirst(listings) == ["Library/A"])
    }

    @Test func abandonedFolderIsNotStartedAgain() async throws {
        let photos = StalledReads { $0.contains("/New/") }
        let library = try await Library(decoder: photos.decoder)
        defer { photos.open() }
        library.nas.addFolders("Library/A/New")
        library.nas.addFile("Library/A/New/n.jpg")
        try await library.rescan(.folderOpen)
        let run = Task { try await library.indexAutomatically() }
        try await photos.waitForRead(1)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(try library.database.activeIndexJob()?.status == .interrupted)

        // Paused, it waits for the user.
        #expect(try await !library.indexAutomatically())
        #expect(try await library.indexer.abandonJob())
        library.nas.addFolders("Library/A/New/Later")
        try await library.rescan(.folderOpen)
        #expect(try await !library.indexAutomatically())

        photos.open()
        try library.choose(library.folder("Library/A/New").id)
        _ = try await library.indexer.runNextJob()
        #expect(try library.folder("Library/A/New/Later").indexState == .indexed)
    }

    /// Reindexing reads every file again, but a rescan only reads new and changed
    /// ones. So a rescan must not mark the folders of a paused job as done.
    @Test func rescanLeavesFoldersToPausedReindexing() async throws {
        let library = try await Library()
        let a = try library.folder("Library/A")
        let other = try library.folder("Library/Other")
        try library.choose(other.id)
        _ = try await library.indexer.runNextJob()
        _ = try library.database.markFolderStale(folderID: other.id)
        try library.choose(a.id)
        _ = try library.database.startNextIndexJob()
        _ = try library.database.interruptActiveIndexJob()

        var listings = library.nas.listings.count
        try await library.indexer.rescanScheduledFolders()
        #expect(try library.folder("Library/A").indexState == .stale)
        #expect(try library.folder("Library/Other").indexState == .indexed)
        #expect(library.nas.listings.dropFirst(listings) == ["Library/Other"])

        listings = library.nas.listings.count
        _ = try await library.indexer.runNextJob()
        #expect(library.nas.listings.dropFirst(listings) == ["Library/A"])
        #expect(try library.folder("Library/A").indexState == .indexed)
    }

    /// Thousands of folders can come back at once, after a folder was renamed and
    /// named back.
    @Test func returningFoldersDoNotReadTheWholeTreeAgainAndAgain() async throws {
        let library = try await Library()
        let paths = ["Library/A/T"] + (1...5).map { "Library/A/T/\($0)/In" }
            + (1...5).map { "Library/A/T/\($0)" }
        paths.sorted().forEach { library.nas.addFolders($0) }
        try await library.rescan()
        #expect(try await library.indexAutomatically())
        _ = try library.database.markFolderMissing(folderID: library.folder("Library/A/T").id)

        let store = CountingStore(base: library.database)
        let indexer = makeIndexer(
            catalog: library.catalog,
            fileSystem: library.nas,
            decoder: library.nas.decoder,
            connection: library.nas,
            contentHasher: library.nas,
            store: store
        )
        try await indexer.rescanScheduledFolders()
        for path in paths {
            #expect(try library.folder(path).indexState == .indexed)
            #expect(try !library.folder(path).isMissing)
        }
        // Once for looking for changes, and once for reading the photos that are left.
        #expect(store.foldersCallCount == 2)
    }

    /// The folders are found again by opening the folder above them, or by a
    /// scheduled rescan.
    @Test(arguments: [RescanPolicy.folderOpen, .scheduled], [IndexJobStatus.queued, .running, .interrupted])
    func returningFoldersAreLeftToTheActiveJob(policy: RescanPolicy, status: IndexJobStatus) async throws {
        let library = try await Library()
        library.nas.addFolders("Library/A/Sub", "Library/A/Sub/Deep")
        library.nas.addFile("Library/A/Sub/s.jpg")
        try library.choose(library.folder("Library/A").id)
        _ = try await library.indexer.runNextJob()
        let sub = try library.folder("Library/A/Sub")
        try library.choose(sub.id)
        if status != .queued {
            // Without a run, a `running` job is left from a crash.
            _ = try library.database.startNextIndexJob()
        }
        if status == .interrupted {
            _ = try library.database.interruptActiveIndexJob()
        }
        _ = try library.database.markFolderMissing(folderID: sub.id)

        if policy == .folderOpen {
            try await library.rescan(.folderOpen)
        } else {
            try await library.indexer.rescanScheduledFolders()
        }
        for path in ["Library/A/Sub", "Library/A/Sub/Deep"] {
            #expect(try !library.folder(path).isMissing)
            #expect(try library.folder(path).indexState == .stale)
        }

        let listings = library.nas.listings.count
        _ = try await library.indexer.runNextJob()
        #expect(library.nas.listings.dropFirst(listings) == ["Library/A/Sub", "Library/A/Sub/Deep"])
        #expect(try library.folder("Library/A/Sub").indexState == .indexed)
        #expect(try library.folder("Library/A/Sub/Deep").indexState == .indexed)
    }

    /// An automatic job only does what was never finished, so nothing else would
    /// check this folder while the job is paused.
    @Test func rescanChecksAFolderThatThePausedJobWillSkip() async throws {
        let library = try await Library()
        library.nas.addFolders("Library/A/New", "Library/A/New/Sub")
        try await library.rescan()
        let new = try library.folder("Library/A/New")
        let sub = try library.database.upsertFolder(
            volumeID: new.volumeID,
            parentID: new.id,
            path: try RelativePath("Library/A/New/Sub"),
            foundBy: .other
        )
        try library.choose(sub.id)
        _ = try await library.indexer.runNextJob()
        _ = try library.database.markFolderStale(folderID: sub.id)
        _ = try #require(try await library.indexer.queueAutomaticJob())
        _ = try library.database.startNextIndexJob()
        _ = try library.database.interruptActiveIndexJob()

        try await library.indexer.rescanScheduledFolders()
        #expect(try library.folder("Library/A/New/Sub").indexState == .indexed)
        #expect(try library.folder("Library/A/New").indexState == .notIndexed)
    }

    @Test func automaticJobLeftRunningByACrashCanBeReplaced() async throws {
        let library = try await Library()
        library.nas.addFolders("Library/A/New")
        try await library.rescan()
        _ = try #require(try await library.indexer.queueAutomaticJob())
        _ = try library.database.startNextIndexJob()

        try await library.indexer.interruptLeftoverAutomaticJob()
        try library.choose(library.folder("Library/Other").id)
        #expect(try library.database.activeIndexJob()?.isAutomatic == false)

        // The user's own job stays as it is.
        _ = try library.database.startNextIndexJob()
        try await library.indexer.interruptLeftoverAutomaticJob()
        #expect(try library.database.activeIndexJob()?.status == .running)
    }

    @Test func runningAutomaticJobIsNotTakenForALeftover() async throws {
        let photos = StalledReads { $0.contains("/New/") }
        let library = try await Library(decoder: photos.decoder)
        defer { photos.open() }
        library.nas.addFolders("Library/A/New")
        library.nas.addFile("Library/A/New/n.jpg")
        try await library.rescan(.folderOpen)
        // The rescan reads only files directly in `A`.
        let run = Task { try await library.indexAutomatically() }
        try await photos.waitForRead(1)

        try await library.indexer.interruptLeftoverAutomaticJob()
        #expect(try library.database.activeIndexJob()?.status == .running)
        photos.open()
        #expect(try await run.value)
    }
}

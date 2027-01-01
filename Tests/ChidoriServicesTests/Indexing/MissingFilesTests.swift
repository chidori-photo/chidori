// Covers index jobs and rescans in
// features/indexing/missing-files-and-folders.feature, and stale folders in
// features/app/scheduled-rescans.feature.
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// What must be the same however a change was noticed.
private struct Entry: Equatable, CustomStringConvertible {
    var id: Int64
    let path: String
    let isMissing: Bool
    let label: Label?
    var size: Int64?
    var dateAdded: Int64?

    var description: String { "\(id) \(path)\(isMissing ? " missing" : "")" }
}

/// A library with photos in `Library/Other`, which the connection check can read
/// whatever a test deletes elsewhere. There are enough of them that its random
/// choice finds one, even if other photos are gone.
private struct Library {
    let nas = FakeNAS()
    let clock = FakeClock()
    let timeLimit = ManualTimeLimit()
    let catalog: TestCatalog
    let indexer: CatalogIndexer
    var database: CatalogDatabase { catalog.database }

    init(maxReads: Int = 1) throws {
        catalog = try makeCatalog()
        let timeLimit = timeLimit
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: nas.decoder,
            connection: nas,
            contentHasher: nas,
            clock: clock,
            reader: NASReader(maxReads: maxReads, maxThreads: 64) { timeLimit.schedule($0) }
        )
        nas.addFolders("Library/Other")
        for number in 1...30 {
            nas.addFile("Library/Other/known\(number).jpg")
        }
    }

    func indexEverything() async throws {
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
    }

    func rescanEverything() async throws {
        try await indexer.rescanScheduledFolders()
    }

    /// Adds folders with one photo each, indexes everything, and then has the
    /// catalog show the folders as missing although they are there.
    func indexAndMarkMissing(_ paths: String...) async throws {
        for path in paths {
            nas.addFolders(path)
            nas.addFile(path + "/a.jpg")
        }
        try await indexEverything()
        for path in paths {
            _ = try database.markFolderMissing(folderID: folder(path).id)
        }
    }

    func run(_ check: FolderCheck) async throws {
        switch check {
        case .indexJob: try await indexEverything()
        case .rescan:
            var check = ScheduledRescan()
            try await indexer.rescanScheduledFolders(&check)
        }
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try database.folders().first { $0.path.displayPath == path })
    }

    func items(_ path: String) throws -> [MediaItem] {
        try allItems().filter { $0.path.displayPath == path }
    }

    func item(_ path: String) throws -> MediaItem {
        let items = try items(path)
        #expect(items.count == 1)
        return try #require(items.first)
    }

    func allItems() throws -> [MediaItem] {
        try database.folders().flatMap { try database.mediaItems(inFolder: $0.id) }
    }

    func label(_ path: String, _ label: Label = .red) throws {
        if let folder = try database.folders().first(where: { $0.path.displayPath == path }) {
            _ = try database.setFolderColorLabel(folderID: folder.id, label: label)
        } else {
            _ = try database.setMediaItemColorLabels(ids: [try item(path).id], label: label)
        }
    }

    func entries() throws -> [Entry] {
        try database.folders().map {
            Entry(id: $0.id, path: $0.path.displayPath, isMissing: $0.isMissing, label: $0.colorLabel)
        } + allItems().map {
            Entry(
                id: $0.id, path: $0.path.displayPath, isMissing: $0.isMissing, label: $0.colorLabel,
                size: $0.fileSize, dateAdded: $0.dateAdded
            )
        }
    }

    func missingPaths() throws -> [String] {
        try entries().filter(\.isMissing).map(\.path)
    }
}

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct MissingFilesTests {
    // MARK: - Going missing

    @Test(arguments: FolderCheck.allCases)
    func deletedFileIsMissingAndKeepsWhatIAdded(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.addFile("Library/a.jpg")
        library.nas.addFile("Library/b.jpg")
        try await library.indexEverything()
        try library.label("Library/b.jpg")
        let before = try library.item("Library/b.jpg")

        library.nas.remove("Library/b.jpg")
        try await library.run(check)

        let after = try library.item("Library/b.jpg")
        #expect(after.isMissing)
        #expect(after.id == before.id)
        #expect(after.colorLabel == .red)
        #expect(after.dateAdded == before.dateAdded)
        #expect(try library.missingPaths() == ["Library/b.jpg"])
        #expect(library.nas.lookups == ["Library/b.jpg"])
        #expect(try library.folder("Library").indexState == .indexed)
    }

    @Test(arguments: FolderCheck.allCases)
    func deletedFolderTakesEverythingAlongWithOneLookupAndComesBack(check: FolderCheck) async throws {
        let library = try Library()
        let nas = library.nas
        func addTrip() {
            nas.addFolders("Library/Trip", "Library/Trip/Day")
            for number in 1...1_000 {
                nas.addFile("Library/Trip/\(number).jpg")
            }
            nas.addFile("Library/Trip/Day/a.jpg")
        }
        addTrip()
        try await library.indexEverything()
        try library.label("Library/Trip")
        try library.label("Library/Trip/7.jpg", .green)
        let before = try library.entries()

        nas.remove("Library/Trip")
        try await library.run(check)

        #expect(nas.lookups == ["Library/Trip"])
        #expect(try library.missingPaths().count == 1_003)
        #expect(try library.missingPaths().allSatisfy { $0.hasPrefix("Library/Trip") })
        #expect(try library.folder("Library/Trip").indexState == .stale)
        #expect(try library.folder("Library/Trip/Day").indexState == .stale)
        #expect(try library.entries().map(\.id) == before.map(\.id))

        addTrip()
        try await library.run(check)

        #expect(try library.entries() == before)
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    @Test(arguments: FolderCheck.allCases)
    func fileWhereAFolderWasAndTheOtherWayRound(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip.jpg")
        library.nas.addFile("Library/Trip.jpg/a.jpg")
        library.nas.addFile("Library/Day.jpg")
        try await library.indexEverything()
        let folderID = try library.folder("Library/Trip.jpg").id
        let fileID = try library.item("Library/Day.jpg").id

        library.nas.remove("Library/Trip.jpg")
        library.nas.addFile("Library/Trip.jpg")
        library.nas.remove("Library/Day.jpg")
        library.nas.addFolders("Library/Day.jpg")
        try await library.run(check)

        #expect(try library.missingPaths()
            == ["Library/Trip.jpg", "Library/Day.jpg", "Library/Trip.jpg/a.jpg"])
        #expect(try library.folder("Library/Trip.jpg").id == folderID)
        #expect(try library.item("Library/Day.jpg").id == fileID)
        #expect(try !library.item("Library/Trip.jpg").isMissing)
        #expect(try !library.folder("Library/Day.jpg").isMissing)
    }

    /// Without a fingerprint of its labeled photo, nobody can tell whether the new one is the same folder. An index
    /// job never looks.
    @Test(arguments: FolderCheck.allCases)
    func renamedFolderLeavesTheOldOneMissing(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.addFolders("Library/Old")
        library.nas.addFile("Library/Old/a.jpg")
        try await library.indexEverything()
        try library.label("Library/Old")
        try library.label("Library/Old/a.jpg", .blue)

        library.nas.move("Library/Old", to: "Library/New")
        try await library.run(check)

        #expect(try library.missingPaths() == ["Library/Old", "Library/Old/a.jpg"])
        #expect(try library.folder("Library/Old").colorLabel == .red)
        #expect(try library.item("Library/Old/a.jpg").colorLabel == .blue)
        #expect(try library.folder("Library/New").indexState
            == (check == .indexJob ? .indexed : .notIndexed))
    }

    /// `Trip` is deleted after its parent was listed, when the job already
    /// waits to index what is inside it.
    @Test func folderDeletedDuringAJobDoesNotKeepItFromCompleting() async throws {
        let library = try Library()
        let nas = library.nas
        let database = library.database
        nas.addFolders("Library/Trip", "Library/Zoo")
        nas.addFile("Library/Trip/a.jpg")
        nas.addFile("Library/Zoo/a.jpg")
        try await library.indexEverything()
        let trip = try library.folder("Library/Trip")
        func add(_ name: String, _ state: IndexState) throws -> Int64 {
            try database.seedFolder(parentID: trip.id, path: "Library/Trip/" + name, indexState: state).id
        }
        let indexed = try add("Indexed", .indexed)
        let stale = try add("Stale", .stale)
        let empty = try add("Empty", .notIndexed)
        let failed = try add("Failed", .indexing)
        _ = try database.recordFolderFailure(folderID: failed, failure: .permissionDenied)
        // "Index Remaining" leaves the indexed one as it is.
        _ = try database.markFolderStale(folderID: trip.id)
        _ = try ChooseIndexScope(store: database, writer: database).executeRemaining()
        nas.failListing(of: "Library/Trip/Indexed", nil)
        nas.remove("Library/Trip")
        let found = try add("Found", .notIndexed)

        _ = try #require(try await library.indexer.runNextJob())

        #expect(try database.activeIndexJob() == nil)
        for id in [trip.id, indexed, stale, empty, failed, found] {
            #expect(try database.folder(id: id)?.isMissing == true)
        }
        #expect(try database.folder(id: trip.id)?.indexState == .stale)
        #expect(try database.folder(id: indexed)?.indexState == .stale)
        #expect(try database.folder(id: empty)?.indexState == .notIndexed)
        #expect(try !database.folders().contains { $0.indexState == .indexing })
        #expect(try database.failedFolders().isEmpty)
        #expect(try library.item("Library/Trip/a.jpg").isMissing)
        #expect(try library.folder("Library/Zoo").indexState == .indexed)
        #expect(nas.lookups == ["Library/Trip"])
    }

    @Test func checkingADeletedFolderFindsItMissing() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        library.nas.addFile("Library/Trip/a.jpg")
        try await library.indexEverything()
        library.nas.remove("Library/Trip")

        let report = try await library.indexer.rescanFolder(library.folder("Library/Trip").id)

        #expect(report.isFolderMissing)
        #expect(report.itemsChanged)
        #expect(report.subfoldersChanged)
        #expect(try library.missingPaths() == ["Library/Trip", "Library/Trip/a.jpg"])
    }

    @Test func rootFolderIsNeverMissing() async throws {
        let library = try Library()
        try await library.indexEverything()
        let root = library.catalog.root
        library.nas.failListing(of: "Library", .notFound)

        let disconnected = IndexingError.volumeDisconnected(folderID: root.id)
        await #expect(throws: disconnected) { try await library.indexer.rescanFolder(root.id) }
        await #expect(throws: disconnected) { try await library.indexEverything() }
        #expect(try library.missingPaths().isEmpty)
        #expect(library.nas.lookups.isEmpty)
    }

    // MARK: - Not trusting the NAS

    @Test(arguments: FolderCheck.allCases)
    func wronglyEmptyListingMarksNothing(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        library.nas.addFile("Library/a.jpg")
        library.nas.addFile("Library/Trip/b.jpg")
        try await library.indexEverything()
        let before = try library.entries()

        library.nas.listAsEmpty("Library")
        library.nas.listAsEmpty("Library/Trip")
        try await library.run(check)

        #expect(try library.entries() == before)
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
        #expect(library.nas.lookups.contains("Library/Trip/b.jpg"))
    }

    enum OutageStart: CaseIterable, Sendable {
        case beforeTheLookups
        case duringTheLookups
        case afterTheLookups
    }

    /// The NAS says that nothing is there during the outage. The listing is
    /// empty, so all three names are looked up.
    @Test(arguments: FolderCheck.allCases, OutageStart.allCases)
    func outageIsADisconnectAndMarksNothing(check: FolderCheck, start: OutageStart) async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFolders("Library/Trip")
        nas.addFile("Library/Trip/a.jpg")
        nas.addFile("Library/Trip/b.jpg")
        nas.addFile("Library/Trip/c.jpg")
        try await library.indexEverything()
        let before = try library.entries()
        nas.listAsEmpty("Library/Trip")
        switch start {
        case .beforeTheLookups:
            nas.setAfterListing { if $0 == "Library/Trip" { nas.setConnected(false) } }
        case .duringTheLookups:
            nas.setBeforeLookup { if $0.hasSuffix("b.jpg") { nas.setConnected(false) } }
        case .afterTheLookups:
            // The files are gone, but the check afterwards can't confirm it.
            for name in ["a", "b", "c"] {
                nas.remove("Library/Trip/\(name).jpg")
            }
            nas.setBeforeLookup { if $0.hasSuffix("c.jpg") { nas.setConnected(false) } }
        }

        await #expect(throws: IndexingError.volumeDisconnected(
            folderID: try library.folder("Library/Trip").id
        )) {
            try await library.run(check)
        }

        #expect(try library.entries() == before)
        #expect(nas.lookups.count == (start == .beforeTheLookups ? 0 : 3))
    }

    @Test(arguments: FolderCheck.allCases, [FileSystemError.permissionDenied, .ioFailure(5), .notDirectory])
    func lookupThatFailsMarksNothing(check: FolderCheck, error: FileSystemError) async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        library.nas.addFile("Library/a.jpg")
        library.nas.addFile("Library/b.jpg")
        try await library.indexEverything()
        for path in ["Library/Trip", "Library/a.jpg", "Library/b.jpg"] {
            library.nas.remove(path)
        }
        library.nas.failLookup(of: "Library/Trip", error)
        library.nas.failLookup(of: "Library/a.jpg", error)

        func checkRootFolder() async throws {
            switch check {
            case .indexJob: try await library.indexEverything()
            case .rescan: _ = try await library.indexer.rescanFolder(library.catalog.root.id)
            }
        }
        try await checkRootFolder()

        #expect(try library.missingPaths() == ["Library/b.jpg"])
        #expect(try library.database.activeIndexJob() == nil)
        // The job also tried to read `Trip`, and nobody can tell why it failed.
        #expect(try library.folder("Library/Trip").failure
            == (check == .indexJob ? .unreadable : nil))

        library.nas.failLookup(of: "Library/Trip", nil)
        library.nas.failLookup(of: "Library/a.jpg", nil)
        try await checkRootFolder()
        #expect(try library.missingPaths() == ["Library/Trip", "Library/a.jpg", "Library/b.jpg"])
    }

    /// During a stall every lookup could take a minute, so the first error must
    /// be enough. Some errors mean a disconnect even if the check would pass.
    @Test(arguments: FolderCheck.allCases, [FileSystemError.permissionDenied, .unavailable])
    func disconnectEndsTheLookupsAtOnce(check: FolderCheck, error: FileSystemError) async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFile("Library/a.jpg")
        nas.addFile("Library/b.jpg")
        try await library.indexEverything()
        nas.remove("Library/a.jpg")
        nas.remove("Library/b.jpg")
        nas.failLookup(of: "Library/a.jpg", error)
        nas.setBeforeLookup { _ in nas.setConnected(error == .unavailable) }

        await #expect(throws: IndexingError.volumeDisconnected(folderID: library.catalog.root.id)) {
            try await library.run(check)
        }

        #expect(nas.lookups == ["Library/a.jpg"])
        #expect(try library.missingPaths().isEmpty)
    }

    /// The connection may have dropped and recovered meanwhile.
    @Test(arguments: FolderCheck.allCases, [Int64(5_000), 5_001])
    func lookupThatTakesTooLongMarksNothing(check: FolderCheck, duration: Int64) async throws {
        let library = try Library()
        library.nas.addFile("Library/a.jpg")
        try await library.indexEverything()
        library.nas.remove("Library/a.jpg")
        library.nas.setBeforeLookup { [clock = library.clock] _ in clock.advance(by: duration) }

        try await library.run(check)

        #expect(try library.item("Library/a.jpg").isMissing == (duration == 5_000))
    }

    @Test(arguments: FolderCheck.allCases)
    func lookupWithoutAnAnswerMarksNothing(check: FolderCheck) async throws {
        let library = try Library()
        let stall = StalledReads()
        defer { stall.open() }
        library.nas.addFile("Library/a.jpg")
        try await library.indexEverything()
        library.nas.remove("Library/a.jpg")
        library.nas.setBeforeLookup { _ in try? stall.block() }

        let run = Task { try await library.run(check) }
        try await stall.waitForBlocked(1)
        library.timeLimit.pass()
        try await run.value

        #expect(stall.blockedCount == 1)
        #expect(try library.missingPaths().isEmpty)
    }

    @Test(arguments: FolderCheck.allCases)
    func pausingDuringTheLookupsMarksNothing(check: FolderCheck) async throws {
        let library = try Library()
        let stall = StalledReads()
        defer { stall.open() }
        library.nas.addFile("Library/a.jpg")
        library.nas.addFile("Library/b.jpg")
        try await library.indexEverything()
        library.nas.remove("Library/a.jpg")
        library.nas.remove("Library/b.jpg")
        library.nas.setBeforeLookup { if $0.hasSuffix("b.jpg") { try? stall.block() } }

        let run = Task { try await library.run(check) }
        try await stall.waitForBlocked(1)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }

        #expect(stall.blockedCount == 1)
        #expect(try library.missingPaths().isEmpty)
        #expect(try library.database.activeIndexJob()?.status == (check == .indexJob ? .interrupted : nil))
        stall.open()
        try await waitUntil { stall.allEnded }
        #expect(try library.missingPaths().isEmpty)

        // Resuming finds out what the pause left open.
        if check == .indexJob {
            _ = try await library.indexer.runNextJob()
            #expect(try library.missingPaths() == ["Library/a.jpg", "Library/b.jpg"])
        }
    }

    /// The other photo is still listed, so the check can read that one.
    @Test(arguments: FolderCheck.allCases)
    func photoIsMissingEvenIfNoOtherFolderHasAny(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.remove("Library/Other")
        library.nas.addFile("Library/a.jpg")
        library.nas.addFile("Library/b.jpg")
        try await library.indexEverything()

        library.nas.remove("Library/a.jpg")
        try await library.run(check)

        #expect(try library.missingPaths() == ["Library/a.jpg"])
    }

    /// The connection check has no file to read, so nothing can be confirmed.
    @Test(arguments: FolderCheck.allCases)
    func onlyPhotoOfTheLibraryStaysWhenItIsDeleted(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.remove("Library/Other")
        library.nas.addFile("Library/a.jpg")
        try await library.indexEverything()

        library.nas.remove("Library/a.jpg")
        try await library.run(check)

        #expect(try library.missingPaths().isEmpty)
        #expect(library.nas.lookups.isEmpty)
        #expect(try library.folder("Library").indexState == .indexed)
    }

    @Test func deletedFolderFailsWhileNothingIsIndexed() async throws {
        let library = try Library()
        library.nas.remove("Library/Other")
        library.nas.addFolders("Library/Trip")
        library.nas.setAfterListing { [nas = library.nas] _ in nas.remove("Library/Trip") }

        try await library.indexEverything()

        #expect(try library.folder("Library/Trip").failure == .unreadable)
        #expect(try library.missingPaths().isEmpty)
    }

    /// Reading any of the deleted photos would look like a disconnect.
    @Test(arguments: FolderCheck.allCases)
    func connectionCheckDoesNotReadWhatWasDeleted(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.addFolders("Library/Big")
        for number in 1...300 {
            library.nas.addFile("Library/\(number).jpg")
            library.nas.addFile("Library/Big/\(number).jpg")
        }
        try await library.indexEverything()
        for number in 1...300 {
            library.nas.remove("Library/\(number).jpg")
        }
        library.nas.remove("Library/Big")

        try await library.run(check)

        #expect(try library.missingPaths().count == 601)
    }

    // MARK: - Coming back

    @Test(arguments: FolderCheck.allCases)
    func newPhotoWithARepeatedNameGetsItsOwnItem(check: FolderCheck) async throws {
        let library = try Library()
        let path = "Library/IMG_0001.JPG"
        // No other file has this time, or it could be a twin that has to be read.
        library.nas.addFile(path, size: 100, modified: 2_000)
        try await library.indexEverything()
        try library.label(path)
        let old = try library.item(path)
        library.nas.remove(path)
        try await library.run(check)

        library.nas.addFile(path, size: 200, modified: 9_000, content: "b")
        try await library.run(check)

        let both = try library.items(path)
        #expect(both.map(\.isMissing) == [true, false])
        #expect(both.first?.id == old.id)
        #expect(both.map(\.colorLabel) == [.red, nil])
        #expect(both.map(\.fileSize) == [100, 200])

        // The old photo is back, so the file of the new one is gone. Nothing was
        // added to that one, so its item goes too. It needs no lookup of its own; whole-library matching may still look up
        // present items while comparing a provisional one.
        let pathLookups = library.nas.lookups.filter { $0 == path }.count
        library.nas.addFile(path, size: 100, modified: 2_000)
        try await library.run(check)

        let returned = try library.item(path)
        #expect(returned.id == old.id)
        #expect(!returned.isMissing)
        #expect(returned.colorLabel == .red)
        #expect(returned.fileSize == 100)
        #expect(library.nas.lookups.filter { $0 == path }.count == pathLookups)
    }

    @Test(arguments: FolderCheck.allCases, [Int64(1_999), 2_000])
    func onlyWholeSecondsOfTheModificationTimeCount(check: FolderCheck, modified: Int64) async throws {
        let library = try Library()
        library.nas.addFile("Library/a.jpg", modified: 1_000)
        try await library.indexEverything()
        library.nas.remove("Library/a.jpg")
        try await library.run(check)

        library.nas.addFile("Library/a.jpg", modified: modified)
        try await library.run(check)

        #expect(try library.items("Library/a.jpg").map(\.isMissing)
            == (modified == 1_999 ? [false] : [true, false]))
    }

    @Test(arguments: FolderCheck.allCases)
    func folderComesBackWithChangedContents(check: FolderCheck) async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFolders("Library/Trip", "Library/Trip/Day", "Library/Trip/Night")
        nas.addFile("Library/Trip/same.jpg")
        nas.addFile("Library/Trip/changed.jpg")
        nas.addFile("Library/Trip/deleted.jpg")
        nas.addFile("Library/Trip/Night/a.jpg")
        try await library.indexEverything()
        for path in ["Library/Trip", "Library/Trip/same.jpg", "Library/Trip/changed.jpg"] {
            try library.label(path)
        }
        nas.remove("Library/Trip")
        try await library.run(check)

        nas.addFolders("Library/Trip", "Library/Trip/Night")
        nas.addFile("Library/Trip/same.jpg")
        nas.addFile("Library/Trip/changed.jpg", size: 200, content: "b")
        nas.addFile("Library/Trip/new.jpg", content: "c")
        nas.addFile("Library/Trip/Night/a.jpg")
        try await library.run(check)

        #expect(try library.folder("Library/Trip").indexState == .indexed)
        #expect(try library.folder("Library/Trip").colorLabel == .red)
        #expect(try library.item("Library/Trip/same.jpg").colorLabel == .red)
        #expect(try !library.item("Library/Trip/new.jpg").isMissing)
        #expect(try !library.item("Library/Trip/Night/a.jpg").isMissing)
        let changed = try library.items("Library/Trip/changed.jpg")
        #expect(changed.map(\.isMissing) == [true, false])
        #expect(changed.map(\.colorLabel) == [.red, nil])
        #expect(try Set(library.missingPaths()) == [
            "Library/Trip/Day", "Library/Trip/changed.jpg", "Library/Trip/deleted.jpg",
        ])
    }

    /// Two folders whose names differ only by case are deleted together. A
    /// missing folder normally has no second name, but if it did, forgetting it
    /// must not bring the folder back.
    @Test(arguments: FolderCheck.allCases)
    func deletedFolderDoesNotComeBackThroughItsSecondName(check: FolderCheck) async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip", "Library/TRIP")
        try await library.indexEverything()
        let pair = try #require(try library.database.folders().first { $0.otherName != nil })
        library.nas.remove("Library/Trip")
        library.nas.remove("Library/TRIP")
        _ = try library.database.markFolderMissing(folderID: pair.id)
        try library.database.write { db in
            try db.execute(sql: "UPDATE folders SET other_name = 'trip' WHERE id = ?", arguments: [pair.id])
        }

        try await library.run(check)

        #expect(try library.database.folder(id: pair.id)?.isMissing == true)
    }

    /// Opening the parent lists it, which is enough.
    @Test func openingTheParentBringsAFolderBack() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip", "Library/Trip/Day")
        library.nas.addFile("Library/Trip/Day/a.jpg")
        try await library.indexEverything()
        let checkedAt = try library.folder("Library/Trip").lastCheckedAt
        library.nas.move("Library/Trip", to: "Elsewhere")
        _ = try await library.indexer.rescanFolder(library.catalog.root.id)
        #expect(try library.missingPaths().count == 3)

        library.clock.advance(by: 1_000)
        library.nas.move("Elsewhere", to: "Library/Trip")
        let report = try await library.indexer.rescanFolder(library.catalog.root.id)

        #expect(report.updatedSubfolderCount == 1)
        #expect(try library.missingPaths().isEmpty)
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
        #expect(try library.folder("Library/Trip").lastCheckedAt == checkedAt)
    }

    /// Nothing lists the parent here, because it was never indexed.
    @Test func scheduledRescanLooksUpFoldersWhoseParentIsNotIndexed() async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFolders("Library/Trips", "Library/Trips/Day", "Library/Trips/Day/Deep", "Library/Trips/Gone")
        nas.addFile("Library/Trips/Day/Deep/a.jpg")
        try await library.indexEverything()
        let database = library.database
        let deep = try library.folder("Library/Trips/Day/Deep")
        try database.write { db in
            try db.execute(sql: """
                UPDATE folders SET index_state = 'notIndexed', last_checked_at = NULL
                WHERE display_name IN ('Trips', 'Day')
                """)
        }
        let trips = try library.folder("Library/Trips")
        _ = try database.markFolderMissing(folderID: trips.id)
        nas.remove("Library/Trips/Gone")

        try await library.indexer.rescanScheduledFolders()

        // `Gone` was looked up once, and nothing inside a missing folder was.
        #expect(Set(nas.lookups) == [
            "Library/Trips", "Library/Trips/Day", "Library/Trips/Gone", "Library/Trips/Day/Deep",
        ])
        #expect(nas.lookups.count == 4)
        #expect(try library.missingPaths() == ["Library/Trips/Gone"])
        #expect(try library.folder("Library/Trips").indexState == .notIndexed)
        #expect(try database.folder(id: deep.id)?.indexState == .indexed)

        nas.remove("Library/Trips")
        _ = try database.markFolderMissing(folderID: trips.id)
        try await library.indexer.rescanScheduledFolders()
        #expect(nas.lookups.count == 5)
    }

    @Test func returnedFolderThatFailsDoesNotHoldUpTheOthers() async throws {
        let library = try Library()
        let nas = library.nas
        try await library.indexAndMarkMissing("Library/A", "Library/B", "Library/C")
        nas.failListing(of: "Library/B", .permissionDenied)

        // The second rescan tries `B` again, although it is no longer missing.
        for attempt in 1...2 {
            let earlier = nas.listings.count
            try await library.rescanEverything()

            #expect(nas.listings.dropFirst(earlier).count { $0 == "Library/B" } == 1, "\(attempt)")
            #expect(try library.folder("Library/A").indexState == .indexed)
            #expect(try library.folder("Library/B").indexState == .stale)
            #expect(try library.folder("Library/C").indexState == .indexed)
            #expect(try library.missingPaths() == ["Library/B/a.jpg"])
        }

        nas.failListing(of: "Library/B", nil)
        try await library.rescanEverything()
        #expect(try library.folder("Library/B").indexState == .indexed)
        #expect(try library.missingPaths().isEmpty)
    }

    @Test func returnedChildFailureDoesNotMarkTheCheckedParentStale() async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFolders("Library/Parent", "Library/Parent/Child")
        nas.addFile("Library/Parent/Child/a.jpg")
        try await library.indexEverything()
        let child = try library.folder("Library/Parent/Child")
        _ = try library.database.markFolderMissing(folderID: child.id)
        nas.setAfterListing { path in
            if path == "Library/Parent" {
                nas.setConnected(false)
            }
        }

        await #expect(throws: IndexingError.self) {
            _ = try await library.indexer.rescanFolder(
                try library.folder("Library/Parent").id,
                policy: .scheduled
            )
        }

        #expect(try library.folder("Library/Parent").indexState == .indexed)
    }

    enum Finder: CaseIterable, Sendable {
        case scheduledRescan
        case openingTheParent
    }

    /// The connection drops right after `lastListed` was listed: before any
    /// folder is read again, or in the middle of either one. A check of all folders reads those that are
    /// back before the one they are in.
    @Test(arguments: Finder.allCases, ["Library", "Library/A", "Library/B"])
    func foldersComeBackAfterADisconnectCutTheirRescanOff(finder: Finder, lastListed: String) async throws {
        let library = try Library()
        let nas = library.nas
        try await library.indexAndMarkMissing("Library/A", "Library/B")
        try library.label("Library/A/a.jpg")
        nas.setAfterListing { if $0 == lastListed { nas.setConnected(false) } }

        await #expect(throws: IndexingError.self) {
            switch finder {
            case .scheduledRescan:
                try await library.rescanEverything()
            case .openingTheParent:
                _ = try await library.indexer.rescanFolder(library.catalog.root.id)
            }
        }
        #expect(try library.missingPaths().isEmpty == (finder == .scheduledRescan && lastListed == "Library"))

        nas.setAfterListing(nil)
        nas.setConnected(true)
        try await library.rescanEverything()

        #expect(try library.missingPaths().isEmpty)
        #expect(try library.item("Library/A/a.jpg").colorLabel == .red)
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    @Test func foldersComeBackAfterOpeningAnotherCutTheirRescanOff() async throws {
        // One listing hangs while the other folder is read.
        let library = try Library(maxReads: 2)
        let stall = StalledReads()
        defer { stall.open() }
        try await library.indexAndMarkMissing("Library/A", "Library/B")
        library.nas.setAfterListing { if $0 == "Library/A" { try? stall.block() } }

        let rescan = Task { try await library.rescanEverything() }
        try await stall.waitForBlocked(1)
        _ = try await library.indexer.rescanFolder(library.folder("Library/Other").id)
        stall.open()
        await #expect(throws: CancellationError.self) { try await rescan.value }
        #expect(try library.missingPaths().contains("Library/A/a.jpg"))

        try await library.rescanEverything()

        #expect(try library.missingPaths().isEmpty)
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    @Test func folderOpenedDuringAnOutageIsCheckedAgain() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        try await library.indexEverything()
        let trip = try library.folder("Library/Trip")
        library.nas.setConnected(false)
        await #expect(throws: IndexingError.self) { try await library.indexer.rescanFolder(trip.id) }
        #expect(try library.folder("Library/Trip") == trip)

        library.nas.setConnected(true)
        library.nas.addFile("Library/Trip/new.jpg")
        library.clock.advance(by: 1_000)
        try await library.rescanEverything()

        #expect(try library.folder("Library/Trip").indexState == .indexed)
        #expect(try library.folder("Library/Trip").lastCheckedAt == library.clock.nowMilliseconds())
        #expect(try !library.item("Library/Trip/new.jpg").isMissing)
    }

    @Test func aFolderThatFailedInAJobIsTriedAgainByEveryScheduledRescan() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        try await library.indexEverything()
        library.nas.failListing(of: "Library/Trip", .permissionDenied)
        try await library.indexEverything()
        #expect(try library.folder("Library/Trip").failure == .permissionDenied)

        for _ in 1...2 {
            let earlier = library.nas.listings.count
            try await library.rescanEverything()
            #expect(library.nas.listings.dropFirst(earlier).contains("Library/Trip"))
            #expect(try library.folder("Library/Trip").indexState == .stale)
            #expect(try library.folder("Library/Trip").failure == .permissionDenied)
        }

        library.nas.failListing(of: "Library/Trip", nil)
        library.nas.addFile("Library/Trip/new.jpg")
        try await library.rescanEverything()
        #expect(try library.folder("Library/Trip").indexState == .indexed)
        #expect(try library.folder("Library/Trip").failure == nil)
        #expect(try !library.item("Library/Trip/new.jpg").isMissing)
    }

    /// Reading can make way for the job that records the failure, and then go on.
    @Test func readingWhatIsLeftKeepsARecordedFailure() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        library.nas.addFile("Library/Trip/a.jpg")
        try await library.indexEverything()
        library.nas.failListing(of: "Library/Trip", .permissionDenied)
        try await library.indexEverything()
        let trip = try library.folder("Library/Trip")
        try #require(trip.failure == .permissionDenied)

        try await library.indexer.fingerprintWhatIsLeft()

        #expect(try library.folder("Library/Trip") == trip)
        #expect(try library.item("Library/Trip/a.jpg").contentFingerprint == nil)
    }

    enum RescanEnd: CaseIterable { case outage, stop, unreadable }

    /// Alone, as when I open it, or as one of all folders.
    @Test(arguments: [true, false], RescanEnd.allCases)
    func onlyAFailureOfTheFolderItselfMakesItStale(isAlone: Bool, end: RescanEnd) async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFolders("Library/Trip")
        nas.addFile("Library/Trip/a.jpg")
        try await library.indexEverything()
        let trip = try library.folder("Library/Trip")
        nas.addFile("Library/Trip/new.jpg")
        let stall = StalledReads()
        defer { stall.open() }
        switch end {
        case .outage: nas.setAfterListing { if $0 == "Library/Trip" { nas.setConnected(false) } }
        case .stop: nas.setAfterListing { if $0 == "Library/Trip" { try? stall.block() } }
        case .unreadable: nas.failListing(of: "Library/Trip", .permissionDenied)
        }

        let rescan = Task {
            if isAlone {
                _ = try await library.indexer.rescanFolder(trip.id)
            } else {
                try await library.rescanEverything()
            }
        }
        if end == .stop {
            try await stall.waitForBlocked(1)
            rescan.cancel()
        }
        let result = await rescan.result

        switch end {
        case .outage: #expect(throws: IndexingError.volumeDisconnected(folderID: trip.id)) { try result.get() }
        case .stop: #expect(throws: CancellationError.self) { try result.get() }
        case .unreadable: break
        }
        #expect(try library.folder("Library/Trip").indexState == (end == .unreadable ? .stale : .indexed))
        #expect(try !library.item("Library/Trip/a.jpg").isMissing)
    }

    @Test func openingAStaleFolderChecksIt() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        try await library.indexEverything()
        let before = try library.folder("Library/Trip")
        library.nas.failListing(of: "Library/Trip", .permissionDenied)
        // The second attempt finds it stale already.
        for _ in 1...2 {
            await #expect(throws: IndexingError.fileSystemFailure(folderID: before.id, error: .permissionDenied)) {
                try await library.indexer.rescanFolder(before.id)
            }
            #expect(try library.folder("Library/Trip").indexState == .stale)
        }

        library.nas.failListing(of: "Library/Trip", nil)
        library.nas.addFile("Library/Trip/new.jpg")
        library.clock.advance(by: 1_000)
        #expect(try await library.indexer.rescanFolder(before.id).addedItemCount == 1)
        // Opening a folder doesn't count as a complete check, so the time stays.
        #expect(try library.folder("Library/Trip") == before)
    }

    /// Otherwise a rescan would index a folder, or mark one as done that a job has to read.
    @Test(arguments: [false, true])
    func staleFoldersThatAnIndexJobHasToReadAreLeftToIt(waitsForAPausedJob: Bool) async throws {
        let library = try Library()
        let database = library.database
        library.nas.addFolders("Library/Trip")
        try await library.indexEverything()
        let id = try library.folder("Library/Trip").id
        if waitsForAPausedJob {
            _ = try queueFolders(library.catalog, [id])
            _ = try database.startNextIndexJob()
            _ = try database.interruptActiveIndexJob()
        } else {
            _ = try database.markFolderStale(folderID: id)
            try database.write { db in
                try db.execute(sql: "UPDATE folders SET last_checked_at = NULL WHERE display_name = 'Trip'")
            }
        }
        let stale = try library.folder("Library/Trip")
        try #require(stale.indexState == .stale)
        let earlier = library.nas.listings.count

        await #expect(throws: CatalogError.indexStateConflict(folderID: id, expected: .indexed, actual: .stale)) {
            try await library.indexer.rescanFolder(id)
        }
        #expect(library.nas.listings.count == earlier)
        #expect(try library.folder("Library/Trip") == stale)
    }

    /// Folders that need another look are inside each other here, and some are
    /// still missing.
    @Test func noFolderIsRescannedTwiceInOnePass() async throws {
        let library = try Library()
        let nas = library.nas
        let folders = ["Library/P", "Library/P/Back", "Library/P/Back/Deep", "Library/P/Stale"]
        try await library.indexAndMarkMissing(
            folders[0], folders[1], folders[2], folders[3], "Library/P/Listed"
        )
        // Only `P` and `P/Stale` are found, as if the rescan was then cut off.
        for path in ["Library/P", "Library/P/Stale"] {
            let folder = try library.folder(path)
            _ = try library.database.upsertFolder(
                volumeID: folder.volumeID, parentID: folder.parentID,
                path: folder.path, foundBy: .other
            )
        }
        // Its own lookup fails, so listing `P` finds it.
        nas.failLookup(of: "Library/P/Listed", .permissionDenied)
        let earlier = nas.listings.count

        try await library.rescanEverything()

        #expect(nas.listings.dropFirst(earlier).sorted() == ["Library", "Library/Other"]
            + (folders + ["Library/P/Listed"]).sorted())
        #expect(try library.missingPaths().isEmpty)
        #expect(try library.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    /// What is inside a deleted folder is gone with it, so looking there would
    /// only cost time.
    @Test func staleFoldersInsideADeletedOneAreNotLookedUp() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip", "Library/Trip/Day")
        try await library.indexEverything()
        for path in ["Library/Trip", "Library/Trip/Day"] {
            _ = try library.database.markFolderStale(folderID: library.folder(path).id)
        }
        library.nas.remove("Library/Trip")

        try await library.rescanEverything()

        #expect(library.nas.lookups == ["Library/Trip"])
        #expect(try library.missingPaths() == ["Library/Trip", "Library/Trip/Day"])
    }

    /// The first two were never completely indexed, which only an index job may do. The second
    /// failed as well. The third is inside a missing folder.
    @Test func scheduledRescanLeavesOtherStaleFoldersAlone() async throws {
        let library = try Library()
        let nas = library.nas
        let database = library.database
        nas.addFolders("Library/New", "Library/New/Gone", "Library/Failed", "Library/Trip", "Library/Trip/Day")
        try await library.indexEverything()
        nas.remove("Library/New/Gone")
        _ = try database.markFolderMissing(folderID: library.folder("Library/New/Gone").id)
        _ = try database.markFolderStale(folderID: library.folder("Library/New").id)
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET last_checked_at = NULL WHERE display_name = 'New'")
        }
        _ = try database.recordFolderFailure(
            folderID: library.folder("Library/Failed").id, failure: .permissionDenied
        )
        try database.write { db in
            try db.execute(sql: "UPDATE folders SET last_checked_at = NULL WHERE display_name = 'Failed'")
        }
        _ = try database.markFolderMissing(folderID: library.folder("Library/Trip").id)
        nas.failLookup(of: "Library/Trip", .permissionDenied)
        nas.listAsEmpty("Library")
        let earlier = nas.listings.count

        try await library.indexer.rescanScheduledFolders()

        #expect(nas.listings.dropFirst(earlier) == ["Library", "Library/Other"])
        #expect(nas.lookups.sorted() == ["Library/New/Gone", "Library/Trip"])
        for name in ["New", "Failed", "Trip/Day"] {
            #expect(try library.folder("Library/" + name).indexState == .stale)
        }
    }

    @Test func lookingForMissingFoldersDuringAnOutageIsADisconnect() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Trip")
        try await library.indexEverything()
        let trip = try library.folder("Library/Trip")
        _ = try library.database.markFolderMissing(folderID: trip.id)
        library.nas.failLookup(of: "Library/Trip", .permissionDenied)
        library.nas.setConnected(false)

        await #expect(throws: IndexingError.volumeDisconnected(folderID: trip.id)) {
            try await library.indexer.rescanScheduledFolders()
        }
        #expect(try library.folder("Library/Trip").isMissing)
    }

    // MARK: - Index jobs and rescans

    @Test func indexJobAndRescanGiveTheSameResult() async throws {
        var results: [[Entry]] = []
        for check in FolderCheck.allCases {
            let library = try Library()
            let nas = library.nas
            nas.addFolders("Library/Trip", "Library/Trip/Day", "Library/Back")
            nas.addFile("Library/Trip/a.jpg")
            nas.addFile("Library/Trip/b.jpg")
            nas.addFile("Library/Trip/Day/c.jpg")
            nas.addFile("Library/Back/d.jpg")
            nas.addFile("Library/e.jpg")
            nas.addFile("Library/f.jpg")
            try await library.indexEverything()
            let knownIDs = try Set(library.allItems().map(\.id))
            nas.move("Library/Back", to: "Elsewhere")
            nas.remove("Library/e.jpg")
            try await library.run(check)

            nas.move("Elsewhere", to: "Library/Back")
            nas.addFile("Library/e.jpg", size: 300, content: "e")
            nas.remove("Library/f.jpg")
            nas.remove("Library/Trip/b.jpg")
            nas.remove("Library/Trip/Day")
            try await library.run(check)
            // Only the job also uses up IDs for photos it knows, so those of new
            // ones differ.
            results.append(try library.entries().map { entry in
                var entry = entry
                if entry.size != nil, !knownIDs.contains(entry.id) {
                    entry.id = 0
                }
                return entry
            })
        }
        #expect(results.first == results.last)
        #expect(results.first?.filter(\.isMissing).map(\.path) == [
            "Library/Trip/Day", "Library/e.jpg", "Library/f.jpg",
            "Library/Trip/b.jpg", "Library/Trip/Day/c.jpg",
        ])
    }

    // MARK: - Renamed files

    /// The old name may still be there, so the new file could be a copy.
    @Test func renamedFileIsRecognizedOnceItsOldNameCanBeLookedUp() async throws {
        let library = try Library()
        library.nas.addFile("Library/old.jpg", content: "b")
        try await library.indexEverything()
        try await library.rescanEverything()
        try library.label("Library/old.jpg")
        let id = try library.item("Library/old.jpg").id
        library.nas.move("Library/old.jpg", to: "Library/new.jpg")
        library.nas.failLookup(of: "Library/old.jpg", .permissionDenied)

        try await library.rescanEverything()
        #expect(try !library.item("Library/old.jpg").isMissing)
        #expect(try library.item("Library/new.jpg").isProvisional)

        library.nas.failLookup(of: "Library/old.jpg", nil)
        try await library.rescanEverything()
        #expect(try library.items("Library/old.jpg").isEmpty)
        let renamed = try library.item("Library/new.jpg")
        #expect(renamed.id == id)
        #expect(renamed.colorLabel == .red)
    }

    /// The old photo takes its name back, and the one that had it meanwhile was
    /// renamed at the same time.
    @Test func replacedPhotoIsRecognizedUnderItsNewName() async throws {
        let library = try Library()
        let nas = library.nas
        nas.addFile("Library/a.jpg", content: "b")
        try await library.indexEverything()
        nas.remove("Library/a.jpg")
        try await library.rescanEverything()
        nas.addFile("Library/a.jpg", size: 200, content: "c")
        try await library.rescanEverything()
        let both = try library.items("Library/a.jpg").map(\.id)
        try #require(both.count == 2)
        _ = try library.database.setMediaItemColorLabel(itemID: both[1], label: .red)

        nas.move("Library/a.jpg", to: "Library/new.jpg")
        nas.addFile("Library/a.jpg", content: "b")
        try await library.rescanEverything()

        #expect(try [library.item("Library/a.jpg").id, library.item("Library/new.jpg").id] == both)
        #expect(try library.missingPaths().isEmpty)
    }

    /// A photo that was gone comes back with another modification time, or under
    /// the name of another missing one.
    @Test(arguments: ["Library/old.jpg", "Library/other.jpg"])
    func missingPhotoIsRecognizedByItsContentUnderATakenName(newPath: String) async throws {
        let library = try Library()
        library.nas.addFile("Library/old.jpg", content: "b")
        library.nas.addFile("Library/other.jpg", size: 200, content: "c")
        try await library.indexEverything()
        try await library.rescanEverything()
        let id = try library.item("Library/old.jpg").id
        library.nas.remove("Library/old.jpg")
        library.nas.remove("Library/other.jpg")
        try await library.rescanEverything()

        library.nas.addFile(newPath, modified: 77_000, content: "b")
        try await library.rescanEverything()

        let present = try library.items(newPath).filter { !$0.isMissing }
        #expect(present.map(\.id) == [id])
        #expect(try library.missingPaths() == ["Library/other.jpg"])
    }
}

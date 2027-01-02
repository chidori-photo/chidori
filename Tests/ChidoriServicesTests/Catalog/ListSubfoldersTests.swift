// Covers features/browsing/folder-tree.feature.
import Testing
import CatalogDefaults
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

/// A NAS with the root folder `Library`, of which the catalog knows nothing yet.
private struct Library {
    let nas = FakeNAS()
    let clock = FakeClock()
    let catalog: TestCatalog
    let mountResolver = FakeMountResolver(path: testMountPath)
    /// Only for the mount. Everything else is read from `nas`.
    let connection: FakeVolumeConnection
    let timeLimit = ManualTimeLimit()
    let indexer: CatalogIndexer
    let listSubfolders: ListSubfolders
    var database: CatalogDatabase { catalog.database }

    /// `decoder` reads photos for index jobs instead of the NAS.
    /// - Parameter maxReads: How many reads the indexer may have open at once.
    init(decoder: (any ImageDecoder)? = nil, maxReads: Int = 1) throws {
        catalog = try makeCatalog()
        connection = FakeVolumeConnection(mountResolver: mountResolver)
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: nas,
            decoder: decoder ?? nas.decoder,
            connection: nas,
            maxReads: maxReads,
            contentHasher: nas,
            clock: clock
        )
        let timeLimit = timeLimit
        listSubfolders = ListSubfolders(
            store: catalog.database,
            writer: catalog.writer,
            fileSystem: nas,
            connection: connection,
            reader: NASReader(maxReads: 2, maxThreads: 8) { timeLimit.schedule($0) }
        )
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try database.folders().first { $0.path.displayPath == path })
    }

    func paths() throws -> [String] {
        try database.folders().map(\.path.displayPath)
    }

    /// What expanding a folder in the tree does.
    @discardableResult
    func expand(_ path: String) async throws -> SubfolderListing {
        let listing = try #require(try await listSubfolders.execute(folderID: folder(path).id))
        _ = try await indexer.updateKnownSubfolders(from: listing)
        return listing
    }

    func index(_ path: String) async throws {
        _ = try ChooseIndexScope(store: database, writer: database).execute(.folders([folder(path).id]))
        _ = try await indexer.runNextJob()
    }

    /// "Library/B" with the subfolder "a", both indexed, and "Library/B" is stale. So expanding it
    /// lists it, and a check notices what happens to "a".
    func addStaleFolder() async throws {
        nas.addFolders("Library/A", "Library/B", "Library/B/a")
        nas.addFile("Library/A/a.jpg")
        nas.addFile("Library/B/a/photo.jpg", size: 200, modified: 2_000, content: "p")
        try await expand("Library")
        try await expand("Library/B")
        try await index("Library/A")
        try await index("Library/B")
        try await check()
        try markStale("Library/B")
    }

    /// As after a check that couldn't read the folder. The next one makes it indexed again.
    func markStale(_ path: String) throws {
        let folder = try folder(path)
        guard folder.indexState != .stale else { return }
        _ = try database.markFolderStale(folderID: folder.id)
    }

    /// A check for changes, some time after what came before.
    func check() async throws {
        clock.advance(by: 60_000)
        try await indexer.rescanScheduledFolders()
    }
}

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct ListSubfoldersTests {
    @Test func expandingFindsOnlyTheDirectSubfolders() async throws {
        let library = try Library()
        library.nas.addFolders("Library/B", "Library/A", "Library/A/Day", "Library/.hidden", "Library/@eaDir")
        library.nas.addFile("Library/a.jpg")

        let listing = try await library.expand("Library")
        #expect(listing.folder == (try library.folder("Library")))
        #expect(listing.subfolders.map(\.displayName) == ["A", "B"])
        #expect(library.nas.listings == ["Library"])
        #expect(try library.paths() == ["Library", "Library/A", "Library/B"])
        #expect(try library.database.folders().allSatisfy { $0.indexState == .notIndexed })
        #expect(try library.database.mediaItems(inFolder: library.catalog.root.id).isEmpty)
        #expect(try library.database.activeIndexJob() == nil)

        try await library.expand("Library/A")
        #expect(try library.paths().contains("Library/A/Day"))
    }

    @Test func indexedFolderIsLeftToRescans() async throws {
        let library = try Library()
        library.nas.addFolders("Library/A")
        try await library.expand("Library")
        try await library.index("Library/A")
        let listings = library.nas.listings

        #expect(try await library.listSubfolders.execute(folderID: library.folder("Library/A").id) == nil)
        #expect(library.nas.listings == listings)
    }

    @Test func expandingAgainFindsWhatChanged() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Gone", "Library/Gone/Day", "Library/Indexed", "Library/Trip", "Library/Trip/Day")
        library.nas.addFile("Library/Indexed/a.jpg")
        try await library.expand("Library")
        try await library.expand("Library/Gone")
        try await library.expand("Library/Trip")
        try await library.index("Library/Indexed")
        _ = try library.database.setFolderColorLabel(folderID: library.folder("Library/Gone").id, label: .red)
        let indexed = try library.folder("Library/Indexed")

        library.nas.remove("Library/Gone")
        library.nas.move("Library/Trip", to: "Library/TRIP")
        library.nas.addFolders("Library/New")
        try await library.expand("Library")
        #expect(try library.folder("Library/Gone").isMissing)
        #expect(try library.folder("Library/Gone/Day").isMissing)
        #expect(try library.folder("Library/TRIP/Day").isMissing == false)
        #expect(try library.folder("Library/New").indexState == .notIndexed)
        #expect(try library.folder("Library/Indexed") == indexed)

        library.nas.addFolders("Library/GONE")
        try await library.expand("Library")
        #expect(try library.folder("Library/GONE").isMissing == false)
        #expect(try library.folder("Library/GONE").colorLabel == .red)
        #expect(try library.folder("Library/GONE").subfoldersKnown == false)
        #expect(try library.folder("Library/GONE/Day").isMissing)

        library.nas.addFolders("Library/new")
        try await library.expand("Library")
        #expect(try library.folder("Library/New").otherName == "new")
    }

    /// Decision 0016: without a file that can be read, a wrong answer and a
    /// deleted folder look the same.
    @Test func nothingGoesMissingBeforeAPhotoWasIndexed() async throws {
        let library = try Library()
        library.nas.addFolders("Library/A")
        try await library.expand("Library")
        library.nas.remove("Library/A")
        try await library.expand("Library")
        #expect(try library.folder("Library/A").isMissing == false)
    }

    @Test(arguments: [FileSystemError.permissionDenied, .notFound, .ioFailure(5), .unavailable])
    func failedListingChangesNothing(error: FileSystemError) async throws {
        let library = try Library()
        library.nas.addFolders("Library/A")
        try await library.expand("Library")
        library.nas.addFolders("Library/B")
        library.nas.failListing(of: "Library", error)
        let before = try library.database.folders()

        let rootID = library.catalog.root.id
        let expected = error == .unavailable
            ? IndexingError.volumeDisconnected(folderID: rootID)
            : .fileSystemFailure(folderID: rootID, error: error)
        await #expect(throws: expected) { try await library.expand("Library") }
        #expect(try library.database.folders() == before)
        #expect(try library.database.failedFolders().isEmpty)

        library.nas.failListing(of: "Library", nil)
        #expect(try await library.expand("Library").subfolders.count == 2)
    }

    @Test func nothingIsReadWithoutTheVolume() async throws {
        let library = try Library()
        library.mountResolver.setPath(nil)
        await #expect(throws: IndexingError.volumeUnavailable) { try await library.expand("Library") }
        #expect(library.nas.listings.isEmpty)
        #expect(try library.folder("Library").subfoldersKnown == false)
    }

    /// An empty answer during an outage must not make the folder look empty.
    @Test(arguments: [true, false])
    func disconnectDuringTheListingChangesNothing(isMountedAgain: Bool) async throws {
        let library = try Library()
        library.nas.addFolders("Library/A")
        library.nas.listAsEmpty("Library")
        library.nas.setAfterListing { [mountResolver = library.mountResolver, connection = library.connection] _ in
            if isMountedAgain { connection.remount() } else { mountResolver.setPath(nil) }
        }
        await #expect(throws: IndexingError.volumeDisconnected(folderID: 1)) {
            try await library.expand("Library")
        }
        #expect(try library.folder("Library").subfoldersKnown == false)
    }

    @Test func slowFolderIsGivenUpOnWithoutHoldingUpOthers() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Slow", "Library/Fast", "Library/Fast/Day")
        try await library.expand("Library")
        let stalled = StalledReads()
        defer { stalled.open() }
        library.nas.setAfterListing { if $0 == "Library/Slow" { try? stalled.block() } }

        let slow = Task { try await library.expand("Library/Slow") }
        try await stalled.waitForRead(1)
        #expect(try await library.expand("Library/Fast").subfolders.map(\.displayName) == ["Day"])

        // Checking the connection again could take just as long, so the volume
        // isn't looked at any more.
        library.mountResolver.setPath(nil)
        let slowID = try library.folder("Library/Slow").id
        library.timeLimit.pass()
        await #expect(throws: IndexingError.fileSystemFailure(folderID: slowID, error: .timedOut)) {
            try await slow.value
        }
        #expect(try library.folder("Library/Slow").subfoldersKnown == false)
        #expect(stalled.blockedCount == 1)
    }

    @Test func canceledListingChangesNothing() async throws {
        let library = try Library()
        library.nas.addFolders("Library/A")
        let stalled = StalledReads()
        library.nas.setAfterListing { _ in try? stalled.block() }
        let listing = Task { try await library.expand("Library") }
        try await stalled.waitForRead(1)

        listing.cancel()
        await #expect(throws: CancellationError.self) { try await listing.value }
        stalled.open()
        try await waitUntil { stalled.allEnded }
        #expect(try library.paths() == ["Library"])
        #expect(try library.folder("Library").subfoldersKnown == false)
    }

    // MARK: - Next to other work

    @Test func expandingNextToARunningJobLeavesItAlone() async throws {
        let photos = StalledReads()
        defer { photos.open() }
        let library = try Library(decoder: photos.decoder)
        library.nas.addFolders(
            "Library/A", "Library/B", "Library/B/Gone", "Library/B/Old", "Library/C", "Library/C/Day"
        )
        library.nas.addFile("Library/A/a.jpg")
        library.nas.addFile("Library/A/b.jpg")
        try await library.expand("Library")
        try await library.expand("Library/B")
        // A known photo, so that folders can go missing at all.
        photos.letNewReadsPass()
        try await library.index("Library/A")
        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/A" { try? held.block() } }

        _ = try ChooseIndexScope(store: library.database, writer: library.database).execute(.everything)
        let job = Task { try await library.indexer.runNextJob() }
        try await held.waitForRead(1)
        library.nas.remove("Library/B/Gone")
        library.nas.move("Library/B/Old", to: "Library/B/OLD")

        // C hasn't been reached yet. The job indexes what is found in it.
        #expect(try await library.expand("Library/C").subfolders.map(\.indexState) == [.notIndexed])
        try await library.expand("Library/B")
        #expect(try library.folder("Library/B/Gone").isMissing == false)
        #expect(try library.folder("Library/B/Old").indexState == .indexing)
        #expect(try library.database.activeIndexJob()?.status == .running)

        held.open()
        #expect(try await job.value?.processedFolderCount == 6)
        #expect(try library.folder("Library/C/Day").indexState == .indexed)
        #expect(try library.folder("Library/B/OLD").indexState == .indexed)
        #expect(try library.folder("Library/B/Gone").isMissing)
        #expect(try library.database.failedFolders().isEmpty)
    }

    @Test func expandingNextToARescanLeavesItAlone() async throws {
        let library = try Library()
        library.nas.addFolders("Library/A", "Library/B", "Library/B/Gone")
        library.nas.addFile("Library/A/a.jpg")
        try await library.expand("Library")
        try await library.expand("Library/B")
        try await library.index("Library/A")
        library.nas.addFile("Library/A/b.jpg")
        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/A" { try? held.block() } }
        let rescannedID = try library.folder("Library/A").id
        let rescan = Task { try await library.indexer.rescanFolder(rescannedID) }
        try await held.waitForRead(1)

        library.nas.remove("Library/B/Gone")
        library.nas.addFolders("Library/B/New")
        #expect(try await library.expand("Library/B").subfolders.contains { $0.displayName == "New" })
        #expect(try library.folder("Library/B/Gone").isMissing == false)

        held.open()
        #expect(try await rescan.value.addedItemCount == 1)
        try await library.expand("Library/B")
        #expect(try library.folder("Library/B/Gone").isMissing)
    }

    /// Work that starts while a deleted folder is looked up goes first.
    @Test func startingToIndexEndsTheLookupsOfDeletedFolders() async throws {
        // The lookup below holds one of them.
        let library = try Library(maxReads: 2)
        library.nas.addFolders("Library/A", "Library/Gone")
        library.nas.addFile("Library/A/a.jpg")
        try await library.expand("Library")
        try await library.index("Library/A")
        library.nas.remove("Library/Gone")
        let held = StalledReads()
        defer { held.open() }
        library.nas.setBeforeLookup { if $0 == "Library/Gone" { try? held.block() } }
        let expanding = Task { try await library.expand("Library") }
        try await held.waitForRead(1)

        try await library.index("Library/A")
        #expect(try library.folder("Library/A").indexState == .indexed)
        #expect(held.blockedCount == 1, "indexing must not wait for the lookup")
        held.open()
        await #expect(throws: CancellationError.self) { try await expanding.value }
        #expect(try library.folder("Library/Gone").isMissing == false)
    }

    /// The listing still shows folders that were deleted right after it, and the
    /// index job has noticed that by the time the listing is stored.
    @Test func lateListingDoesNotBringBackDeletedFolders() async throws {
        let library = try Library()
        library.nas.addFolders("Library/A", "Library/B", "Library/B/Gone", "Library/B/Old")
        library.nas.addFile("Library/A/a.jpg")
        try await library.expand("Library")
        try await library.expand("Library/B")
        try await library.index("Library/A")
        library.nas.move("Library/B/Old", to: "Library/B/OLD")
        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/B" { try? held.block() } }
        let expanding = Task { try await library.expand("Library/B") }
        try await held.waitForRead(1)
        held.letNewReadsPass()

        library.nas.remove("Library/B/Gone")
        library.nas.remove("Library/B/OLD")
        try await library.index("Library/B")
        #expect(try library.folder("Library/B/Gone").isMissing)
        #expect(try library.folder("Library/B/Old").isMissing)

        held.open()
        _ = try await expanding.value
        #expect(try library.folder("Library/B/Gone").isMissing)
        #expect(try library.folder("Library/B/Old").isMissing)
    }

    /// The folder went missing itself after it was listed. What is inside it can only be
    /// found again after it.
    @Test func lateListingDoesNotBringBackFoldersInsideAMissingOne() async throws {
        let library = try Library()
        library.nas.addFolders("Library/A", "Library/B", "Library/B/Day")
        library.nas.addFile("Library/A/a.jpg")
        try await library.expand("Library")
        try await library.expand("Library/B")
        try await library.index("Library/A")
        library.nas.remove("Library/B/Day")
        try await library.expand("Library/B")
        #expect(try library.folder("Library/B/Day").isMissing)

        library.nas.addFolders("Library/B/Day")
        let listing = try #require(
            try await library.listSubfolders.execute(folderID: library.folder("Library/B").id))
        #expect(listing.changed.map(\.displayName) == ["Day"])
        library.nas.remove("Library/B")
        try await library.expand("Library")
        #expect(try library.folder("Library/B").isMissing)
        library.nas.addFolders("Library/B", "Library/B/Day")

        #expect(try await library.indexer.updateKnownSubfolders(from: listing) == false)
        #expect(try library.folder("Library/B").isMissing)
        #expect(try library.folder("Library/B/Day").isMissing)

        try await library.expand("Library")
        #expect(try !library.folder("Library/B").isMissing)
        #expect(try library.folder("Library/B/Day").isMissing)
        try await library.expand("Library/B")
        #expect(try !library.folder("Library/B/Day").isMissing)
    }

    // MARK: - A listing that arrives late

    @Test func lateListingDoesNotAddAFolderUnderItsOldName() async throws {
        let library = try Library()
        try await library.addStaleFolder()
        _ = try library.database.setFolderColorLabel(folderID: library.folder("Library/B/a").id, label: .red)
        let a = try library.folder("Library/B/a")
        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/B" { try? held.block() } }
        let expanding = Task { try await library.expand("Library/B") }
        try await held.waitForRead(1)
        held.letNewReadsPass()

        library.nas.move("Library/B/a", to: "Library/B/b")
        try await library.check()
        #expect(try library.folder("Library/B/b").id == a.id)
        held.open()
        let listing = try await expanding.value

        #expect(listing.subfolders.map(\.displayName) == ["b"])
        #expect(try library.paths() == ["Library", "Library/A", "Library/B", "Library/B/b"])
        #expect(try library.folder("Library/B/b").colorLabel == .red)
    }

    /// The check renames the folder after the listing was saved, and before the indexer looks up
    /// what the listing didn't show.
    @Test func lateListingDoesNotMarkARenamedFolderMissing() async throws {
        let library = try Library()
        try await library.addStaleFolder()
        library.nas.move("Library/B/a", to: "Library/away")
        let b = try library.folder("Library/B").id
        let listing = try #require(try await library.listSubfolders.execute(folderID: b))
        #expect(listing.absent.map(\.displayName) == ["a"])

        library.nas.move("Library/away", to: "Library/B/c")
        try await library.check()
        #expect(try library.folder("Library/B/c").isMissing == false)

        #expect(try await library.indexer.updateKnownSubfolders(from: listing) == false)
        #expect(try library.folder("Library/B/c").isMissing == false)
    }

    /// The catalog ends up with the same names as before. Only the checks in between tell.
    @Test func lateListingDoesNotAddAFolderThatWasRenamedAndRenamedBack() async throws {
        let library = try Library()
        try await library.addStaleFolder()
        library.nas.move("Library/B/a", to: "Library/B/b")
        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/B" { try? held.block() } }
        let expanding = Task { try await library.expand("Library/B") }
        try await held.waitForRead(1)
        held.letNewReadsPass()

        try await library.check()
        library.nas.move("Library/B/b", to: "Library/B/a")
        try await library.check()
        held.open()
        _ = try await expanding.value

        #expect(try library.paths() == ["Library", "Library/A", "Library/B", "Library/B/a"])
    }

    @Test func listingOfAFolderThatWentMissingMeanwhileChangesNothing() async throws {
        let library = try Library()
        try await library.addStaleFolder()
        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/B" { try? held.block() } }
        let listing = Task { try await library.listSubfolders.execute(folderID: library.folder("Library/B").id) }
        try await held.waitForRead(1)
        held.letNewReadsPass()

        library.nas.remove("Library/B")
        try await library.check()
        #expect(try library.folder("Library/B").isMissing)
        held.open()

        #expect(try await listing.value == nil)
        #expect(try library.folder("Library/B/a").isMissing)
    }

    @Test func listingIsGivenUpOnIfTheFolderKeepsChanging() async throws {
        let library = try Library()
        library.nas.addFolders("Library/Known")
        try await library.expand("Library")
        library.nas.addFolders("Library/Unsaved")
        let root = try library.folder("Library")
        // As if something else saved another subfolder during each listing.
        library.nas.setAfterListing { [database = library.database, nas = library.nas] _ in
            _ = try? database.upsertFolder(
                volumeID: root.volumeID, parentID: root.id,
                path: RelativePath("Library/Saved\(nas.listings.count)"), otherName: nil, foundBy: .other
            )
        }
        let listingsBefore = library.nas.listings.count

        await #expect(throws: SubfoldersKeptChanging(folderID: root.id)) {
            try await library.expand("Library")
        }
        #expect(library.nas.listings.count - listingsBefore == 3)
        #expect(try library.paths().contains("Library/Known"))
        #expect(try !library.paths().contains("Library/Unsaved"))
    }

    /// Subfolders change in every way while a listing is held, each time with whatever saves that.
    /// Afterwards the catalog has what the NAS has, and no more.
    @Test(arguments: 0..<24) func lateListingSavesNothingThatChangedSince(seed: UInt64) async throws {
        var random = SplitMix64(seed: seed)
        let library = try Library()
        try await library.addStaleFolder()
        var folders: Set<String> = ["a"]
        var gone: [String] = []
        var names = ["b", "c", "d", "e", "f", "g", "h"]
        /// Changes the NAS, and lets a check save that.
        func change() async throws {
            let existing = folders.sorted().randomElement(using: &random)
            switch Int.random(in: 0..<4, using: &random) {
            case 0:
                guard let old = existing else { return }
                let new = names.removeFirst()
                library.nas.move("Library/B/\(old)", to: "Library/B/\(new)")
                folders.remove(old)
                folders.insert(new)
            case 1:
                guard let old = existing else { return }
                library.nas.remove("Library/B/\(old)")
                folders.remove(old)
                gone.append(old)
            case 2:
                guard let back = gone.popLast() else { return }
                library.nas.addFolders("Library/B/\(back)")
                folders.insert(back)
            default:
                let new = names.removeFirst()
                library.nas.addFolders("Library/B/\(new)")
                folders.insert(new)
            }
            try await library.check()
        }
        // Some changes before the listing, so that it can be about more than one folder.
        for _ in 0..<2 { try await change() }
        try library.markStale("Library/B")

        let held = StalledReads()
        defer { held.open() }
        library.nas.setAfterListing { if $0 == "Library/B" { try? held.block() } }
        let expanding = Task { try await library.expand("Library/B") }
        try await held.waitForRead(1)
        held.letNewReadsPass()
        for _ in 0..<Int.random(in: 1...3, using: &random) { try await change() }
        held.open()
        _ = try await expanding.value

        let b = try library.folder("Library/B").id
        let present = try library.database.childFolders(parentID: b).filter { !$0.isMissing }
        #expect(Set(present.map(\.displayName)) == folders, "seed \(seed)")
    }

    /// A check finds out that a folder is missing while the user chooses a new one in it.
    @Test func choosingANewFolderInsideOneThatGoesMissingChangesNothing() throws {
        let library = try Library()
        _ = try library.database.addSubfolders([ListedSubfolder(path: RelativePath("Library/A"))], to: 1)
        let a = try library.folder("Library/A")
        let store = FindingStore(base: library.database) {
            _ = try library.database.markFolderMissing(folderID: a.id)
        }
        let volume = try #require(try library.database.volume(id: a.volumeID))

        #expect(throws: IndexSubtreeError.folderMissing) {
            _ = try ChooseIndexSubtrees(store: store, writer: library.database).execute([
                FolderLocation(volumeIdentity: volume.identity, relativePath: RelativePath("Library/A/New")),
            ])
        }
        #expect(try library.paths() == ["Library", "Library/A"])
        #expect(try library.database.activeIndexJob() == nil)
    }

    /// The scope is planned before it is stored, and a folder found in between
    /// would no longer fit the plan.
    @Test func choosingFoldersIncludesOneFoundAtTheSameMoment() throws {
        let library = try Library()
        _ = try library.database.addSubfolders([ListedSubfolder(path: RelativePath("Library/A"))], to: 1)
        let a = try library.folder("Library/A")
        let store = FindingStore(base: library.database) {
            _ = try library.database.addSubfolders(
                [ListedSubfolder(path: RelativePath("Library/A/New"))], to: a.id
            )
        }

        _ = try ChooseIndexScope(store: store, writer: library.database).execute(.folders([a.id]))
        #expect(try library.folder("Library/A").indexState == .indexing)
        #expect(try library.folder("Library/A/New").indexState == .indexing)
    }
}

/// Changes the catalog right after the first time all folders are read.
private final class FindingStore: CatalogStore, @unchecked Sendable {
    private let base: CatalogDatabase
    private var change: (() throws -> Void)?

    init(base: CatalogDatabase, change: @escaping () throws -> Void) {
        self.base = base
        self.change = change
    }

    func folders() throws -> [Folder] {
        let folders = try base.folders()
        let change = change
        self.change = nil
        try change?()
        return folders
    }

    func rootFolder() throws -> RootFolder? { try base.rootFolder() }
    func volume(id: Int64) throws -> Volume? { try base.volume(id: id) }
    func folder(id: Int64) throws -> Folder? { try base.folder(id: id) }
    func folderIndexStateCounts() throws -> [IndexState: Int] { try base.folderIndexStateCounts() }
    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] { try base.chosenFolderIndexStateCounts() }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] { try base.mediaItems(inFolder: folderID) }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

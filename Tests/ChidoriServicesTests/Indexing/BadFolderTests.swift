// Covers indexing past bad folders in features/indexing/index-jobs.feature and
// the connection check in features/indexing/nas-outages.feature.
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

struct BadFolderTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()
    private let decoder = FakeDecoder()
    private let mountResolver = FakeMountResolver(path: testMountPath)
    private let connection: FakeVolumeConnection
    private let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        connection = FakeVolumeConnection(mountResolver: mountResolver)
        indexer = makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            mountResolver: mountResolver,
            connection: connection
        )
    }

    // MARK: - Continuing

    @Test func badFoldersDoNotKeepTheOthersFromBeingIndexed() async throws {
        try addFolders(["Damaged", "Deleted", "Good", "Locked"])
        fileSystem.set(absolute("Library/Locked"), [directory("Inner")])
        fileSystem.fail(absolute("Library/Damaged"), .ioFailure(5))
        fileSystem.fail(absolute("Library/Deleted"), .notFound)
        fileSystem.fail(absolute("Library/Locked"), .permissionDenied)
        let job = try queueEverything(catalog)

        let report = try #require(try await indexer.runNextJob())

        #expect(report.jobID == job.id)
        #expect(report.processedFolderCount == 2)
        #expect(try catalog.database.activeIndexJob() == nil)
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
        #expect(try state("Good") == .indexed)
        #expect(try failures() == [
            "Damaged": .unreadable, "Deleted": .unreadable, "Locked": .permissionDenied,
        ])
        for name in ["Damaged", "Deleted", "Locked"] {
            #expect(try state(name) == .notIndexed)
        }
        #expect(try folder("Good").lastCheckedAt == 5_000)
        #expect(try folder("Locked").lastCheckedAt == nil)
    }

    /// So that the window can tell a new failure from the one that the user has read about.
    @Test func eachFailureHasItsTime() async throws {
        try addFolders(["Bad", "Good"])
        let clock = FakeClock()
        let indexer = makeIndexer(
            catalog: catalog, fileSystem: fileSystem, decoder: decoder, mountResolver: mountResolver,
            connection: connection, clock: clock)
        fileSystem.fail(absolute("Library/Bad"), .permissionDenied)
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        let bad = try folder("Bad").id
        #expect(indexer.failureTimes == [bad: 5_000])

        clock.advance(by: 100)
        _ = try ChooseIndexScope(store: catalog.database, writer: catalog.database).executeFailed()
        _ = try await indexer.runNextJob()
        #expect(indexer.failureTimes == [bad: 5_100])
    }

    /// The window can read the catalog at any moment, and a failure without its time would look
    /// like the one before.
    @Test func aFailureInTheCatalogAlreadyHasItsTime() async throws {
        try addFolders(["Bad"])
        fileSystem.fail(absolute("Library/Bad"), .permissionDenied)
        let times = Mutex<[[Int64: Int64]]>([])
        catalog.writer.setAfterFolderFailure { [indexer] in times.withLock { $0.append(indexer.failureTimes) } }
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(times.withLock(\.self) == [[try folder("Bad").id: 5_000]])
    }

    @Test func retryingIndexesTheFoldersThatFailed() async throws {
        try addFolders(["Bad", "Good"])
        fileSystem.fail(absolute("Library/Bad"), .permissionDenied)
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(try failures() == ["Bad": .permissionDenied])

        fileSystem.clearFailure(absolute("Library/Bad"))
        _ = try ChooseIndexScope(store: catalog.database, writer: catalog.database).executeFailed()
        let report = try #require(try await indexer.runNextJob())

        #expect(report.processedFolderCount == 1)
        #expect(try failures().isEmpty)
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    /// `Bad/Known/Deeper` is known from an earlier job, so it is already
    /// waiting when `Bad` fails, below a folder that is still indexed.
    @Test func nothingInsideABadFolderIsReadUntilTheNextJob() async throws {
        let bad = try addFolder("Library/Bad", in: catalog.root.id, .notIndexed)
        let known = try addFolder("Library/Bad/Known", in: bad.id, .indexed)
        _ = try addFolder("Library/Bad/Known/Deeper", in: known.id, .notIndexed)
        try addFolders(["Bad", "Good"])
        fileSystem.fail(absolute("Library/Bad"), .ioFailure(5))
        let choose = ChooseIndexScope(store: catalog.database, writer: catalog.database)
        _ = try #require(try choose.executeRemaining())
        // Pause in Good, which comes after Bad.
        decoder.setBefore { if $0.hasSuffix("Good/photo.jpg") { throw CancellationError() } }
        await #expect(throws: CancellationError.self) { try await indexer.runNextJob() }
        #expect(try state("Deeper") == .notIndexed)
        #expect(try state("Known") == .indexed)

        decoder.setBefore(nil)
        fileSystem.clearFailure(absolute("Library/Bad"))
        _ = try #require(try await indexer.runNextJob())

        #expect(try state("Good") == .indexed)
        #expect(try state("Deeper") == .notIndexed)
        #expect(try failures() == ["Bad": .unreadable])
        #expect(fileSystem.listedPaths.filter { $0.contains("Library/Bad") }
            == [absolute("Library/Bad")])
    }

    @Test func folderThatWasOnlyListedBeforeIsIndexedWhenAJobFindsIt() async throws {
        // Expanding a folder while the job runs lists its subfolders (#158).
        try addFolders(["New"])
        _ = try queueEverything(catalog)
        fileSystem.setBeforeListing { [catalog] path in
            if path == absolute("Library") {
                _ = try? catalog.database.upsertFolder(
                    volumeID: catalog.root.volumeID,
                    parentID: catalog.root.id,
                    path: RelativePath("Library/New"),
                    foundBy: .other
                )
            }
        }

        let report = try #require(try await indexer.runNextJob())

        #expect(report.processedFolderCount == 2)
        #expect(try state("New") == .indexed)
    }

    // MARK: - Several failures in a row

    @Test func sixBadFoldersInARowInterruptOnceAndTheNextResumeCompletes() async throws {
        let bad = (1...6).map { "Bad\($0)" }
        try addFolders(bad + ["Good"])
        for name in bad {
            fileSystem.fail(absolute("Library/" + name), .permissionDenied)
        }
        let job = try queueEverything(catalog)

        await #expect(throws: IndexingError.tooManyFolderFailures) {
            try await indexer.runNextJob()
        }
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
        #expect(try Set(failures().keys) == Set(bad.prefix(5)))
        #expect(try state("Good") == .notIndexed)

        let report = try #require(try await indexer.runNextJob())
        #expect(report.jobID == job.id)
        #expect(report.processedFolderCount == 1)
        #expect(try Set(failures().keys) == Set(bad))
        #expect(try state("Good") == .indexed)
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    @Test func goodFolderInBetweenStartsTheCountAgain() async throws {
        let names = ["A1", "A2", "A3", "A4", "B-Good", "C1", "C2", "C3", "C4"]
        try addFolders(names)
        for name in names where !name.hasSuffix("Good") {
            fileSystem.fail(absolute("Library/" + name), .permissionDenied)
        }
        _ = try queueEverything(catalog)

        _ = try #require(try await indexer.runNextJob())
        #expect(try failures().count == 8)
        #expect(try catalog.database.activeIndexJob() == nil)
    }

    /// A folder that is gone neither counts nor starts the count again. It says nothing about
    /// whether the others can be read.
    @Test func goneFoldersAreLeftOutOfTheCount() async throws {
        let gone = (1...5).map { "B-Gone\($0)" } + ["D-Gone"]
        let locked = (1...4).map { "C-Locked\($0)" } + ["E-Locked"]
        // The connection check needs a photo that was read, or it can't tell that a folder is gone.
        try addFolders(["A-Good"] + gone + locked + ["F-Good"])
        for name in gone { fileSystem.fail(absolute("Library/" + name), .notFound) }
        for name in locked { fileSystem.fail(absolute("Library/" + name), .permissionDenied) }
        _ = try queueEverything(catalog)

        await #expect(throws: IndexingError.tooManyFolderFailures) { try await indexer.runNextJob() }
        #expect(try Set(failures().keys) == Set(locked))
        #expect(try Set(catalog.database.folders().filter(\.isMissing).map(\.displayName)) == Set(gone))

        _ = try #require(try await indexer.runNextJob())
        #expect(try state("F-Good") == .indexed)
    }

    // MARK: - Errors that aren't about one folder

    /// A path that collides although each name was used once would be a bug, and
    /// not a problem with one folder.
    @Test(arguments: [CatalogError.storageFailure, .pathCollision(volumeID: 1, canonicalKey: "a")])
    func failedCatalogWriteInterruptsTheJobAndLeavesItResumable(error: CatalogError) async throws {
        try addFolders(["A", "B"])
        let job = try queueEverything(catalog)
        catalog.writer.setMediaFailure(error)

        await #expect(throws: error) { try await indexer.runNextJob() }
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
        #expect(try failures().isEmpty)

        catalog.writer.setMediaFailure(nil)
        _ = try #require(try await indexer.runNextJob())
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    @Test func missingVideoToolInterruptsTheJobAndLeavesItResumable() async throws {
        try addFolders(["A", "B"])
        fileSystem.set(absolute("Library/A"), [file("clip.mkv")])
        let job = try queueEverything(catalog)
        decoder.setVideoError(.toolUnavailable)

        await #expect(throws: IndexingError.imageDecoderUnavailable) {
            try await indexer.runNextJob()
        }
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
        #expect(try failures().isEmpty)

        decoder.setVideoError(nil)
        _ = try #require(try await indexer.runNextJob())
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    // MARK: - The connection check

    enum Outage: CaseIterable, Sendable {
        case unmounted
        case mountedAgain
        case notAnswering
        case knownFilesNotFound
    }

    /// During an outage macOS also returns these errors for good folders.
    @Test(arguments: [FileSystemError.notFound, .permissionDenied, .ioFailure(5)], Outage.allCases)
    func disconnectIsNotRecordedAsABadFolder(
        error: FileSystemError,
        outage: Outage
    ) async throws {
        try addFolders(["A", "B", "C"])
        let job = try queueEverything(catalog)
        for name in ["B", "C"] {
            fileSystem.fail(absolute("Library/" + name), error)
        }
        fileSystem.setBeforeFailure { [mountResolver, connection] _ in
            switch outage {
            case .unmounted: mountResolver.setPath(nil)
            case .mountedAgain: connection.remount()
            case .notAnswering: connection.setResult(.failed)
            case .knownFilesNotFound: connection.setResult(.gone)
            }
        }

        let failed = try await #require(throws: IndexingError.self) {
            try await indexer.runNextJob()
        }
        #expect(failed == .volumeDisconnected(folderID: try folder("B").id))
        #expect(try catalog.database.activeIndexJob()?.id == job.id)
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
        #expect(try failures().isEmpty)
        #expect(try state("A") == .indexed)

        fileSystem.setBeforeFailure(nil)
        fileSystem.clearFailure(absolute("Library/B"))
        fileSystem.clearFailure(absolute("Library/C"))
        mountResolver.setPath(testMountPath)
        connection.setResult(.succeeded)
        _ = try #require(try await indexer.runNextJob())
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    @Test func lostConnectionIsReportedWithoutACheck() async throws {
        try addFolders(["A", "B"])
        _ = try queueEverything(catalog)
        fileSystem.fail(absolute("Library/B"), .unavailable)

        await #expect(throws: IndexingError.self) { try await indexer.runNextJob() }
        #expect(connection.readPaths.isEmpty)
        #expect(try failures().isEmpty)
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
    }

    @Test func checkReadsAFileThisJobHasAlreadyRead() async throws {
        try addFolders(["A", "B"])
        _ = try queueEverything(catalog)
        fileSystem.fail(absolute("Library/B"), .permissionDenied)

        _ = try #require(try await indexer.runNextJob())
        #expect(connection.readPaths == [absolute("Library/A/photo.jpg")])
    }

    @Test func checkTriesAnotherFileIfTheFirstIsGone() async throws {
        try addFolders(["A", "B", "C"])
        // Enough files that the random choice finds one of them, not B's again.
        fileSystem.set(absolute("Library/A"), (1...30).map { file("\($0).jpg") })
        connection.setResult(.gone, atPath: absolute("Library/B/photo.jpg"))
        _ = try queueEverything(catalog)
        fileSystem.fail(absolute("Library/C"), .permissionDenied)

        _ = try #require(try await indexer.runNextJob())
        #expect(try failures() == ["C": .permissionDenied])
        #expect(connection.readPaths.first == absolute("Library/B/photo.jpg"))
        #expect(connection.readPaths.last?.hasPrefix(absolute("Library/A/")) == true)
    }

    @Test func checkGivesUpAfterThreeFilesThatAreGone() async throws {
        try addFolders(["A", "B"])
        connection.setResult(.gone)
        _ = try queueEverything(catalog)
        fileSystem.fail(absolute("Library/B"), .notFound)

        await #expect(throws: IndexingError.self) { try await indexer.runNextJob() }
        #expect(connection.readPaths.count == 3)
        #expect(try failures().isEmpty)
    }

    /// If the bad folder was renamed, its own files are gone too, and a check
    /// that reads them would report a disconnect forever.
    @Test func checkNeverReadsAFileInTheBadFolder() async throws {
        let bad = try addFolder("Library/Bad", in: catalog.root.id, .notIndexed)
        try addFolders(["Bad"])
        _ = try queueFolders(catalog, [bad.id])
        _ = try #require(try await indexer.runNextJob())
        #expect(try state("Bad") == .indexed)

        fileSystem.fail(absolute("Library/Bad"), .notFound)
        connection.setResult(.gone)
        _ = try queueFolders(catalog, [bad.id])
        _ = try #require(try await indexer.runNextJob())
        #expect(connection.readPaths.isEmpty)
        #expect(try failures() == ["Bad": .unreadable])
        #expect(try state("Bad") == .stale)
        #expect(try catalog.database.mediaItems(inFolder: bad.id).count == 1)
    }

    /// A renamed folder takes the files the job has read along. Files in other
    /// folders still show that the NAS answers. Those can be right next to it.
    @Test(arguments: ["Library", "Library/Year"])
    func checkLooksOutsideARenamedParentFolder(parent: String) async throws {
        fileSystem.set(absolute("Library"), [directory("Year")])
        fileSystem.set(absolute(parent), [directory("Other"), directory("Trips")])
        fileSystem.set(absolute(parent + "/Other"), [file("other.jpg")])
        fileSystem.set(absolute(parent + "/Trips"), [directory("A"), directory("B")])
        // So many files that random choices alone would hardly find other.jpg.
        fileSystem.set(absolute(parent + "/Trips/A"), (1...500).map { file("\($0).jpg") })
        connection.setResult(.gone)
        connection.setResult(.succeeded, atPath: absolute(parent + "/Other/other.jpg"))
        fileSystem.fail(absolute(parent + "/Trips/B"), .notFound)
        _ = try queueEverything(catalog)

        _ = try #require(try await indexer.runNextJob())

        #expect(try folder("B").isMissing)
        #expect(try failures().isEmpty)
        // The check after the lookup starts with the file that was there.
        #expect(connection.readPaths.count == 3)
        #expect(connection.readPaths.suffix(2).allSatisfy { $0 == absolute(parent + "/Other/other.jpg") })
    }

    /// chidori asks this again and again after an outage.
    @Test func theNASAnswersAlsoIfALargeFolderWasRenamed() async throws {
        try addFolders(["Other", "Renamed"])
        fileSystem.set(absolute("Library/Renamed"), (1...500).map { file("\($0).jpg") })
        _ = try queueEverything(catalog)
        _ = try #require(try await indexer.runNextJob())
        connection.setResult(.gone)
        connection.setResult(.succeeded, atPath: absolute("Library/Other/photo.jpg"))

        #expect(await indexer.checkNAS() == .answers)
    }

    /// A file that could never be read says nothing about the connection.
    @Test func unreadablePhotoInTheCatalogDoesNotLookLikeADisconnect() async throws {
        try addFolders(["A", "B"])
        fileSystem.set(absolute("Library/A"), [file("broken.jpg")])
        _ = try queueEverything(catalog)
        connection.setResult(.failed, atPath: absolute("Library/A/broken.jpg"))
        fileSystem.fail(absolute("Library/B"), .permissionDenied)

        _ = try #require(try await indexer.runNextJob())

        #expect(try failures() == ["B": .permissionDenied])
        #expect(try catalog.database.activeIndexJob() == nil)
    }

    @Test func unreadableRootFolderInANewCatalogIsAVolumeProblem() async throws {
        fileSystem.fail(absolute("Library"), .permissionDenied)
        let job = try queueEverything(catalog)

        await #expect(throws: IndexingError.volumeDisconnected(folderID: catalog.root.id)) {
            try await indexer.runNextJob()
        }
        #expect(try failures().isEmpty)
        #expect(try catalog.database.activeIndexJob()?.id == job.id)
        #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
    }

    @Test func rootFolderThatCannotBeReadDuringAnOutageIsADisconnect() async throws {
        try addFolders(["A"])
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        fileSystem.fail(absolute("Library"), .permissionDenied)
        connection.setResult(.failed)
        _ = try queueEverything(catalog)

        await #expect(throws: IndexingError.volumeDisconnected(folderID: catalog.root.id)) {
            try await indexer.runNextJob()
        }
        #expect(try failures().isEmpty)
    }

    @Test func undecodablePhotoIsUnsupportedOnlyWhileTheNASAnswers() async throws {
        try addFolders(["A", "B"])
        fileSystem.set(absolute("Library/B"), [file("broken.jpg")])
        let job = try queueEverything(catalog)
        connection.setResult(.failed)

        let failed = try await #require(throws: IndexingError.self) {
            try await indexer.runNextJob()
        }
        let folderB = try folder("B")
        #expect(failed == .volumeDisconnected(folderID: folderB.id))
        #expect(try catalog.database.mediaItems(inFolder: folderB.id).isEmpty)

        connection.setResult(.succeeded)
        _ = try #require(try await indexer.runNextJob())
        #expect(try catalog.database.mediaItems(inFolder: folderB.id).map(\.kind) == [.unsupported])
        #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    }

    // MARK: - Rescans

    @Test func missingItemAndItsReplacementAtTheSamePathStayApart() async throws {
        try addFolders(["A"])
        fileSystem.set(absolute("Library/A"), [file("a.jpg"), file("old.jpg")])
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        let folderA = try folder("A")
        // Nothing in the app creates such a pair yet (#118).
        try catalog.database.write { db in
            try db.execute(sql: """
                UPDATE media_items SET is_missing = 1, display_name = 'a.jpg',
                    canonical_name = 'a.jpg'
                WHERE display_name = 'old.jpg'
                """)
        }
        fileSystem.set(absolute("Library/A"), [file("a.jpg")])
        let before = try catalog.database.mediaItems(inFolder: folderA.id)
        #expect(before.map(\.isMissing) == [false, true])

        _ = try await indexer.rescanFolder(folderA.id)
        #expect(try catalog.database.mediaItems(inFolder: folderA.id) == before)
        _ = try queueFolders(catalog, [folderA.id])
        _ = try #require(try await indexer.runNextJob())
        #expect(try catalog.database.mediaItems(inFolder: folderA.id) == before)
    }

    @Test(arguments: [UncachedReadResult.succeeded, .failed])
    func rescanTellsABadFolderFromADisconnect(result: UncachedReadResult) async throws {
        try addFolders(["A", "B"])
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        let folderA = try folder("A")
        fileSystem.fail(absolute("Library/A"), .permissionDenied)
        connection.setResult(result)

        let expected: IndexingError = result == .succeeded
            ? .fileSystemFailure(folderID: folderA.id, error: .permissionDenied)
            : .volumeDisconnected(folderID: folderA.id)
        await #expect(throws: expected) { try await indexer.rescanFolder(folderA.id) }
    }

    enum Failure: CaseIterable, Sendable {
        case folder
        /// After another photo in the same folder was read.
        case photo
    }

    /// Many photos were moved, and chidori hasn't noticed yet. Random ones would all be gone,
    /// which looks like an outage. The check has just read another photo.
    @Test(arguments: Failure.allCases)
    func rescanChecksTheConnectionWithAFileItHasRead(failure: Failure) async throws {
        try addFolders(["A", "B", "Moved"])
        fileSystem.set(absolute("Library/Moved"), (1...500).map { file("\($0).jpg") })
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        // It has changed, so the rescan reads it.
        let read = absolute("Library/A/photo.jpg")
        fileSystem.set(absolute("Library/A"), [file("photo.jpg", size: 200)])
        switch failure {
        case .folder: fileSystem.fail(absolute("Library/B"), .permissionDenied)
        case .photo: fileSystem.set(absolute("Library/B"), [file("a.jpg"), file("broken.jpg"), file("photo.jpg")])
        }
        connection.setResult(.gone)
        connection.setResult(.succeeded, atPath: read)

        // Without fingerprints, which these files don't have.
        var rescan = ScheduledRescan(hashingLimit: 0)
        try await indexer.rescanScheduledFolders(&rescan)

        #expect(connection.readPaths == [read])
        #expect(try state("B") == (failure == .folder ? .stale : .indexed))
        #expect(try catalog.database.mediaItems(inFolder: folder("B").id).count == (failure == .folder ? 1 : 3))
    }

    /// Nothing has changed, so the rescan itself reads no photo. The first check chooses one at
    /// random, and it is as good for the next one.
    @Test func theNextCheckReadsTheFileThatTheLastOneRead() async throws {
        try addFolders(["A", "B", "Good"])
        fileSystem.set(absolute("Library/Good"), (1...500).map { file("\($0).jpg") })
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        for name in ["A", "B"] {
            fileSystem.fail(absolute("Library/" + name), .permissionDenied)
        }

        var rescan = ScheduledRescan(hashingLimit: 0)
        try await indexer.rescanScheduledFolders(&rescan)

        #expect(connection.readPaths.count == 2)
        #expect(Set(connection.readPaths).count == 1)
    }

    /// Reading an empty file proves nothing, so it doesn't push out the one before.
    @Test func anEmptyFileIsNotUsedForLaterChecks() async throws {
        try addFolders(["A", "B", "C"])
        fileSystem.set(absolute("Library/B"), [file("empty.jpg", size: 0)])
        _ = try queueEverything(catalog)
        fileSystem.fail(absolute("Library/C"), .permissionDenied)

        _ = try #require(try await indexer.runNextJob())
        #expect(connection.readPaths == [absolute("Library/A/photo.jpg")])
    }

    // MARK: - Helpers

    /// Puts folders with one photo each below Library on the NAS.
    private func addFolders(_ names: [String]) throws {
        fileSystem.set(absolute("Library"), names.map { directory($0) })
        for name in names {
            fileSystem.set(absolute("Library/" + name), [file("photo.jpg")])
        }
    }

    /// Adds a folder to the catalog, as if an earlier job had found it.
    private func addFolder(_ path: String, in parentID: Int64, _ state: IndexState) throws -> Folder {
        try catalog.database.seedFolder(parentID: parentID, path: path, indexState: state)
    }

    private func folder(_ name: String) throws -> Folder {
        try #require(try catalog.database.folders().first { $0.displayName == name })
    }

    private func state(_ name: String) throws -> IndexState {
        try folder(name).indexState
    }

    private func failures() throws -> [String: FolderFailure] {
        try catalog.database.folders().reduce(into: [:]) { $0[$1.displayName] = $1.failure }
    }
}

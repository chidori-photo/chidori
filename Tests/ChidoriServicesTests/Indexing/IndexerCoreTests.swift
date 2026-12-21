import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func indexerWalksEverythingAndClassifiesMedia() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    let rootAbsolute = absolute(testRootPath)
    let childAbsolute = absolute("Library/2024")
    let grandchildAbsolute = absolute("Library/2024/Trip")

    fileSystem.set(rootAbsolute, [
        file("a.jpg", size: 100, modified: 1_000),
        file("broken.jpg"),
        file("broken.mkv"),
        file("clip.mkv", size: 300, modified: 3_000),
        file("notes.txt", size: 50),
        file("._a.jpg"),
        file(".DS_Store"),
        directory(".DS_Store"), // junk name even as directory
        directory("@eaDir"),
        directory("2024"),
        FileEntry(name: "link", kind: .symlink),
        FileEntry(name: "socket", kind: .other),
        file("bad/name.jpg"),
        directory("bad/dir"),
        file("."),
        file(".."),
        file(""),
        file("bad\u{0}name.jpg"),
    ])
    fileSystem.set(childAbsolute, [directory("Trip"), file("b.jpg", size: 120)])
    fileSystem.set(grandchildAbsolute, [file("c.png", size: 130)])
    let job = try queueEverything(catalog)

    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        batchSize: 2
    )
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 3)
    #expect(report.indexedMediaCount == 7)

    let folders = try catalog.database.folders()
    #expect(folders.count == 3)
    #expect(folders.allSatisfy { $0.indexState == .indexed })
    let child = try #require(folders.first(where: { $0.path.displayPath == "Library/2024" }))
    let grandchild = try #require(folders.first(where: { $0.path.displayPath == "Library/2024/Trip" }))
    #expect(child.parentID == catalog.root.id)
    #expect(grandchild.parentID == child.id)
    #expect(!folders.contains(where: { $0.displayName == "@eaDir" }))

    let rootItems = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(rootItems.count == 5)
    let byPath = Dictionary(uniqueKeysWithValues: rootItems.map { ($0.path.displayPath, $0) })
    let photo = try #require(byPath["Library/a.jpg"])
    #expect(photo.kind == .photo)
    #expect(photo.metadata == .photo(try PhotoMetadata(
        captureDate: 100,
        width: 100,
        height: 50,
        orientation: .up
    )))
    #expect(photo.fileSize == 100)
    #expect(photo.modifiedAt == 1_000)
    #expect(photo.dateAdded == 5_000)
    #expect(photo.contentFingerprint == nil)

    let video = try #require(byPath["Library/clip.mkv"])
    #expect(video.kind == .video)
    #expect(video.metadata == .video(try VideoMetadata(
        captureDate: 222,
        width: 640,
        height: 480,
        durationMilliseconds: 3_000,
        codec: "h264"
    )))
    #expect(video.fileSize == 300)
    #expect(video.modifiedAt == 3_000)

    let brokenPhoto = try #require(byPath["Library/broken.jpg"])
    #expect(brokenPhoto.kind == .unsupported)
    #expect(brokenPhoto.metadata == .unsupported)
    let brokenVideo = try #require(byPath["Library/broken.mkv"])
    #expect(brokenVideo.kind == .unsupported)
    #expect(brokenVideo.metadata == .unsupported)
    let notes = try #require(byPath["Library/notes.txt"])
    #expect(notes.kind == .unsupported)
    #expect(notes.metadata == .unsupported)

    let childItems = try catalog.database.mediaItems(inFolder: child.id)
    #expect(childItems.count == 1)
    #expect(childItems[0].path.displayPath == "Library/2024/b.jpg")
    #expect(childItems[0].kind == .photo)
    let grandchildItems = try catalog.database.mediaItems(inFolder: grandchild.id)
    #expect(grandchildItems.count == 1)
    #expect(grandchildItems[0].path.displayPath == "Library/2024/Trip/c.png")
    #expect(grandchildItems[0].kind == .photo)

    #expect(decoder.videoCallPaths.count == 2)
    #expect(decoder.photoCallPaths.count == 4)
    #expect(!decoder.photoCallPaths.contains(where: { $0.hasSuffix("notes.txt") }))
    #expect(!fileSystem.listedPaths.contains(where: { $0.contains("@eaDir") }))
    #expect(!folders.contains(where: { $0.displayName == "bad/dir" }))

    let batches = catalog.writer.batchSizes
    #expect(!batches.isEmpty)
    #expect(batches.allSatisfy { $0 > 0 && $0 <= 2 })
    #expect(batches.reduce(0, +) == 7)
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try jobStatus(catalog.database, id: job.id) == "completed")
}

@Test func explicitScopeNeverListsUnselectedFolders() async throws {
    let catalog = try makeCatalog()
    let selected = try catalog.database.upsertFolder(
        volumeID: catalog.root.volumeID,
        parentID: catalog.root.id,
        path: try RelativePath("Library/Selected"),
        indexState: .notIndexed
    )
    let sibling = try catalog.database.upsertFolder(
        volumeID: catalog.root.volumeID,
        parentID: catalog.root.id,
        path: try RelativePath("Library/Sibling"),
        indexState: .notIndexed
    )
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [directory("Selected"), directory("Sibling")])
    fileSystem.set(absolute("Library/Selected"), [directory("Nested"), file("s.jpg")])
    fileSystem.set(absolute("Library/Selected/Nested"), [file("n.jpg")])
    fileSystem.set(absolute("Library/Sibling"), [file("never.jpg")])
    _ = try queueFolders(catalog, [selected.id])

    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
    let report = try #require(try await indexer.runNextJob())
    #expect(report.processedFolderCount == 2)
    #expect(report.indexedMediaCount == 2)

    let listed = Set(fileSystem.listedPaths)
    #expect(listed == Set([
        absolute("Library/Selected"),
        absolute("Library/Selected/Nested"),
    ]))
    #expect(!listed.contains(absolute("Library")))
    #expect(!listed.contains(absolute("Library/Sibling")))

    let folders = try catalog.database.folders()
    let root = try #require(folders.first(where: { $0.id == catalog.root.id }))
    let selectedAfter = try #require(folders.first(where: { $0.id == selected.id }))
    let nested = try #require(folders.first(where: { $0.path.displayPath == "Library/Selected/Nested" }))
    let siblingAfter = try #require(folders.first(where: { $0.id == sibling.id }))
    #expect(root.indexState == .notIndexed)
    #expect(selectedAfter.indexState == .indexed)
    #expect(nested.indexState == .indexed)
    #expect(siblingAfter.indexState == .notIndexed)
    #expect(try catalog.database.mediaItems(inFolder: sibling.id).isEmpty)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)
    #expect(try catalog.database.activeIndexJob() == nil)
}

@Test func cancellationStalesInProgressFoldersAndResumeSkipsIndexedOnes() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [directory("A"), directory("B")])
    fileSystem.set(absolute("Library/A"), [file("first.jpg")])
    fileSystem.set(absolute("Library/B"), [file("second.jpg")])
    let job = try queueEverything(catalog)
    decoder.setPhotoCancellationPath("first.jpg")

    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        batchSize: 2
    )
    await #expect(throws: CancellationError.self) {
        _ = try await indexer.runNextJob()
    }

    let interrupted = try #require(try catalog.database.activeIndexJob())
    #expect(interrupted.id == job.id)
    #expect(interrupted.status == .interrupted)
    let afterCancel = try catalog.database.folders()
    let rootAfterCancel = try #require(afterCancel.first(where: { $0.id == catalog.root.id }))
    let aAfterCancel = try #require(afterCancel.first(where: { $0.displayName == "A" }))
    let bAfterCancel = try #require(afterCancel.first(where: { $0.displayName == "B" }))
    #expect(rootAfterCancel.indexState == .indexed)
    #expect(aAfterCancel.indexState == .stale)
    #expect(bAfterCancel.indexState == .stale)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)
    #expect(fileSystem.listedPaths == [
        absolute("Library"),
        absolute("Library/A"),
    ])

    decoder.setPhotoCancellationPath(nil)
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 2)
    #expect(report.indexedMediaCount == 2)

    let listed = fileSystem.listedPaths
    #expect(listed.filter { $0 == absolute("Library") }.count == 1)
    #expect(listed.filter { $0 == absolute("Library/A") }.count == 2)
    #expect(listed.filter { $0 == absolute("Library/B") }.count == 1)
    let finalFolders = try catalog.database.folders()
    #expect(finalFolders.allSatisfy { $0.indexState == .indexed })
    #expect(try catalog.database.mediaItems(inFolder: aAfterCancel.id).count == 1)
    #expect(try catalog.database.mediaItems(inFolder: bAfterCancel.id).count == 1)
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try jobStatus(catalog.database, id: job.id) == "completed")
}

@Test func folderListingFailureInterruptsJobWithTypedErrorAndResumes() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [directory("A")])
    fileSystem.set(absolute("Library/A"), [file("a.jpg")])
    let job = try queueEverything(catalog)
    fileSystem.fail(absolute("Library/A"), .permissionDenied)

    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
    do {
        _ = try await indexer.runNextJob()
        Issue.record("expected fileSystemFailure")
    } catch let error as IndexingError {
        let folders = try catalog.database.folders()
        let child = try #require(folders.first(where: { $0.displayName == "A" }))
        #expect(error == .fileSystemFailure(folderID: child.id, error: .permissionDenied))
    }
    let interrupted = try #require(try catalog.database.activeIndexJob())
    #expect(interrupted.status == .interrupted)
    let folders = try catalog.database.folders()
    #expect(folders.first(where: { $0.id == catalog.root.id })?.indexState == .indexed)
    #expect(folders.first(where: { $0.displayName == "A" })?.indexState == .stale)

    fileSystem.clearFailure(absolute("Library/A"))
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    #expect(try catalog.database.activeIndexJob() == nil)
}

@Test func missingVolumeFailsWithoutStartingQueuedJob() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    let job = try queueEverything(catalog)

    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: TestMountResolver(paths: [:])
    )
    await #expect(throws: IndexingError.volumeUnavailable) {
        _ = try await indexer.runNextJob()
    }
    let active = try #require(try catalog.database.activeIndexJob())
    #expect(active.id == job.id)
    #expect(active.status == .queued)
    #expect(try catalog.database.folders().first?.indexState == .indexing)
    #expect(fileSystem.listedPaths.isEmpty)
}

@Test func decoderToolUnavailableInterruptsJobSafely() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [file("clip.mkv")])
    let job = try queueEverything(catalog)
    decoder.setVideoError(.toolUnavailable)

    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
    await #expect(throws: IndexingError.imageDecoderUnavailable) {
        _ = try await indexer.runNextJob()
    }
    let interrupted = try #require(try catalog.database.activeIndexJob())
    #expect(interrupted.id == job.id)
    #expect(interrupted.status == .interrupted)
    #expect(try catalog.database.folders().first?.indexState == .stale)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)
    #expect(decoder.videoCallPaths.count == 1)

    decoder.setVideoError(nil)
    let report = try #require(try await indexer.runNextJob())
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).first?.kind == .video)
}

@Test func runNextJobReturnsNilWithoutQueuedWork() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: TestMountResolver(paths: [:])
    )
    #expect(try await indexer.runNextJob() == nil)
    #expect(fileSystem.listedPaths.isEmpty)
    #expect(try catalog.database.folders().first?.indexState == .notIndexed)
}

@Test func orphanedRunningJobIsRecoveredAndResumed() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [file("a.jpg")])
    let job = try queueEverything(catalog)
    // Simulate a crash after the job started but before it finished.
    _ = try catalog.database.startNextIndexJob()
    let orphan = try #require(try catalog.database.activeIndexJob())
    #expect(orphan.id == job.id)
    #expect(orphan.status == .running)
    #expect(try catalog.database.folders().first?.indexState == .indexing)

    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).count == 1)
}

@Test func taskCancellationBetweenBatchesKeepsFlushedItemsAndResumes() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = PausingDecoder(pauseOnCall: 3)
    fileSystem.set(
        absolute("Library"),
        (1...5).map { file("photo\($0).jpg") }
    )
    let job = try queueEverything(catalog)
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        batchSize: 2
    )

    let task = Task { try await indexer.runNextJob() }
    await decoder.waitUntilStarted()
    task.cancel()
    decoder.resume()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }

    let interrupted = try #require(try catalog.database.activeIndexJob())
    #expect(interrupted.id == job.id)
    #expect(interrupted.status == .interrupted)
    let folderAfterCancel = try #require(
        try catalog.database.folders().first(where: { $0.id == catalog.root.id })
    )
    #expect(folderAfterCancel.indexState == .stale)

    // The first full batch was flushed; the in-progress batch was discarded.
    let persisted = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(persisted.count == 2)
    let beforeResume = Dictionary(uniqueKeysWithValues: persisted.map { item in
        (item.path.lastComponent, (item.id, item.randomKey, item.dateAdded))
    })

    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 5)
    let all = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(all.count == 5)
    for item in all {
        if let previous = beforeResume[item.path.lastComponent] {
            #expect(item.id == previous.0)
            #expect(item.randomKey == previous.1)
            #expect(item.dateAdded == previous.2)
        }
    }
    #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try jobStatus(catalog.database, id: job.id) == "completed")
}

@Test func interruptionPersistenceFailureIsSurfaced() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [file("a.jpg")])
    let job = try queueEverything(catalog)
    decoder.setPhotoCancellationPath("a.jpg")
    catalog.writer.setInterruptFailure(true)

    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
    await #expect(throws: IndexingError.interruptionFailed) {
        _ = try await indexer.runNextJob()
    }
    let stillRunning = try #require(try catalog.database.activeIndexJob())
    #expect(stillRunning.id == job.id)
    #expect(stillRunning.status == .running)
    #expect(try catalog.database.folders().first?.indexState == .indexing)

    // Once interruption can be persisted, the orphan recovery path resumes it.
    catalog.writer.setInterruptFailure(false)
    decoder.setPhotoCancellationPath(nil)
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try jobStatus(catalog.database, id: job.id) == "completed")
}

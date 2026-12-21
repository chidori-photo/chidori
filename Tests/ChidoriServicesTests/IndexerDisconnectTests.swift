import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func disconnectMidJobInterruptsWithoutLosingIndexedItemsAndResumes() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(
        absolute("Library"),
        [directory("A"), file("already.jpg", size: 100, modified: 1_000)]
    )
    fileSystem.set(
        absolute("Library/A"),
        [file("later.jpg", size: 200, modified: 2_000)]
    )
    fileSystem.fail(absolute("Library/A"), .unavailable)
    let job = try queueEverything(catalog)
    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)

    do {
        _ = try await indexer.runNextJob()
        Issue.record("expected volumeDisconnected")
    } catch let error as IndexingError {
        let folders = try catalog.database.folders()
        let child = try #require(folders.first(where: { $0.displayName == "A" }))
        #expect(error == .volumeDisconnected(folderID: child.id))
    }

    let active = try #require(try catalog.database.activeIndexJob())
    #expect(active.id == job.id)
    #expect(active.status == .interrupted)
    let foldersAfterDisconnect = try catalog.database.folders()
    #expect(foldersAfterDisconnect.first(where: { $0.id == catalog.root.id })?.indexState == .indexed)
    let childAfterDisconnect = try #require(
        foldersAfterDisconnect.first(where: { $0.displayName == "A" })
    )
    #expect(childAfterDisconnect.indexState == .stale)
    let rootItems = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(rootItems.count == 1)
    let original = rootItems[0]
    #expect(original.path.lastComponent == "already.jpg")
    #expect(try catalog.database.mediaItems(inFolder: childAfterDisconnect.id).isEmpty)

    // Reconnect and resume: already indexed items keep their identity.
    fileSystem.clearFailure(absolute("Library/A"))
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    let rootAfterResume = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(rootAfterResume.count == 1)
    #expect(rootAfterResume[0].id == original.id)
    #expect(rootAfterResume[0].randomKey == original.randomKey)
    #expect(rootAfterResume[0].dateAdded == original.dateAdded)
    #expect(try catalog.database.mediaItems(inFolder: childAfterDisconnect.id).count == 1)
    #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try jobStatus(catalog.database, id: job.id) == "completed")
    #expect(fileSystem.listedPaths.filter { $0 == absolute("Library") }.count == 1)
    #expect(fileSystem.listedPaths.filter { $0 == absolute("Library/A") }.count == 2)
}

@Test func listingNotFoundWhileStillMountedRemainsFileSystemFailure() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [directory("A"), file("kept.jpg")])
    fileSystem.set(absolute("Library/A"), [file("a.jpg")])
    fileSystem.fail(absolute("Library/A"), .notFound)
    let job = try queueEverything(catalog)
    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)

    do {
        _ = try await indexer.runNextJob()
        Issue.record("expected fileSystemFailure")
    } catch let error as IndexingError {
        let child = try #require(
            try catalog.database.folders().first(where: { $0.displayName == "A" })
        )
        #expect(error == .fileSystemFailure(folderID: child.id, error: .notFound))
    }
    let active = try #require(try catalog.database.activeIndexJob())
    #expect(active.id == job.id)
    #expect(active.status == .interrupted)
    let foldersAfter = try catalog.database.folders()
    #expect(foldersAfter.first(where: { $0.id == catalog.root.id })?.indexState == .indexed)
    #expect(foldersAfter.first(where: { $0.displayName == "A" })?.indexState == .stale)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).count == 1)

    fileSystem.clearFailure(absolute("Library/A"))
    let report = try #require(try await indexer.runNextJob())
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    #expect(try catalog.database.activeIndexJob() == nil)
}

@Test func listingNotFoundAfterUnmountMapsToVolumeDisconnected() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    let resolver = SwitchableMountResolver(path: testMountPath)
    fileSystem.set(absolute("Library"), [directory("A"), file("kept.jpg")])
    fileSystem.set(absolute("Library/A"), [file("a.jpg")])
    fileSystem.fail(absolute("Library/A"), .notFound)
    fileSystem.setBeforeFailure { path in
        if path.hasSuffix("/A") {
            resolver.setPath(nil)
        }
    }
    let job = try queueEverything(catalog)
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: resolver
    )
    do {
        _ = try await indexer.runNextJob()
        Issue.record("expected volumeDisconnected")
    } catch let error as IndexingError {
        let child = try #require(
            try catalog.database.folders().first(where: { $0.displayName == "A" })
        )
        #expect(error == .volumeDisconnected(folderID: child.id))
    }
    let active = try #require(try catalog.database.activeIndexJob())
    #expect(active.id == job.id)
    #expect(active.status == .interrupted)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).count == 1)
}

@Test func disconnectDuringDecodeStopsUnsupportedFallbackAndInterrupts() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let resolver = SwitchableMountResolver(path: testMountPath)
    fileSystem.set(absolute("Library"), [file("photo.jpg")])
    let job = try queueEverything(catalog)
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: DisconnectingDecoder(resolver: resolver),
        mountResolver: resolver
    )
    await #expect(throws: IndexingError.volumeDisconnected(folderID: catalog.root.id)) {
        _ = try await indexer.runNextJob()
    }
    let active = try #require(try catalog.database.activeIndexJob())
    #expect(active.id == job.id)
    #expect(active.status == .interrupted)
    let rootAfter = try #require(try catalog.database.folders().first(where: { $0.id == catalog.root.id }))
    #expect(rootAfter.indexState == .stale)
    // The disconnected photo must not be persisted as a false unsupported item.
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)

    resolver.setPath(testMountPath)
    let resumed = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: TestDecoder(),
        mountResolver: resolver
    )
    let report = try #require(try await resumed.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)
    let items = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(items.count == 1)
    #expect(items.first?.kind == .photo)
    #expect(try catalog.database.activeIndexJob() == nil)
}

@Test func missingVolumeRecoversOrphanedRunningJob() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    fileSystem.set(absolute("Library"), [file("a.jpg")])
    let job = try queueEverything(catalog)
    _ = try catalog.database.startNextIndexJob()
    let orphan = try #require(try catalog.database.activeIndexJob())
    #expect(orphan.status == .running)

    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: TestDecoder(),
        mountResolver: TestMountResolver(paths: [:])
    )
    await #expect(throws: IndexingError.volumeUnavailable) {
        _ = try await indexer.runNextJob()
    }
    let active = try #require(try catalog.database.activeIndexJob())
    #expect(active.id == job.id)
    #expect(active.status == .interrupted)
    #expect(try catalog.database.folders().first?.indexState == .stale)
    #expect(fileSystem.listedPaths.isEmpty)

    let resumed = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: TestDecoder()
    )
    let report = try #require(try await resumed.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.processedFolderCount == 1)
    #expect(try catalog.database.activeIndexJob() == nil)
    #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
}

@Test func missingVolumeLeavesInterruptedJobUnchanged() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    let job = try queueEverything(catalog)
    _ = try catalog.database.startNextIndexJob()
    _ = try catalog.database.interruptActiveIndexJob()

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
    #expect(active.status == .interrupted)
    #expect(try catalog.database.folders().first?.indexState == .stale)
    #expect(fileSystem.listedPaths.isEmpty)
}

@Test func decoderTimeoutFallsBackToUnsupportedItem() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let decoder = TestDecoder()
    fileSystem.set(absolute("Library"), [file("slow.jpg")])
    let job = try queueEverything(catalog)
    decoder.setPhotoError(.timedOut)

    let indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
    let report = try #require(try await indexer.runNextJob())
    #expect(report.jobID == job.id)
    #expect(report.indexedMediaCount == 1)
    let items = try catalog.database.mediaItems(inFolder: catalog.root.id)
    #expect(items.count == 1)
    #expect(items.first?.kind == .unsupported)
    #expect(items.first?.metadata == .unsupported)
    #expect(try catalog.database.activeIndexJob() == nil)
}

@Test func folderTreeIsLoadedOncePerJobAndMountJoiningHandlesEdgeCases() async throws {
    let mountCases: [(mount: String, listed: String)] = [
        ("/", "/Library"),
        ("/Volumes/My Share/", "/Volumes/My Share/Library"),
        ("/Volumes/Caf\u{00E9}/", "/Volumes/Caf\u{00E9}/Library"),
        ("/Volumes/Cafe\u{0301}/", "/Volumes/Cafe\u{0301}/Library"),
    ]
    for testCase in mountCases {
        let catalog = try makeCatalog()
        let fileSystem = TestFileSystem()
        let decoder = TestDecoder()
        fileSystem.set(testCase.listed, [directory("Child"), file("a.jpg")])
        fileSystem.set(testCase.listed + "/Child", [file("b.jpg")])
        _ = try queueEverything(catalog)
        let store = CountingStore(base: catalog.database)
        let indexer = CatalogIndexer(
            store: store,
            writer: catalog.writer,
            fileSystem: fileSystem,
            decoder: decoder,
            mountResolver: TestMountResolver(
                paths: [catalog.identity.canonicalKey: testCase.mount]
            ),
            contentHasher: NoopContentHasher(),
            clock: FixedClock(value: 5_000),
            randomSeed: 7,
            // Non-positive batch sizes are clamped to 1.
            batchSize: 0,
            metadataConcurrency: 1
        )
        let report = try #require(try await indexer.runNextJob())
        #expect(report.processedFolderCount == 2)
        #expect(report.indexedMediaCount == 2)
        #expect(store.foldersCallCount == 1)
        #expect(fileSystem.listedPaths == [testCase.listed, testCase.listed + "/Child"])
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
        #expect(try catalog.database.activeIndexJob() == nil)
    }
}

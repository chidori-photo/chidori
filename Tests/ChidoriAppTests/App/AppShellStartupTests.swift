// Covers features/app/startup-shell.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

@Test func openCreatesCatalogAndWiresServicesAdapters() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent("Chidori/catalog.sqlite")
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let fingerprint = try ContentFingerprint(
        fileSize: 100,
        sha256: String(repeating: "b", count: 64)
    )
    let hasher = FakeHasher(fingerprint: fingerprint)
    let environment = try makeTestEnvironment(
        databaseURL: databaseURL,
        fileSystem: fileSystem,
        hasher: hasher
    )

    #expect(FileManager.default.fileExists(atPath: databaseURL.deletingLastPathComponent().path))
    #expect(FileManager.default.fileExists(atPath: databaseURL.path))

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try environment.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    #expect(root.indexState == .notIndexed)

    let coverageBefore = try environment.getIndexCoverage.execute()
    #expect(coverageBefore.indexedFolderCount == 0)
    #expect(coverageBefore.notIndexedFolderCount == 1)
    #expect(coverageBefore.activeJob == nil)

    let status = try await environment.getVolumeStatus.execute()
    #expect(status.availability == .available)
    #expect(status.identity == identity)

    let plan = try environment.chooseIndexScope.execute(.everything)
    #expect(plan.coveredFolderIDs == [root.id])
    let report = try #require(try await environment.indexer.runNextJob())
    #expect(report.processedFolderCount == 1)
    #expect(report.indexedMediaCount == 1)

    let media = try environment.catalogStore.mediaItems(inFolder: root.id)
    #expect(media.count == 1)
    #expect(media[0].dateAdded == 1_234)
    #expect(media[0].contentFingerprint == nil)
    let coverageAfter = try environment.getIndexCoverage.execute()
    #expect(coverageAfter.indexedFolderCount == 1)
    #expect(coverageAfter.activeJob == nil)

    let rescan = try await environment.indexer.rescanFolder(root.id, policy: .scheduled)
    #expect(rescan.adoptedRenameMoveCount == 0)
    let rescanned = try environment.catalogStore.mediaItems(inFolder: root.id)
    #expect(rescanned.first?.contentFingerprint == fingerprint)
    #expect(!fileSystem.listedPaths.isEmpty)
    #expect(fileSystem.listedPaths.allSatisfy { $0 == "/Volumes/Test/Library" })
}

@Test func openMapsDirectoryAndCatalogFailuresToStartupErrors() throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    let blocker = directory.appendingPathComponent("not-a-directory")
    try Data("x".utf8).write(to: blocker)
    let blockedDatabaseURL = blocker.appendingPathComponent("catalog.sqlite")
    #expect(throws: AppStartupError.catalogDirectoryUnavailable) {
        _ = try AppEnvironment.open(
            databaseURL: blockedDatabaseURL,
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("Cache")
        )
    }

    let directoryAsDatabase = directory.appendingPathComponent("existing-directory", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryAsDatabase, withIntermediateDirectories: true)
    #expect(throws: AppStartupError.catalogOpenFailed) {
        _ = try AppEnvironment.open(
            databaseURL: directoryAsDatabase,
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("Cache")
        )
    }
}

@MainActor
@Test func appModelStartsOnceAndReportsReadyOrFailure() async throws {
    let failing = AppModel(openEnvironment: { throw AppStartupError.catalogOpenFailed })
    guard case .opening = failing.phase else {
        Issue.record("expected opening before start")
        return
    }
    await failing.start()
    guard case .failed(.catalogOpenFailed) = failing.phase else {
        Issue.record("expected catalogOpenFailed after failed start")
        return
    }

    let unexpected = AppModel(openEnvironment: { throw UnexpectedFailure() })
    await unexpected.start()
    guard case .failed(.unexpected) = unexpected.phase else {
        Issue.record("expected unexpected error mapping")
        return
    }

    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    let counter = OpenCounter()
    let ready = AppModel(openEnvironment: {
        counter.increment()
        return environment
    })
    await ready.start()
    guard case .ready = ready.phase else {
        Issue.record("expected ready after successful start")
        return
    }
    await ready.start()
    #expect(counter.value == 1)
    guard case .noRootFolder = ready.libraryState else {
        Issue.record("expected a new catalog to have no root folder")
        return
    }
}

@MainActor
@Test func appModelAddsChosenRootFolderAndLoadsSnapshot() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let folderURL = URL(fileURLWithPath: "/Volumes/Test/Library", isDirectory: true)
    let resolver = FakeFolderLocationResolver(outcomes: [
        folderURL.path: .success(FolderLocation(
            volumeIdentity: identity,
            relativePath: try RelativePath("Library")
        )),
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        folderLocationResolver: resolver
    )
    let picker = FakeFolderPicker([folderURL])
    let model = AppModel(openEnvironment: { environment }, folderPicker: picker)
    picker.inspectBusy = { model.isAddingRootFolder }
    await model.start()
    guard case .noRootFolder = model.libraryState else {
        Issue.record("expected empty catalog before adding root")
        return
    }

    await model.addRootFolder()
    #expect(picker.callCount == 1)
    #expect(picker.sawBusyDuringPicker)
    #expect(!model.isAddingRootFolder)
    #expect(model.rootFolderError == nil)
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected a loaded library snapshot after adding root")
        return
    }
    #expect(snapshot.rootFolder?.path == (try RelativePath("Library")))
    #expect(snapshot.rootFolder?.indexState == .notIndexed)
    #expect(snapshot.coverage?.notIndexedFolderCount == 1)
    #expect(snapshot.coverage?.indexedFolderCount == 0)
    #expect(snapshot.volumeStatus?.availability == .available)
    #expect(snapshot.volumeStatus?.identity == identity)
}

@MainActor
@Test func appModelHandlesPickerCancelLocationFailureAndExistingRoot() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let folderURL = URL(fileURLWithPath: "/Volumes/Test/Library", isDirectory: true)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))

    let cancelEnvironment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("cancel/catalog.sqlite")
    )
    let cancelPicker = FakeFolderPicker([nil])
    let cancelling = AppModel(openEnvironment: { cancelEnvironment }, folderPicker: cancelPicker)
    await cancelling.start()
    await cancelling.addRootFolder()
    #expect(cancelPicker.callCount == 1)
    #expect(cancelling.rootFolderError == nil)
    guard case .noRootFolder = cancelling.libraryState else {
        Issue.record("expected cancellation to keep the empty state")
        return
    }

    let failingEnvironment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("failing/catalog.sqlite"),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            folderURL.path: .failure(.volumeRootSelected),
        ])
    )
    let failingPicker = FakeFolderPicker([folderURL])
    let failing = AppModel(openEnvironment: { failingEnvironment }, folderPicker: failingPicker)
    await failing.start()
    await failing.addRootFolder()
    #expect(failing.rootFolderError == .folderLocation(.volumeRootSelected))
    #expect(!(failing.rootFolderError?.userMessage.isEmpty ?? true))
    guard case .noRootFolder = failing.libraryState else {
        Issue.record("expected failed add to keep the empty state")
        return
    }
    await failing.addRootFolder()
    #expect(failing.rootFolderError == .folderLocation(.volumeRootSelected))
    guard case .noRootFolder = failing.libraryState else {
        Issue.record("expected cancelled retry to keep the empty state")
        return
    }

    let existingEnvironment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("existing/catalog.sqlite"),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            folderURL.path: .success(FolderLocation(
                volumeIdentity: identity,
                relativePath: try RelativePath("Other")
            )),
        ])
    )
    _ = try existingEnvironment.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )
    let existingPicker = FakeFolderPicker([folderURL])
    let existing = AppModel(openEnvironment: { existingEnvironment }, folderPicker: existingPicker)
    await existing.start()
    guard case .ready(let before) = existing.libraryState else {
        Issue.record("expected an existing root to load")
        return
    }
    await existing.addRootFolder()
    #expect(existing.rootFolderError == .rootAlreadyExists)
    guard case .ready(let after) = existing.libraryState else {
        Issue.record("expected existing root to remain")
        return
    }
    #expect(before.rootFolder == after.rootFolder)
    #expect(after.rootFolder?.path == (try RelativePath("Library")))
}

@Test func coverageTextMeasuresWhatIChose() throws {
    // Hundreds of folders I never chose don't make the library look unfinished.
    func text(_ chosen: [IndexState: Int], job: IndexJobStatus? = nil) throws -> String {
        LibrarySummaryText.coverageText(try IndexCoverage(
            rootID: 1,
            indexedFolderCount: chosen[.indexed] ?? 0,
            indexingFolderCount: chosen[.indexing] ?? 0,
            staleFolderCount: chosen[.stale] ?? 0,
            notIndexedFolderCount: 900,
            activeJob: job.map { IndexJob(id: 1, rootID: 1, scope: .everything, status: $0) },
            chosenFolderCounts: chosen
        ))
    }
    #expect(try text([:]) == "Not indexed yet")
    #expect(try text([.indexed: 40]) == "Everything you chose is indexed (40 folders)")
    #expect(try text([.indexed: 1]) == "Everything you chose is indexed (1 folder)")
    #expect(try text([.indexed: 37, .stale: 2, .notIndexed: 1])
        == "37 of 40 chosen folders indexed, 2 stale")
    #expect(try text([.indexed: 39, .notIndexed: 1]) == "39 of 40 chosen folders indexed")
    #expect(try text([.notIndexed: 1]) == "0 of 1 chosen folder indexed")
    #expect(try text([.indexed: 5, .indexing: 1]) == "5 of 6 chosen folders indexed, indexing in progress")

    // Pausing makes folders stale, so the job's state says enough.
    #expect(try text([.indexed: 5, .stale: 1], job: .interrupted)
        == "5 of 6 chosen folders indexed, indexing paused")
    #expect(try text([.indexed: 6], job: .queued) == "6 of 6 chosen folders indexed, indexing queued")
    #expect(try text([.indexing: 6], job: .running)
        == "0 of 6 chosen folders indexed, indexing in progress")
    #expect(try text([:], job: .interrupted) == "The folders you chose are missing, indexing paused")
}

@Test func detailsCountTheWholeLibrary() throws {
    let coverage = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 5,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 900,
        activeJob: nil,
        chosenFolderCounts: [.indexed: 5]
    )
    #expect(LibrarySummaryText.coverageDetails(coverage).contains("Indexed 5"))
    #expect(LibrarySummaryText.coverageDetails(coverage).contains("Not indexed 900"))
}

@Test func volumeAndRootFolderTextSaysWhatToDo() {
    #expect(LibrarySummaryText.volumeText(.available) == "Volume available")
    #expect(LibrarySummaryText.volumeText(.unavailable).contains("Mount it in Finder"))
    #expect(LibrarySummaryText.volumeText(.unavailable).contains("Check Volume Again"))
    #expect(AppModel.RootFolderActionError.folderLocation(.unsupportedVolume).userMessage.contains("SMB"))
    #expect(AppModel.RootFolderActionError.failed.userMessage.contains("permissions"))
    #expect(AppModel.RootFolderActionError.rootAlreadyExists.userMessage.contains("shown below"))

    #expect(LibrarySummaryText.folderStateText(.notIndexed) == "Not indexed")
    #expect(LibrarySummaryText.folderStateText(.indexing) == "Indexing")
    #expect(LibrarySummaryText.folderStateText(.indexed) == "Indexed")
    #expect(LibrarySummaryText.folderStateText(.stale) == "Stale")
    #expect(AppModel.IndexingActionError.volumeDisconnected.userMessage.contains("Reconnect"))
    #expect(AppModel.IndexingActionError.volumeUnavailable.userMessage.contains("Mount it"))
    #expect(AppModel.IndexingActionError.folderLocation(.volumeNotMounted).userMessage.contains("Mount it"))
    #expect(AppModel.IndexingActionError.decoderUnavailable.userMessage.contains("tools"))
}

@MainActor
@Test func appModelLoadsRootFolderAndDefaultsBrowserSelection() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite")
    )
    try addLibraryRoot(to: environment)
    let root = try #require(try environment.catalogStore.rootFolder())
    let model = AppModel(openEnvironment: { environment })
    await model.start()

    #expect(model.folderRows.count == 1)
    #expect(model.folderRows.first?.folder.id == root.id)
    #expect(model.folderRows.first?.depth == 0)
    #expect(model.selectedFolderID == root.id)
    #expect(model.folderContents?.folder.id == root.id)
    #expect(model.folderContents?.folder.indexState == .notIndexed)
    #expect(model.folderContents?.items.isEmpty == true)
    #expect(model.browserError == nil)
}

@Test func mediaItemTextLabelsKindAndMissingState() throws {
    let folderID: Int64 = 1
    let volumeID: Int64 = 1
    let photo = try MediaItem(
        id: 1,
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath("Library/a.jpg"),
        randomKey: try #require(RandomKey(1)),
        metadata: .photo(try PhotoMetadata()),
        fileSize: 1,
        modifiedAt: 1,
        dateAdded: 1,
        contentFingerprint: nil
    )
    let video = try MediaItem(
        id: 2,
        volumeID: volumeID,
        folderID: folderID,
        kind: .video,
        path: try RelativePath("Library/b.mkv"),
        randomKey: try #require(RandomKey(2)),
        metadata: .video(try VideoMetadata()),
        fileSize: 1,
        modifiedAt: 1,
        dateAdded: 1,
        contentFingerprint: nil
    )
    let unsupported = try MediaItem(
        id: 3,
        volumeID: volumeID,
        folderID: folderID,
        kind: .unsupported,
        path: try RelativePath("Library/c.raw"),
        randomKey: try #require(RandomKey(3)),
        metadata: .unsupported,
        fileSize: 1,
        modifiedAt: 1,
        dateAdded: 1,
        contentFingerprint: nil
    )
    let missing = try MediaItem(
        id: 4,
        volumeID: volumeID,
        folderID: folderID,
        kind: .photo,
        path: try RelativePath("Library/d.jpg"),
        randomKey: try #require(RandomKey(4)),
        metadata: .photo(try PhotoMetadata()),
        fileSize: 1,
        modifiedAt: 1,
        dateAdded: 1,
        contentFingerprint: nil,
        isMissing: true
    )
    #expect(LibrarySummaryText.mediaItemText(photo) == "Photo")
    #expect(LibrarySummaryText.mediaItemText(video) == "Video")
    #expect(LibrarySummaryText.mediaItemText(unsupported) == "Unsupported")
    #expect(LibrarySummaryText.mediaItemText(missing) == "Missing")
}

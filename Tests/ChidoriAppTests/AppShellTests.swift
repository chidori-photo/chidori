import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private final class FakeFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private let listing: [String: [FileEntry]]
    private var calls: [String] = []
    private var onMainThread = false

    init(_ listing: [String: [FileEntry]]) {
        self.listing = listing
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.lock()
        defer { lock.unlock() }
        calls.append(path)
        onMainThread = onMainThread || Thread.isMainThread
        return listing[path] ?? []
    }

    var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    var listedOnMainThread: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onMainThread
    }

    func resetCalls() {
        lock.lock()
        calls.removeAll()
        lock.unlock()
    }
}

private final class DelayedDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var delay: Duration?
    private var shouldThrow = false

    init(delay: Duration? = nil) {
        self.delay = delay
    }

    func setDelay(_ delay: Duration?) {
        lock.lock()
        self.delay = delay
        lock.unlock()
    }

    private func snapshot() -> (Duration?, Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (delay, shouldThrow)
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        let (currentDelay, fail) = snapshot()
        if let currentDelay {
            try await Task.sleep(for: currentDelay)
        }
        if fail {
            throw ImageDecodingError.unreadable
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

private struct FakeDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

private struct FakeMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

private struct FakeHasher: ContentHasher {
    let fingerprint: ContentFingerprint

    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        fingerprint
    }
}

private struct FakeClock: CatalogClock {
    let value: Int64

    func nowMilliseconds() -> Int64 {
        value
    }
}

private final class OpenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("chidori-app-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private struct FakeFolderLocationResolver: FolderLocationResolver {
    let outcomes: [String: Result<FolderLocation, FolderLocationError>]

    func location(forFolderAtPath path: String) throws -> FolderLocation {
        guard let outcome = outcomes[path] else {
            throw FolderLocationError.volumeNotMounted
        }
        return try outcome.get()
    }
}

@MainActor
private final class FakeFolderPicker: FolderPicker {
    private var urls: [URL?]
    private var multipleURLs: [[URL]]
    private(set) var callCount = 0
    private(set) var multipleCallCount = 0
    private(set) var sawBusyDuringPicker = false
    var inspectBusy: (() -> Bool)?

    init(_ urls: [URL?] = [], multiple: [[URL]] = []) {
        self.urls = urls
        self.multipleURLs = multiple
    }

    func chooseFolder() -> URL? {
        callCount += 1
        sawBusyDuringPicker = inspectBusy?() ?? false
        guard !urls.isEmpty else {
            return nil
        }
        return urls.removeFirst()
    }

    func chooseFolders() -> [URL] {
        multipleCallCount += 1
        sawBusyDuringPicker = inspectBusy?() ?? false
        guard !multipleURLs.isEmpty else {
            return []
        }
        return multipleURLs.removeFirst()
    }
}

private func makeTestEnvironment(
    databaseURL: URL,
    fileSystem: FakeFileSystem = FakeFileSystem([:]),
    decoder: any ImageDecoder = FakeDecoder(),
    mountResolver: any VolumeMountResolver = FakeMountResolver(path: "/Volumes/Test"),
    hasher: FakeHasher? = nil,
    folderLocationResolver: any FolderLocationResolver = FakeFolderLocationResolver(outcomes: [:])
) throws -> AppEnvironment {
    let fingerprint = try ContentFingerprint(
        fileSize: 100,
        sha256: String(repeating: "a", count: 64)
    )
    return try AppEnvironment.open(
        databaseURL: databaseURL,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: mountResolver,
        contentHasher: hasher ?? FakeHasher(fingerprint: fingerprint),
        clock: FakeClock(value: 1_234),
        folderLocationResolver: folderLocationResolver,
        randomSeed: 7
    )
}

private func addLibraryRoot(to environment: AppEnvironment, path: String = "Library") throws {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    _ = try environment.addRootFolder.execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath(path))
    )
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(5),
    _ condition: @MainActor @escaping () -> Bool
) async {
    let deadline = ContinuousClock.now + timeout
    while !condition() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@Test func catalogLocationPointsInsideApplicationSupport() throws {
    let base = URL(
        fileURLWithPath: "/Users/example/Library/Application Support",
        isDirectory: true
    )
    let url = AppCatalogLocation.databaseURL(in: base)
    #expect(url.path == "/Users/example/Library/Application Support/Chidori/catalog.sqlite")
    let defaultURL = try AppCatalogLocation.defaultDatabaseURL()
    #expect(defaultURL.path.hasSuffix("/Library/Application Support/Chidori/catalog.sqlite"))
}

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

    let status = try environment.getVolumeStatus.execute()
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
        _ = try AppEnvironment.open(databaseURL: blockedDatabaseURL)
    }

    let directoryAsDatabase = directory.appendingPathComponent("existing-directory", isDirectory: true)
    try FileManager.default.createDirectory(at: directoryAsDatabase, withIntermediateDirectories: true)
    #expect(throws: AppStartupError.catalogOpenFailed) {
        _ = try AppEnvironment.open(databaseURL: directoryAsDatabase)
    }
}

private struct UnexpectedFailure: Error {}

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

@Test func librarySummaryTextShowsHonestPartialCoverageAndRecovery() throws {
    let notIndexed = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 0,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 1,
        activeJob: nil
    )
    #expect(LibrarySummaryText.coverageText(notIndexed) == "Not indexed yet")

    let indexing = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 0,
        indexingFolderCount: 1,
        staleFolderCount: 0,
        notIndexedFolderCount: 0,
        activeJob: nil
    )
    #expect(LibrarySummaryText.coverageText(indexing).contains("Partial coverage"))
    #expect(LibrarySummaryText.coverageText(indexing).contains("indexing in progress"))

    let partialWithIndexing = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 5,
        indexingFolderCount: 1,
        staleFolderCount: 0,
        notIndexedFolderCount: 0,
        activeJob: nil
    )
    #expect(LibrarySummaryText.coverageText(partialWithIndexing).contains("Partial coverage"))
    #expect(LibrarySummaryText.coverageText(partialWithIndexing).contains("5 of 6"))

    let partialNotIndexed = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 5,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 1,
        activeJob: nil
    )
    #expect(LibrarySummaryText.coverageText(partialNotIndexed).contains("Partial coverage"))

    let staleOnly = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 0,
        indexingFolderCount: 0,
        staleFolderCount: 1,
        notIndexedFolderCount: 0,
        activeJob: nil
    )
    #expect(LibrarySummaryText.coverageText(staleOnly) == "Partial coverage: 0 of 1 folders indexed")

    for (status, expectedSuffix) in [
        (IndexJobStatus.queued, "indexing queued"),
        (.running, "indexing in progress"),
        (.interrupted, "indexing interrupted"),
    ] {
        let job = IndexJob(id: 1, rootID: 1, scope: .everything, status: status)
        let coverageWithJob = try IndexCoverage(
            rootID: 1,
            indexedFolderCount: 0,
            indexingFolderCount: 0,
            staleFolderCount: 0,
            notIndexedFolderCount: 1,
            activeJob: job
        )
        #expect(LibrarySummaryText.coverageText(coverageWithJob).hasSuffix(expectedSuffix))
    }

    let complete = try IndexCoverage(
        rootID: 1,
        indexedFolderCount: 2,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: 0,
        activeJob: nil
    )
    #expect(LibrarySummaryText.coverageText(complete) == "2 of 2 folders indexed")

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let available = VolumeStatus(volumeID: 1, identity: identity, availability: .available)
    let unavailable = VolumeStatus(volumeID: 1, identity: identity, availability: .unavailable)
    #expect(LibrarySummaryText.volumeText(available) == "Volume available")
    #expect(LibrarySummaryText.volumeText(unavailable).contains("Mount it in Finder"))
    #expect(LibrarySummaryText.volumeText(unavailable).contains("Check Volume Again"))
    #expect(AppModel.RootFolderActionError.folderLocation(.unsupportedVolume).userMessage.contains("SMB"))
    #expect(AppModel.RootFolderActionError.failed.userMessage.contains("permissions"))
    #expect(AppModel.RootFolderActionError.rootAlreadyExists.userMessage.contains("shown below"))

    #expect(LibrarySummaryText.coverageDetails(partialWithIndexing).contains("Indexed 5"))
    #expect(LibrarySummaryText.coverageDetails(partialWithIndexing).contains("Remaining 1"))
    #expect(LibrarySummaryText.jobStatusText(
        IndexJob(id: 1, rootID: 1, scope: .everything, status: .queued)
    ).contains("queued"))
    #expect(LibrarySummaryText.jobStatusText(
        IndexJob(id: 1, rootID: 1, scope: .everything, status: .running)
    ).contains("running"))
    #expect(LibrarySummaryText.jobStatusText(
        IndexJob(id: 1, rootID: 1, scope: .everything, status: .interrupted)
    ).contains("paused"))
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
@Test func appModelIndexesEverythingInBackgroundAndShowsFullCoverage() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "other.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    guard case .ready(let before) = model.libraryState else {
        Issue.record("expected a root without coverage yet")
        return
    }
    #expect(before.coverage?.notIndexedFolderCount == 1)
    #expect(before.coverage?.activeJob == nil)

    await model.indexEverything()
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let after) = model.libraryState else {
        Issue.record("expected a loaded snapshot after indexing")
        return
    }
    #expect(after.coverage?.indexedFolderCount == 2)
    #expect(after.coverage?.notIndexedFolderCount == 0)
    #expect(after.coverage?.activeJob == nil)
    #expect(after.coverage?.isComplete == true)
    #expect(try environment.catalogStore.folders().allSatisfy { $0.indexState == .indexed })
    #expect(!fileSystem.listedPaths.isEmpty)
    #expect(!fileSystem.listedOnMainThread)
}

@MainActor
@Test func appModelChoosesFoldersToIndexFirstWithoutWalkingTheRoot() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let folderURL = URL(fileURLWithPath: "/Volumes/Test/Library/Photos", isDirectory: true)
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            folderURL.path: .success(FolderLocation(
                volumeIdentity: identity,
                relativePath: try RelativePath("Library/Photos")
            )),
        ])
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [[folderURL]])
    let model = AppModel(
        openEnvironment: { environment },
        folderPicker: picker,
        pollInterval: .milliseconds(5)
    )
    picker.inspectBusy = { model.isChoosingIndexFolders }
    await model.start()

    await model.chooseFoldersToIndex()
    #expect(picker.multipleCallCount == 1)
    #expect(picker.sawBusyDuringPicker)
    #expect(!model.isChoosingIndexFolders)
    #expect(model.indexingError == nil)
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected snapshot after scoped indexing")
        return
    }
    #expect(snapshot.coverage?.indexedFolderCount == 1)
    #expect(snapshot.coverage?.notIndexedFolderCount == 1)
    #expect(snapshot.coverage?.isPartial == true)
    let folders = try environment.catalogStore.folders()
    #expect(folders.first { $0.path.displayPath == "Library" }?.indexState == .notIndexed)
    #expect(folders.first { $0.path.displayPath == "Library/Photos" }?.indexState == .indexed)
    #expect(fileSystem.listedPaths == ["/Volumes/Test/Library/Photos"])
}

@MainActor
@Test func appModelIndexesOnlyRemainingFoldersAndKeepsIndexedFolders() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
            FileEntry(name: "extra.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    let firstReport = try #require(try await environment.indexer.runNextJob())
    #expect(firstReport.processedFolderCount == 1)
    fileSystem.resetCalls()

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.indexRemaining()
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected snapshot after indexing remaining")
        return
    }
    #expect(snapshot.coverage?.indexedFolderCount == 2)
    #expect(snapshot.coverage?.activeJob == nil)
    #expect(fileSystem.listedPaths == ["/Volumes/Test/Library"])
    let folders = try environment.catalogStore.folders()
    #expect(folders.first { $0.path.displayPath == "Library/Photos" }?.indexState == .indexed)
    #expect(folders.first { $0.path.displayPath == "Library" }?.indexState == .indexed)
}

@MainActor
@Test func appModelPausesIndexingAndResumesInterruptedJob() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let decoder = DelayedDecoder(delay: .seconds(10))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: decoder
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    let indexingTask = Task { await model.indexEverything() }
    await waitUntil { model.isIndexing && !fileSystem.listedPaths.isEmpty }
    #expect(model.isIndexing)
    model.cancelIndexing()
    await indexingTask.value
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(paused.coverage?.staleFolderCount == 1)
    #expect(paused.coverage?.indexedFolderCount == 0)

    decoder.setDelay(nil)
    await model.resumeIndexing()
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    guard case .ready(let resumed) = model.libraryState else {
        Issue.record("expected resumed snapshot")
        return
    }
    #expect(resumed.coverage?.activeJob == nil)
    #expect(resumed.coverage?.indexedFolderCount == 1)
    #expect(resumed.coverage?.staleFolderCount == 0)
}

@MainActor
@Test func appModelReportsUnavailableVolumeAndInvalidFolderSelections() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let unmounted = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("unmounted/catalog.sqlite"),
        mountResolver: FakeMountResolver(path: nil)
    )
    try addLibraryRoot(to: unmounted)
    let unmountedModel = AppModel(openEnvironment: { unmounted }, pollInterval: .milliseconds(5))
    await unmountedModel.start()
    await unmountedModel.indexEverything()
    #expect(unmountedModel.indexingError == .volumeUnavailable)
    #expect(unmountedModel.indexingError?.userMessage.contains("Mount it in Finder") == true)
    guard case .ready(let queued) = unmountedModel.libraryState else {
        Issue.record("expected queued job snapshot after unavailable volume")
        return
    }
    #expect(queued.coverage?.activeJob?.status == .queued)

    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let outsideURL = URL(fileURLWithPath: "/Volumes/Test/Elsewhere", isDirectory: true)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("outside/catalog.sqlite"),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            outsideURL.path: .success(FolderLocation(
                volumeIdentity: identity,
                relativePath: try RelativePath("Elsewhere")
            )),
        ])
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [[outsideURL]])
    let model = AppModel(openEnvironment: { environment }, folderPicker: picker)
    await model.start()
    await model.chooseFoldersToIndex()
    #expect(model.indexingError == .notUnderRoot)
    #expect(try environment.catalogStore.activeIndexJob() == nil)

    let cancelPicker = FakeFolderPicker(multiple: [[]])
    let cancelled = AppModel(openEnvironment: { environment }, folderPicker: cancelPicker)
    await cancelled.start()
    await cancelled.chooseFoldersToIndex()
    #expect(cancelled.indexingError == nil)
    #expect(try environment.catalogStore.activeIndexJob() == nil)

    let unmountedURL = URL(fileURLWithPath: "/Volumes/Other/Library", isDirectory: true)
    let locationFailureEnvironment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("location-failure/catalog.sqlite"),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: [
            unmountedURL.path: .failure(.volumeNotMounted),
        ])
    )
    try addLibraryRoot(to: locationFailureEnvironment)
    let locationPicker = FakeFolderPicker(multiple: [[unmountedURL]])
    let locationModel = AppModel(
        openEnvironment: { locationFailureEnvironment },
        folderPicker: locationPicker
    )
    await locationModel.start()
    await locationModel.chooseFoldersToIndex()
    #expect(locationModel.indexingError == .folderLocation(.volumeNotMounted))
    #expect(locationModel.indexingError?.userMessage.contains("Mount it in Finder") == true)
}

private final class MutableMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var path: String?

    init(_ path: String?) {
        self.path = path
    }

    func setPath(_ path: String?) {
        lock.lock()
        self.path = path
        lock.unlock()
    }

    func mountPath(for volume: Volume) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return path
    }
}

@MainActor
@Test func appModelRefreshesVolumeAvailabilityAfterRemount() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let resolver = MutableMountResolver(nil)
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        mountResolver: resolver
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    guard case .ready(let offline) = model.libraryState else {
        Issue.record("expected offline snapshot")
        return
    }
    #expect(offline.volumeStatus?.availability == .unavailable)

    await model.indexEverything()
    #expect(model.indexingError == .volumeUnavailable)
    resolver.setPath("/Volumes/Test")
    await model.refreshLibrary()
    guard case .ready(let online) = model.libraryState else {
        Issue.record("expected online snapshot")
        return
    }
    #expect(online.volumeStatus?.availability == .available)
    #expect(model.indexingError == nil)
    #expect(online.coverage?.activeJob?.status == .queued)
    await model.resumeIndexing()
    #expect(model.indexingError == nil)
    guard case .ready(let resumed) = model.libraryState else {
        Issue.record("expected resumed snapshot")
        return
    }
    #expect(resumed.coverage?.activeJob == nil)
}

@MainActor
@Test func appModelIndexesOneKnownFolderWithoutTouchingOthers() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let photos = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    fileSystem.resetCalls()

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.indexFolder(photos.id)
    #expect(model.indexingError == nil)
    #expect(fileSystem.listedPaths == ["/Volumes/Test/Library/Photos"])
    guard case .ready(let snapshot) = model.libraryState else {
        Issue.record("expected snapshot after reindexing one folder")
        return
    }
    #expect(snapshot.coverage?.indexedFolderCount == 1)
    #expect(snapshot.coverage?.notIndexedFolderCount == 1)
    #expect(snapshot.coverage?.activeJob == nil)
}

private final class SlowPathDecoder: ImageDecoder, @unchecked Sendable {
    private let marker: String
    private let delay: Duration

    init(marker: String, delay: Duration = .seconds(10)) {
        self.marker = marker
        self.delay = delay
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        if path.contains(marker) {
            try await Task.sleep(for: delay)
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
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

@MainActor
@Test func appModelShowsDiscoveredFoldersAndLoadsSelectedFolderItems() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let photos = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    let root = try #require(try environment.catalogStore.rootFolder())

    let model = AppModel(openEnvironment: { environment })
    await model.start()
    #expect(model.folderRows.map(\.folder.path.displayPath) == ["Library", "Library/Photos"])
    #expect(model.folderRows.map(\.depth) == [0, 1])
    #expect(model.selectedFolderID == root.id)
    #expect(model.folderContents?.folder.indexState == .notIndexed)

    await model.selectFolder(photos.id)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder.id == photos.id)
    #expect(model.folderContents?.folder.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])
    #expect(model.browserError == nil)

    await model.refreshLibrary()
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder.id == photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    await model.selectFolder(999)
    #expect(model.browserError == .folderNotFound)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder.id == photos.id)

    await model.refreshLibrary()
    #expect(model.browserError == nil)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg"])
}

@MainActor
@Test func appModelShowsPartialResultsWhileIndexingAndStaleItemsAfterPause() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "root.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: SlowPathDecoder(marker: "Library/Photos")
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    let task = Task { await model.indexEverything() }
    await waitUntil {
        model.folderContents?.items.map(\.displayName) == ["root.jpg"]
            && model.folderRows.contains { $0.folder.path.displayPath == "Library/Photos" }
    }
    #expect(model.isIndexing)
    #expect(model.folderContents?.folder.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["root.jpg"])
    let partial = try environment.getIndexCoverage.execute()
    #expect(partial.isPartial)
    #expect(partial.indexedFolderCount == 1)
    #expect(partial.indexingFolderCount == 1)
    #expect(model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }?.folder.indexState == .indexing)

    model.cancelIndexing()
    await task.value
    #expect(!model.isIndexing)
    #expect(model.indexingError == nil)
    let childID = try #require(
        model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }?.folder.id
    )
    await model.selectFolder(childID)
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(model.folderContents?.folder.indexState == .stale)
    #expect(model.folderContents?.items.isEmpty == true)
    #expect(model.browserError == nil)
}

@MainActor
@Test func appModelShowsNotIndexedFolderAndIndexesItOnDemand() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos/2024": [
            FileEntry(name: "old.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "parent.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "2024", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos/2024")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folders = try environment.catalogStore.folders()
    let photos = try #require(folders.first { $0.path.displayPath == "Library/Photos" })
    #expect(photos.indexState == .notIndexed)

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.selectFolder(photos.id)
    #expect(model.folderContents?.folder.indexState == .notIndexed)
    #expect(model.folderContents?.items.isEmpty == true)

    await model.indexFolder(photos.id)
    #expect(model.indexingError == nil)
    #expect(model.selectedFolderID == photos.id)
    #expect(model.folderContents?.folder.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["parent.jpg"])
    let root = try #require(try environment.catalogStore.rootFolder())
    #expect(root.indexState == .notIndexed)
    #expect(try environment.getIndexCoverage.execute().isPartial)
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

@MainActor
@Test func appModelKeepsSelectionAndUpdatesCoverageWhenIndexingFinishes() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library": [
            FileEntry(name: "root.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000),
        ],
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: SlowPathDecoder(marker: "Library/Photos", delay: .milliseconds(300))
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    let indexingTask = Task { await model.indexEverything() }
    await waitUntil {
        model.folderRows.contains { $0.folder.path.displayPath == "Library/Photos" }
            && model.isIndexing
    }
    let childID = try #require(
        model.folderRows.first { $0.folder.path.displayPath == "Library/Photos" }?.folder.id
    )
    await model.selectFolder(childID)
    #expect(model.selectedFolderID == childID)

    await indexingTask.value
    #expect(model.selectedFolderID == childID)
    #expect(model.folderContents?.folder.id == childID)
    #expect(model.folderContents?.folder.indexState == .indexed)
    #expect(model.folderContents?.items.map(\.displayName) == ["slow.jpg"])
    guard case .ready(let finished) = model.libraryState else {
        Issue.record("expected complete snapshot after indexing")
        return
    }
    #expect(finished.coverage?.isComplete == true)
    #expect(finished.coverage?.activeJob == nil)
}

@MainActor
@Test func appModelKeepsCatalogedItemsVisibleWhenFolderBecomesStale() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let decoder = DelayedDecoder()
    let fileSystem = FakeFileSystem([
        "/Volumes/Test/Library/Photos": [
            FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        ],
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: decoder
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let photos = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )

    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    await model.selectFolder(photos.id)
    #expect(model.folderContents?.items.map(\.displayName) == ["photo.jpg"])

    decoder.setDelay(.seconds(10))
    fileSystem.resetCalls()
    let task = Task { await model.indexFolder(photos.id) }
    await waitUntil { fileSystem.listedPaths.contains("/Volumes/Test/Library/Photos") }
    model.cancelIndexing()
    await task.value

    await model.selectFolder(photos.id)
    #expect(model.folderContents?.folder.indexState == .stale)
    #expect(model.folderContents?.items.map(\.displayName) == ["photo.jpg"])
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(paused.coverage?.staleFolderCount == 1)
}

private final class BatchedSlowDecoder: ImageDecoder, @unchecked Sendable {
    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        if path.hasSuffix("slow.jpg") {
            try await Task.sleep(for: .seconds(10))
        } else {
            try await Task.sleep(for: .milliseconds(3))
        }
        return try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

@MainActor
@Test func appModelRefreshesItemsLiveWhileSelectedFolderStaysIndexing() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var entries: [FileEntry] = []
    entries += (0..<200).map { index in
        FileEntry(
            name: String(format: "a%03d.jpg", index),
            kind: .regularFile,
            fileSize: 100,
            modifiedAt: 1_000
        )
    }
    entries += (0..<200).map { index in
        FileEntry(
            name: String(format: "b%03d.jpg", index),
            kind: .regularFile,
            fileSize: 100,
            modifiedAt: 1_000
        )
    }
    entries.append(FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000))
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library": entries])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: BatchedSlowDecoder()
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()

    let task = Task { await model.indexEverything() }
    await waitUntil {
        model.folderContents?.folder.indexState == .indexing
            && model.folderContents?.items.count == 200
    }
    #expect(model.isIndexing)
    #expect(model.folderContents?.items.count == 200)
    let selectedID = try #require(model.selectedFolderID)
    await model.selectFolder(999)
    #expect(model.browserError == .folderNotFound)
    #expect(model.selectedFolderID == selectedID)
    await waitUntil {
        model.folderContents?.folder.indexState == .indexing
            && model.folderContents?.items.count == 400
    }
    #expect(model.isIndexing)
    #expect(model.folderContents?.folder.indexState == .indexing)
    #expect(model.folderContents?.folder.id == model.selectedFolderID)
    #expect(model.folderContents?.items.count == 400)
    #expect(model.browserError == .folderNotFound)
    guard case .ready(let during) = model.libraryState else {
        Issue.record("expected indexing snapshot")
        return
    }
    #expect(during.coverage?.indexedFolderCount == 0)
    #expect(during.coverage?.indexingFolderCount == 1)
    #expect(during.coverage?.activeJob?.status == .running)

    model.cancelIndexing()
    await task.value
    #expect(!model.isIndexing)
    guard case .ready(let paused) = model.libraryState else {
        Issue.record("expected paused snapshot")
        return
    }
    #expect(paused.coverage?.activeJob?.status == .interrupted)
    #expect(paused.coverage?.staleFolderCount == 1)
}

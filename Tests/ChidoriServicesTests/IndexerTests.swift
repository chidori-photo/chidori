import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private let testMountPath = "/Volumes/TestShare"
private let testRootPath = "Library"

private struct TestMountResolver: VolumeMountResolver {
    let paths: [String: String]

    func mountPath(for volume: Volume) -> String? {
        paths[volume.identity.canonicalKey]
    }
}

private final class SwitchableMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private var currentPath: String?

    init(path: String?) {
        currentPath = path
    }

    func setPath(_ path: String?) {
        lock.lock()
        currentPath = path
        lock.unlock()
    }

    func mountPath(for volume: Volume) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return currentPath
    }
}

private final class DisconnectingDecoder: ImageDecoder, @unchecked Sendable {
    private let resolver: SwitchableMountResolver

    init(resolver: SwitchableMountResolver) {
        self.resolver = resolver
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        resolver.setPath(nil)
        throw ImageDecodingError.unreadable
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        resolver.setPath(nil)
        throw ImageDecodingError.unreadable
    }
}

private struct FixedClock: CatalogClock {
    let value: Int64

    func nowMilliseconds() -> Int64 {
        value
    }
}

private final class TestFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: [FileEntry]] = [:]
    private var failures: [String: FileSystemError] = [:]
    private var listed: [String] = []
    private var beforeFailure: (@Sendable (String) -> Void)?

    func setBeforeFailure(_ action: (@Sendable (String) -> Void)?) {
        lock.lock()
        beforeFailure = action
        lock.unlock()
    }

    func set(_ path: String, _ entries: [FileEntry]) {
        lock.lock()
        self.entries[path] = entries
        lock.unlock()
    }

    func fail(_ path: String, _ error: FileSystemError) {
        lock.lock()
        failures[path] = error
        lock.unlock()
    }

    func clearFailure(_ path: String) {
        lock.lock()
        failures.removeValue(forKey: path)
        lock.unlock()
    }

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.lock()
        listed.append(path)
        let failure = failures[path]
        let result = entries[path] ?? []
        let hook = failure == nil ? nil : beforeFailure
        lock.unlock()
        if let failure {
            hook?(path)
            throw failure
        }
        return result.sorted { $0.name < $1.name }
    }

    var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return listed
    }
}

private final class TestDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var photoError: ImageDecodingError?
    private var videoError: ImageDecodingError?
    private var photoCancellationPath: String?
    private var photoPaths: [String] = []
    private var videoPaths: [String] = []

    func setPhotoError(_ error: ImageDecodingError?) {
        lock.lock()
        photoError = error
        lock.unlock()
    }

    func setVideoError(_ error: ImageDecodingError?) {
        lock.lock()
        videoError = error
        lock.unlock()
    }

    func setPhotoCancellationPath(_ path: String?) {
        lock.lock()
        photoCancellationPath = path
        lock.unlock()
    }

    private func beginPhoto(_ path: String) -> (ImageDecodingError?, String?) {
        lock.lock()
        defer { lock.unlock() }
        photoPaths.append(path)
        return (photoError, photoCancellationPath)
    }

    private func beginVideo(_ path: String) -> ImageDecodingError? {
        lock.lock()
        defer { lock.unlock() }
        videoPaths.append(path)
        return videoError
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        let (error, cancellationPath) = beginPhoto(path)
        if let cancellationPath, path.hasSuffix(cancellationPath) {
            throw CancellationError()
        }
        if let error {
            throw error
        }
        if path.hasSuffix("broken.jpg") {
            throw ImageDecodingError.invalidMetadata
        }
        return try PhotoMetadata(
            captureDate: 100,
            width: 100,
            height: 50,
            orientation: .up
        )
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        let error = beginVideo(path)
        if let error {
            throw error
        }
        if path.hasSuffix("broken.mkv") {
            throw ImageDecodingError.unreadable
        }
        return try VideoMetadata(
            captureDate: 222,
            width: 640,
            height: 480,
            durationMilliseconds: 3_000,
            codec: "h264"
        )
    }

    var photoCallPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return photoPaths
    }

    var videoCallPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return videoPaths
    }
}

private final class RecordingWriter: CatalogWriter, @unchecked Sendable {
    private let base: CatalogDatabase
    private let lock = NSLock()
    private var batches: [Int] = []
    private var interruptFailure = false

    init(base: CatalogDatabase) {
        self.base = base
    }

    var batchSizes: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return batches
    }

    func setInterruptFailure(_ value: Bool) {
        lock.lock()
        interruptFailure = value
        lock.unlock()
    }

    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        try base.addRootFolder(command)
    }

    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob {
        try base.applyIndexScopePlan(plan, scope: scope)
    }

    func registerSubtreeFoldersAndQueueScope(
        volumeID: Int64,
        rootID: Int64,
        newFolders: [NewFolderPath],
        selectedPaths: [RelativePath]
    ) throws -> SubtreeScopeResult {
        try base.registerSubtreeFoldersAndQueueScope(
            volumeID: volumeID,
            rootID: rootID,
            newFolders: newFolders,
            selectedPaths: selectedPaths
        )
    }

    func startNextIndexJob() throws -> IndexJob? {
        try base.startNextIndexJob()
    }

    func interruptActiveIndexJob() throws -> IndexJob? {
        lock.lock()
        let shouldFail = interruptFailure
        lock.unlock()
        if shouldFail {
            throw CatalogError.storageFailure
        }
        return try base.interruptActiveIndexJob()
    }

    func completeActiveIndexJob() throws -> IndexJob? {
        try base.completeActiveIndexJob()
    }

    func markFolderIndexed(folderID: Int64) throws -> Folder {
        try base.markFolderIndexed(folderID: folderID)
    }

    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) throws -> Folder {
        try base.upsertFolder(
            volumeID: volumeID,
            parentID: parentID,
            path: path,
            indexState: indexState
        )
    }

    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws {
        lock.lock()
        batches.append(drafts.count)
        lock.unlock()
        try base.upsertMediaItems(drafts)
    }

    func markMediaItemsMissing(ids: [Int64]) throws {
        try base.markMediaItemsMissing(ids: ids)
    }

    func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem {
        try base.adoptMissingMediaItem(item)
    }

    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem] {
        try base.applyRenameMoveAdoptions(
            markingMissingIDs: markingMissingIDs,
            adoptions: adoptions
        )
    }

    func markFolderStale(folderID: Int64) throws -> Folder {
        try base.markFolderStale(folderID: folderID)
    }
}

private final class CountingStore: CatalogStore, @unchecked Sendable {
    private let base: CatalogDatabase
    private let lock = NSLock()
    private var foldersCalls = 0

    init(base: CatalogDatabase) {
        self.base = base
    }

    var foldersCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return foldersCalls
    }

    func rootFolder() throws -> RootFolder? {
        try base.rootFolder()
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        try base.volume(matching: identity)
    }

    func volume(id: Int64) throws -> Volume? {
        try base.volume(id: id)
    }

    func folder(id: Int64) throws -> Folder? {
        try base.folder(id: id)
    }

    func folders() throws -> [Folder] {
        lock.lock()
        foldersCalls += 1
        lock.unlock()
        return try base.folders()
    }

    func folderIndexStateCounts() throws -> [IndexState: Int] {
        try base.folderIndexStateCounts()
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        try base.mediaItems(inFolder: folderID)
    }

    func activeIndexJob() throws -> IndexJob? {
        try base.activeIndexJob()
    }
}

private final class PausingDecoder: ImageDecoder, @unchecked Sendable {
    private let pauseOnCall: Int
    private let lock = NSLock()
    private var callCount = 0
    private var started = false
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var resumed = false
    private var resumeContinuation: CheckedContinuation<Void, Never>?

    init(pauseOnCall: Int) {
        self.pauseOnCall = pauseOnCall
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            let alreadyStarted = storeStarted(continuation)
            if alreadyStarted {
                continuation.resume()
            }
        }
    }

    private func storeStarted(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if started {
            return true
        }
        startedContinuation = continuation
        return false
    }

    private func beginCall() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        callCount += 1
        return callCount == pauseOnCall
    }

    private func signalStarted() {
        lock.lock()
        started = true
        let continuation = startedContinuation
        startedContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    private func waitForResume() async {
        await withCheckedContinuation { continuation in
            let alreadyResumed = storeResume(continuation)
            if alreadyResumed {
                continuation.resume()
            }
        }
    }

    private func storeResume(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if resumed {
            return true
        }
        resumeContinuation = continuation
        return false
    }

    func resume() {
        lock.lock()
        resumed = true
        let continuation = resumeContinuation
        resumeContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        let shouldPause = beginCall()
        if shouldPause {
            signalStarted()
            await waitForResume()
        }
        return try PhotoMetadata(captureDate: 100, width: 100, height: 50, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        try VideoMetadata(
            captureDate: 222,
            width: 640,
            height: 480,
            durationMilliseconds: 3_000,
            codec: "h264"
        )
    }
}

private struct TestCatalog {
    let database: CatalogDatabase
    let root: RootFolder
    let writer: RecordingWriter
    let identity: VolumeIdentity
}

private func makeCatalog() throws -> TestCatalog {
    let database = try CatalogDatabase(path: ":memory:")
    let identity = try #require(VolumeIdentity(networkServer: "test-nas.local", share: "TestShare"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath(testRootPath)
        )
    )
    return TestCatalog(
        database: database,
        root: root,
        writer: RecordingWriter(base: database),
        identity: identity
    )
}

private func queueEverything(_ catalog: TestCatalog) throws -> IndexJob {
    let scope = IndexScope.everything
    let plan = try scope.plan(rootID: catalog.root.id, folders: try catalog.database.folders())
    return try catalog.database.applyIndexScopePlan(plan, scope: scope)
}

private func queueFolders(_ catalog: TestCatalog, _ folderIDs: [Int64]) throws -> IndexJob {
    let scope = try IndexScope.folders(folderIDs)
    let plan = try scope.plan(rootID: catalog.root.id, folders: try catalog.database.folders())
    return try catalog.database.applyIndexScopePlan(plan, scope: scope)
}

private func makeIndexer(
    catalog: TestCatalog,
    fileSystem: TestFileSystem,
    decoder: any ImageDecoder,
    mountResolver: (any VolumeMountResolver)? = nil,
    mountPath: String? = nil,
    batchSize: Int = 200,
    metadataConcurrency: Int = 1
) -> CatalogIndexer {
    let resolvedMountResolver: any VolumeMountResolver = mountResolver ?? TestMountResolver(
        paths: [catalog.identity.canonicalKey: mountPath ?? testMountPath]
    )
    return CatalogIndexer(
        store: catalog.database,
        writer: catalog.writer,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: resolvedMountResolver,
        contentHasher: NoopContentHasher(),
        clock: FixedClock(value: 5_000),
        randomSeed: 7,
        batchSize: batchSize,
        metadataConcurrency: metadataConcurrency
    )
}

private struct NoopContentHasher: ContentHasher {
    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        throw ContentHashingError.notFound
    }
}

private func jobStatus(_ database: CatalogDatabase, id: Int64) throws -> String? {
    try database.read { db in
        try String.fetchOne(db, sql: "SELECT status FROM index_jobs WHERE id = ?", arguments: [id])
    }
}

private func absolute(_ relative: String) -> String {
    testMountPath + "/" + relative
}

private func file(_ name: String, size: Int64 = 100, modified: Int64 = 1_000) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
}

private func directory(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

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

private final class ConcurrencyProbeDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private let delayForIndex: @Sendable (Int) -> Duration
    private var active = 0
    private var peak = 0

    init(delayForIndex: @escaping @Sendable (Int) -> Duration) {
        self.delayForIndex = delayForIndex
    }

    private func enter() -> Int {
        lock.lock()
        defer { lock.unlock() }
        active += 1
        peak = max(peak, active)
        return active
    }

    private func leave() {
        lock.lock()
        active -= 1
        lock.unlock()
    }

    private func index(of path: String) -> Int {
        Int((path as NSString).deletingPathExtension.suffix(2)) ?? 0
    }

    var maxActive: Int {
        lock.lock()
        defer { lock.unlock() }
        return peak
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        _ = enter()
        defer { leave() }
        let index = index(of: path)
        try await Task.sleep(for: delayForIndex(index))
        return try PhotoMetadata(
            captureDate: Int64(index),
            width: 100 + index,
            height: 50,
            orientation: .up
        )
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

private final class CancellationIgnoringDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var started = 0

    var startedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return started
    }

    private func markStarted() {
        lock.lock()
        started += 1
        lock.unlock()
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        markStarted()
        // Intentionally swallow cancellation to model a synchronous ImageIO
        // read that is already in flight when the job is paused.
        try? await Task.sleep(for: .seconds(10))
        return try PhotoMetadata(captureDate: 100, width: 100, height: 50, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

private struct FailingPathDecoder: ImageDecoder {
    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        if path.hasSuffix("zfail.jpg") {
            throw ImageDecodingError.toolUnavailable
        }
        return try PhotoMetadata(captureDate: 100, width: 100, height: 50, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        throw ImageDecodingError.unreadable
    }
}

@Test func metadataDecodingUsesBoundedConcurrencyAndPreservesItemOrder() async throws {
    let fileNames = (0..<12).map { String(format: "photo%02d.jpg", $0) }

    func run(concurrency: Int) async throws -> (items: [MediaItem], batches: [Int], peak: Int) {
        let catalog = try makeCatalog()
        let fileSystem = TestFileSystem()
        fileSystem.set(absolute("Library"), fileNames.map { file($0) })
        _ = try queueEverything(catalog)
        // Later entries finish first so completion order differs from entry order.
        let decoder = ConcurrencyProbeDecoder { index in
            .milliseconds((11 - index) * 5)
        }
        let indexer = makeIndexer(
            catalog: catalog,
            fileSystem: fileSystem,
            decoder: decoder,
            batchSize: 5,
            metadataConcurrency: concurrency
        )
        let report = try #require(try await indexer.runNextJob())
        #expect(report.processedFolderCount == 1)
        #expect(report.indexedMediaCount == 12)
        let items = try catalog.database.mediaItems(inFolder: catalog.root.id)
        return (items, catalog.writer.batchSizes, decoder.maxActive)
    }

    let serial = try await run(concurrency: 1)
    let parallel = try await run(concurrency: 4)
    #expect(parallel.peak >= 2)
    #expect(parallel.peak <= 4)
    #expect(serial.items.map(\.displayName) == fileNames.sorted())
    #expect(parallel.items == serial.items)
    #expect(parallel.batches == serial.batches)
    #expect(serial.batches == [5, 5, 2])
}

@Test func concurrentCancellationBeforeMarkIndexedLeavesFolderStale() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    fileSystem.set(absolute("Library"), (0..<5).map { file("photo\($0).jpg") })
    _ = try queueEverything(catalog)
    let decoder = CancellationIgnoringDecoder()
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        metadataConcurrency: 8
    )

    let task = Task { try await indexer.runNextJob() }
    let deadline = ContinuousClock.now + .seconds(2)
    while decoder.startedCount < 5, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(decoder.startedCount == 5)
    task.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }

    let folder = try #require(try catalog.database.folder(id: catalog.root.id))
    #expect(folder.indexState == .stale)
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).isEmpty)
    #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
}

@Test func concurrentChunkFailureFlushesFullBatchesBeforeFailingEntry() async throws {
    let catalog = try makeCatalog()
    let fileSystem = TestFileSystem()
    let names = (0..<25).map { String(format: "photo%02d.jpg", $0) } + ["zfail.jpg"]
    fileSystem.set(absolute("Library"), names.map { file($0) })
    _ = try queueEverything(catalog)
    let indexer = makeIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: FailingPathDecoder(),
        batchSize: 25,
        metadataConcurrency: 8
    )

    await #expect(throws: IndexingError.imageDecoderUnavailable) {
        _ = try await indexer.runNextJob()
    }
    #expect(try catalog.database.mediaItems(inFolder: catalog.root.id).map(\.displayName) == Array(names.dropLast()))
    #expect(catalog.writer.batchSizes == [25])
    #expect(try catalog.database.folder(id: catalog.root.id)?.indexState == .stale)
    #expect(try catalog.database.activeIndexJob()?.status == .interrupted)
}

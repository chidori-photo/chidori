import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private let rescanMount = "/Volumes/TestShare"

private struct RescanMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

private struct RescanClock: CatalogClock {
    let value: Int64

    func nowMilliseconds() -> Int64 {
        value
    }
}

private final class RescanFileSystem: FileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: [FileEntry]] = [:]
    private var failures: [String: FileSystemError] = [:]
    private var listed: [String] = []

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

    func listDirectory(atPath path: String) throws -> [FileEntry] {
        lock.lock()
        listed.append(path)
        let failure = failures[path]
        let result = entries[path] ?? []
        lock.unlock()
        if let failure {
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

private final class RescanDecoder: ImageDecoder, @unchecked Sendable {
    private let lock = NSLock()
    private var photoPaths: [String] = []
    private var videoPaths: [String] = []
    private var photoError: ImageDecodingError?

    func setPhotoError(_ error: ImageDecodingError?) {
        lock.lock()
        photoError = error
        lock.unlock()
    }

    private func beginPhoto(_ path: String) -> ImageDecodingError? {
        lock.lock()
        defer { lock.unlock() }
        photoPaths.append(path)
        return photoError
    }

    private func beginVideo(_ path: String) {
        lock.lock()
        videoPaths.append(path)
        lock.unlock()
    }

    func photoMetadata(atPath path: String) async throws -> PhotoMetadata {
        if let failure = beginPhoto(path) {
            throw failure
        }
        return try PhotoMetadata(captureDate: 100, width: 200, height: 100, orientation: .up)
    }

    func videoMetadata(atPath path: String) async throws -> VideoMetadata {
        beginVideo(path)
        return try VideoMetadata(
            captureDate: 200,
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

private final class RescanHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private let outcomes: [String: Result<ContentFingerprint, ContentHashingError>]
    private var calls: [String] = []

    init(outcomes: [String: Result<ContentFingerprint, ContentHashingError>] = [:]) {
        self.outcomes = outcomes
    }

    private func beginCall(_ path: String) -> Result<ContentFingerprint, ContentHashingError>? {
        lock.lock()
        defer { lock.unlock() }
        calls.append(path)
        return outcomes[path]
    }

    func quickFingerprint(atPath path: String) async throws -> ContentFingerprint {
        if let outcome = beginCall(path) {
            return try outcome.get()
        }
        throw ContentHashingError.notFound
    }

    var calledPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

private struct RescanCatalog {
    let database: CatalogDatabase
    let root: RootFolder
    let folder: Folder
    let identity: VolumeIdentity
}

private func makeRescanCatalog() throws -> RescanCatalog {
    let database = try CatalogDatabase(path: ":memory:")
    let identity = try #require(VolumeIdentity(networkServer: "test-nas.local", share: "TestShare"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
    let folder = try database.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/2024"),
        indexState: .indexing
    )
    let indexed = try database.markFolderIndexed(folderID: folder.id)
    return RescanCatalog(database: database, root: root, folder: indexed, identity: identity)
}

private func rescanAbsolute(_ relative: String) -> String {
    rescanMount + "/" + relative
}

private func regularEntry(
    _ name: String,
    size: Int64 = 100,
    modified: Int64 = 1_000
) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
}

private func makeRescanDraft(
    catalog: RescanCatalog,
    path: String,
    width: Int = 100,
    fileSize: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    dateAdded: Int64 = 5_000,
    randomKey: Int64,
    contentFingerprint: ContentFingerprint? = nil
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: catalog.root.volumeID,
        folderID: catalog.folder.id,
        kind: .photo,
        path: try RelativePath(path),
        randomKey: try #require(RandomKey(randomKey)),
        metadata: .photo(try PhotoMetadata(width: width, height: 50)),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: dateAdded,
        contentFingerprint: contentFingerprint
    )
}

private func makeRescanIndexer(
    catalog: RescanCatalog,
    fileSystem: RescanFileSystem,
    decoder: RescanDecoder,
    hasher: RescanHasher = RescanHasher(),
    mountResolver: any VolumeMountResolver = RescanMountResolver(path: rescanMount),
    batchSize: Int = 2
) -> CatalogIndexer {
    CatalogIndexer(
        store: catalog.database,
        writer: catalog.database,
        fileSystem: fileSystem,
        decoder: decoder,
        mountResolver: mountResolver,
        contentHasher: hasher,
        clock: RescanClock(value: 5_000),
        randomSeed: 7,
        batchSize: batchSize,
        metadataConcurrency: 1
    )
}

private func fingerprint(_ hexChar: Character, size: Int64 = 100) throws -> ContentFingerprint {
    try ContentFingerprint(
        fileSize: size,
        sha256: String(repeating: String(hexChar), count: 64)
    )
}

@Test func folderOpenRescanUpdatesFilesFoldersAndMissingStateWithoutHashing() async throws {
    let catalog = try makeRescanCatalog()
    let oldFP = try fingerprint("a")
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/old.jpg", randomKey: 1),
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/changed.jpg",
            width: 100,
            randomKey: 2
        ),
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/gone.jpg",
            randomKey: 3,
            contentFingerprint: oldFP
        ),
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/restored.jpg",
            width: 50,
            fileSize: 50,
            modifiedAt: 500,
            randomKey: 4
        ),
    ])
    let seeded = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    let byPath = Dictionary(uniqueKeysWithValues: seeded.map { ($0.path.displayPath, $0) })
    let restoredBefore = try #require(byPath["Library/2024/restored.jpg"])
    try catalog.database.markMediaItemsMissing(ids: [restoredBefore.id])
    let existingChild = try catalog.database.upsertFolder(
        volumeID: catalog.root.volumeID,
        parentID: catalog.folder.id,
        path: try RelativePath("Library/2024/ExistingChild"),
        indexState: .indexed
    )

    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("old.jpg", size: 100, modified: 1_000),
        regularEntry("changed.jpg", size: 150, modified: 1_500),
        regularEntry("restored.jpg", size: 150, modified: 1_500),
        regularEntry("new.jpg", size: 200, modified: 2_000),
        regularEntry("clip.mkv", size: 300, modified: 3_000),
        regularEntry("data.xyz", size: 10, modified: 1_000),
        regularEntry(".DS_Store"),
        regularEntry("._old.jpg"),
        FileEntry(name: "link.jpg", kind: .symlink),
        FileEntry(name: "ExistingChild", kind: .directory),
        FileEntry(name: "NewFolder", kind: .directory),
        regularEntry("bad/name.jpg"),
    ])
    let decoder = RescanDecoder()
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/new.jpg"): .success(oldFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: decoder,
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(report.folderID == catalog.folder.id)
    #expect(report.addedItemCount == 3)
    #expect(report.updatedItemCount == 2)
    #expect(report.newlyMissingItemCount == 1)
    #expect(report.adoptedRenameMoveCount == 0)
    #expect(hasher.calledPaths.isEmpty)

    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 7)
    let after = Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0) })
    let oldAfter = try #require(after["Library/2024/old.jpg"])
    #expect(oldAfter.id == byPath["Library/2024/old.jpg"]?.id)
    #expect(oldAfter.randomKey == byPath["Library/2024/old.jpg"]?.randomKey)
    #expect(oldAfter.dateAdded == 5_000)
    #expect(oldAfter.metadata == byPath["Library/2024/old.jpg"]?.metadata)
    #expect(!oldAfter.isMissing)
    #expect(!decoder.photoCallPaths.contains(where: { $0.hasSuffix("/old.jpg") }))

    let changedAfter = try #require(after["Library/2024/changed.jpg"])
    #expect(changedAfter.id == byPath["Library/2024/changed.jpg"]?.id)
    #expect(changedAfter.randomKey == byPath["Library/2024/changed.jpg"]?.randomKey)
    #expect(changedAfter.fileSize == 150)
    #expect(changedAfter.modifiedAt == 1_500)
    #expect(changedAfter.metadata == .photo(try PhotoMetadata(
        captureDate: 100,
        width: 200,
        height: 100,
        orientation: .up
    )))

    let restoredAfter = try #require(after["Library/2024/restored.jpg"])
    #expect(restoredAfter.id == restoredBefore.id)
    #expect(restoredAfter.randomKey == restoredBefore.randomKey)
    #expect(restoredAfter.dateAdded == restoredBefore.dateAdded)
    #expect(!restoredAfter.isMissing)
    #expect(restoredAfter.fileSize == 150)
    #expect(restoredAfter.modifiedAt == 1_500)

    let goneAfter = try #require(after["Library/2024/gone.jpg"])
    #expect(goneAfter.id == byPath["Library/2024/gone.jpg"]?.id)
    #expect(goneAfter.randomKey == byPath["Library/2024/gone.jpg"]?.randomKey)
    #expect(goneAfter.dateAdded == byPath["Library/2024/gone.jpg"]?.dateAdded)
    #expect(goneAfter.isMissing)
    #expect(goneAfter.contentFingerprint == oldFP)

    let newAfter = try #require(after["Library/2024/new.jpg"])
    #expect(newAfter.kind == .photo)
    #expect(newAfter.fileSize == 200)
    #expect(newAfter.modifiedAt == 2_000)
    #expect(newAfter.dateAdded == 5_000)
    #expect(!newAfter.isMissing)
    #expect(newAfter.isProvisional)
    #expect(newAfter.contentFingerprint == nil)
    let clipAfter = try #require(after["Library/2024/clip.mkv"])
    #expect(clipAfter.kind == .video)
    #expect(clipAfter.metadata == .video(try VideoMetadata(
        captureDate: 200,
        width: 640,
        height: 480,
        durationMilliseconds: 3_000,
        codec: "h264"
    )))
    let unsupportedAfter = try #require(after["Library/2024/data.xyz"])
    #expect(unsupportedAfter.kind == .unsupported)
    #expect(unsupportedAfter.metadata == .unsupported)
    #expect(unsupportedAfter.isProvisional)
    #expect(!items.contains(where: { $0.path.lastComponent == ".DS_Store" }))
    #expect(!items.contains(where: { $0.path.lastComponent == "._old.jpg" }))
    #expect(!items.contains(where: { $0.path.lastComponent == "link.jpg" }))

    let newFolder = try #require(
        try catalog.database.folders().first(where: {
            $0.path.displayPath == "Library/2024/NewFolder"
        })
    )
    #expect(newFolder.parentID == catalog.folder.id)
    #expect(newFolder.indexState == .notIndexed)
    #expect(try catalog.database.folder(id: existingChild.id)?.indexState == .indexed)
    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)

    let decodedPhotoCount = decoder.photoCallPaths.count
    let secondReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(secondReport.addedItemCount == 0)
    #expect(secondReport.updatedItemCount == 0)
    #expect(secondReport.newlyMissingItemCount == 0)
    #expect(secondReport.adoptedRenameMoveCount == 0)
    #expect(decoder.photoCallPaths.count == decodedPhotoCount)
    #expect(hasher.calledPaths.isEmpty)
    let itemsAfterSecond = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(itemsAfterSecond.count == 7)
    #expect(Dictionary(uniqueKeysWithValues: itemsAfterSecond.map { ($0.path.displayPath, $0.id) })
        == Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0.id) }))
}

@Test func scheduledRescanBackfillsFingerprintsForPresentAndNewItems() async throws {
    let catalog = try makeRescanCatalog()
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/existing.jpg", randomKey: 1),
    ])
    let existingBefore = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let existingFP = try fingerprint("a")
    let newFP = try fingerprint("b", size: 200)
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("existing.jpg", size: 100, modified: 1_000),
        regularEntry("new.jpg", size: 200, modified: 2_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/existing.jpg"): .success(existingFP),
        rescanAbsolute("Library/2024/new.jpg"): .success(newFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(report.addedItemCount == 1)
    #expect(report.updatedItemCount == 0)
    #expect(report.newlyMissingItemCount == 0)
    #expect(report.adoptedRenameMoveCount == 0)
    #expect(hasher.calledPaths == [
        rescanAbsolute("Library/2024/existing.jpg"),
        rescanAbsolute("Library/2024/new.jpg"),
    ])

    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0) })
    let existingAfter = try #require(byPath["Library/2024/existing.jpg"])
    #expect(existingAfter.id == existingBefore.id)
    #expect(existingAfter.randomKey == existingBefore.randomKey)
    #expect(existingAfter.dateAdded == existingBefore.dateAdded)
    #expect(existingAfter.contentFingerprint == existingFP)
    let newAfter = try #require(byPath["Library/2024/new.jpg"])
    #expect(newAfter.contentFingerprint == newFP)
    #expect(newAfter.fileSize == 200)
}

@Test func scheduledRescanAdoptsUnambiguousRenameAndHashesOtherNewPaths() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("c", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let otherFP = try fingerprint("d", size: 999)
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
        regularEntry("other.jpg", size: 999, modified: 2_500),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
        rescanAbsolute("Library/2024/other.jpg"): .success(otherFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(report.adoptedRenameMoveCount == 1)
    #expect(report.addedItemCount == 1)
    #expect(report.updatedItemCount == 0)
    #expect(report.newlyMissingItemCount == 0)

    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 2)
    let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0) })
    #expect(byPath["Library/2024/old.jpg"] == nil)
    let adopted = try #require(byPath["Library/2024/renamed.jpg"])
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
    #expect(adopted.metadata == .photo(try PhotoMetadata(
        captureDate: 100,
        width: 200,
        height: 100,
        orientation: .up
    )))
    let other = try #require(byPath["Library/2024/other.jpg"])
    #expect(other.id != original.id)
    #expect(other.contentFingerprint == otherFP)
    #expect(hasher.calledPaths == [
        rescanAbsolute("Library/2024/other.jpg"),
        rescanAbsolute("Library/2024/renamed.jpg"),
    ])
}

@Test func folderOpenRescanDefersRenameMatchingWithoutHashing() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("e", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(report.adoptedRenameMoveCount == 0)
    #expect(report.addedItemCount == 1)
    #expect(report.newlyMissingItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 2)
    let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.path.displayPath, $0) })
    let missing = try #require(byPath["Library/2024/old.jpg"])
    #expect(missing.id == original.id)
    #expect(missing.isMissing)
    #expect(missing.contentFingerprint == cachedFP)
    let newItem = try #require(byPath["Library/2024/renamed.jpg"])
    #expect(newItem.id != original.id)
    #expect(!newItem.isMissing)
    #expect(newItem.isProvisional)
    #expect(newItem.contentFingerprint == nil)
}

@Test func scheduledRescanClearsProvisionalFlagWhenNoMissingMatchExists() async throws {
    let catalog = try makeRescanCatalog()
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("new.jpg", size: 200, modified: 2_000),
    ])
    let newFP = try fingerprint("6", size: 200)
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/new.jpg"): .success(newFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )
    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.addedItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    let created = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    #expect(created.isProvisional)
    #expect(created.contentFingerprint == nil)

    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.updatedItemCount == 0)
    #expect(scheduledReport.adoptedRenameMoveCount == 0)
    #expect(hasher.calledPaths == [rescanAbsolute("Library/2024/new.jpg")])
    let afterScheduled = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    #expect(afterScheduled.id == created.id)
    #expect(afterScheduled.randomKey == created.randomKey)
    #expect(afterScheduled.dateAdded == created.dateAdded)
    #expect(!afterScheduled.isProvisional)
    #expect(afterScheduled.contentFingerprint == newFP)
}

@Test func scheduledRescanLeavesAmbiguousDuplicatesMissingAndAddsNewItems() async throws {
    let catalog = try makeRescanCatalog()
    let sharedFP = try fingerprint("f", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/oldA.jpg",
            randomKey: 1,
            contentFingerprint: sharedFP
        ),
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/oldB.jpg",
            randomKey: 2,
            contentFingerprint: sharedFP
        ),
    ])
    let originalItems = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    let originalIDs = Set(originalItems.map(\.id))
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("newA.jpg", size: 100, modified: 1_000),
        regularEntry("newB.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/newA.jpg"): .success(sharedFP),
        rescanAbsolute("Library/2024/newB.jpg"): .success(sharedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let report = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(report.adoptedRenameMoveCount == 0)
    #expect(report.addedItemCount == 2)
    #expect(report.newlyMissingItemCount == 2)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 4)
    let missing = items.filter(\.isMissing)
    #expect(missing.count == 2)
    #expect(Set(missing.map(\.id)) == originalIDs)
    #expect(missing.allSatisfy { $0.contentFingerprint == sharedFP })
    let added = items.filter { !$0.isMissing && !originalIDs.contains($0.id) }
    #expect(added.count == 2)
    #expect(Set(added.map(\.path.canonicalKey)) == Set([
        "library/2024/newa.jpg",
        "library/2024/newb.jpg",
    ]))
    #expect(added.allSatisfy { $0.contentFingerprint == sharedFP })
}

@Test func scheduledRescanAdoptsDeferredRenameAfterFolderOpenCreatedNewItem() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("7", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.adoptedRenameMoveCount == 0)
    #expect(openReport.addedItemCount == 1)
    #expect(openReport.newlyMissingItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    let afterOpen = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterOpen.count == 2)

    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.adoptedRenameMoveCount == 1)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.updatedItemCount == 0)
    #expect(scheduledReport.newlyMissingItemCount == 0)
    #expect(hasher.calledPaths == [rescanAbsolute("Library/2024/renamed.jpg")])
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func scheduledRescanRecoversWhenFirstHashFailsAndLaterAdoptsRename() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("8", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let failingIndexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: RescanHasher(outcomes: [
            rescanAbsolute("Library/2024/renamed.jpg"): .failure(.ioFailure(5)),
        ])
    )
    let firstReport = try await failingIndexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(firstReport.adoptedRenameMoveCount == 0)
    #expect(firstReport.addedItemCount == 1)
    #expect(firstReport.newlyMissingItemCount == 1)
    let afterFirst = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterFirst.count == 2)

    let succeedingHasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let succeedingIndexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: succeedingHasher
    )
    let secondReport = try await succeedingIndexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(secondReport.adoptedRenameMoveCount == 1)
    #expect(secondReport.addedItemCount == 0)
    #expect(secondReport.updatedItemCount == 0)
    #expect(secondReport.newlyMissingItemCount == 0)
    #expect(succeedingHasher.calledPaths == [rescanAbsolute("Library/2024/renamed.jpg")])
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func scheduledRescanAdoptsRenameAfterProvisionalWentMissingAndReappeared() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("5", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let folderPath = rescanAbsolute("Library/2024")
    let fileSystem = RescanFileSystem()
    fileSystem.set(folderPath, [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.addedItemCount == 1)
    #expect(openReport.newlyMissingItemCount == 1)
    #expect(try catalog.database.mediaItems(inFolder: catalog.folder.id).count == 2)

    fileSystem.set(folderPath, [])
    let missingProvisionalReport = try await indexer.rescanFolder(
        catalog.folder.id,
        policy: .folderOpen
    )
    #expect(missingProvisionalReport.addedItemCount == 0)
    #expect(missingProvisionalReport.newlyMissingItemCount == 1)
    let bothMissing = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(bothMissing.count == 2)
    #expect(bothMissing.allSatisfy { $0.isMissing })
    #expect(bothMissing.contains(where: { $0.isProvisional }))

    fileSystem.set(folderPath, [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.adoptedRenameMoveCount == 1)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.updatedItemCount == 0)
    #expect(scheduledReport.newlyMissingItemCount == 0)
    #expect(hasher.calledPaths == [rescanAbsolute("Library/2024/renamed.jpg")])
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(!adopted.isProvisional)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func reindexingStaleFolderPreservesProvisionalItemForLaterRenameAdoption() async throws {
    let catalog = try makeRescanCatalog()
    let cachedFP = try fingerprint("4", size: 100)
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(
            catalog: catalog,
            path: "Library/2024/old.jpg",
            randomKey: 1,
            contentFingerprint: cachedFP
        ),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    fileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("renamed.jpg", size: 100, modified: 1_000),
    ])
    let hasher = RescanHasher(outcomes: [
        rescanAbsolute("Library/2024/renamed.jpg"): .success(cachedFP),
    ])
    let indexer = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        hasher: hasher
    )

    let openReport = try await indexer.rescanFolder(catalog.folder.id, policy: .folderOpen)
    #expect(openReport.addedItemCount == 1)
    #expect(hasher.calledPaths.isEmpty)
    _ = try catalog.database.markFolderStale(folderID: catalog.folder.id)

    let scope = IndexScope.everything
    let plan = try scope.plan(rootID: catalog.root.id, folders: try catalog.database.folders())
    _ = try catalog.database.applyIndexScopePlan(plan, scope: scope)
    let jobReport = try #require(try await indexer.runNextJob())
    #expect(jobReport.indexedMediaCount == 1)
    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)

    let afterReindex = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(afterReindex.count == 2)
    let provisionalAfter = try #require(
        afterReindex.first(where: { $0.path.displayPath == "Library/2024/renamed.jpg" })
    )
    #expect(provisionalAfter.id != original.id)
    #expect(provisionalAfter.isProvisional)
    #expect(provisionalAfter.contentFingerprint == nil)
    #expect(try catalog.database.mediaItems(inFolder: catalog.folder.id)
        .first(where: { $0.path.displayPath == "Library/2024/old.jpg" })?.isMissing == true)
    #expect(hasher.calledPaths.isEmpty)

    let scheduledReport = try await indexer.rescanFolder(catalog.folder.id, policy: .scheduled)
    #expect(scheduledReport.adoptedRenameMoveCount == 1)
    #expect(scheduledReport.addedItemCount == 0)
    #expect(scheduledReport.newlyMissingItemCount == 0)
    let items = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(items.count == 1)
    let adopted = try #require(items.first)
    #expect(adopted.id == original.id)
    #expect(adopted.randomKey == original.randomKey)
    #expect(adopted.dateAdded == original.dateAdded)
    #expect(adopted.path.displayPath == "Library/2024/renamed.jpg")
    #expect(!adopted.isMissing)
    #expect(adopted.contentFingerprint == cachedFP)
}

@Test func rescanRequiresIndexedFolderAndMarksStaleOnFailures() async throws {
    let catalog = try makeRescanCatalog()
    let notIndexed = try catalog.database.upsertFolder(
        volumeID: catalog.root.volumeID,
        parentID: catalog.root.id,
        path: try RelativePath("Library/NotYet"),
        indexState: .notIndexed
    )
    try catalog.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalog, path: "Library/2024/kept.jpg", randomKey: 1),
    ])
    let original = try #require(
        try catalog.database.mediaItems(inFolder: catalog.folder.id).first
    )
    let fileSystem = RescanFileSystem()
    let mounted = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder()
    )
    await #expect(throws: CatalogError.indexStateConflict(
        folderID: notIndexed.id,
        expected: .indexed,
        actual: .notIndexed
    )) {
        _ = try await mounted.rescanFolder(notIndexed.id, policy: .folderOpen)
    }
    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .indexed)

    // Unmounted volume fails and marks the indexed folder stale, keeping items.
    let unmounted = makeRescanIndexer(
        catalog: catalog,
        fileSystem: fileSystem,
        decoder: RescanDecoder(),
        mountResolver: RescanMountResolver(path: nil)
    )
    await #expect(throws: IndexingError.volumeUnavailable) {
        _ = try await unmounted.rescanFolder(catalog.folder.id, policy: .scheduled)
    }
    #expect(try catalog.database.folder(id: catalog.folder.id)?.indexState == .stale)
    let kept = try catalog.database.mediaItems(inFolder: catalog.folder.id)
    #expect(kept.count == 1)
    #expect(kept[0].id == original.id)
    #expect(kept[0].randomKey == original.randomKey)
    #expect(kept[0].dateAdded == original.dateAdded)

    // Case-only path collision fails typed and leaves the folder stale.
    let catalogB = try makeRescanCatalog()
    try catalogB.database.upsertMediaItems([
        try makeRescanDraft(catalog: catalogB, path: "Library/2024/unrelated.jpg", randomKey: 1),
    ])
    let collisionFileSystem = RescanFileSystem()
    collisionFileSystem.set(rescanAbsolute("Library/2024"), [
        regularEntry("Photo.JPG", size: 100),
        regularEntry("photo.jpg", size: 100),
    ])
    let collisionIndexer = makeRescanIndexer(
        catalog: catalogB,
        fileSystem: collisionFileSystem,
        decoder: RescanDecoder()
    )
    await #expect(throws: CatalogError.pathCollision(
        volumeID: catalogB.root.volumeID,
        canonicalKey: "library/2024/photo.jpg"
    )) {
        _ = try await collisionIndexer.rescanFolder(catalogB.folder.id, policy: .folderOpen)
    }
    #expect(try catalogB.database.folder(id: catalogB.folder.id)?.indexState == .stale)
    #expect(try catalogB.database.mediaItems(inFolder: catalogB.folder.id).count == 1)
}

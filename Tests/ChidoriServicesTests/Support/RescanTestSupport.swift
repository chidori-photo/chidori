import Foundation
import GRDB
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

let rescanMount = "/Volumes/TestShare"

final class RescanHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private let outcomes: [String: Result<ContentFingerprint, ContentHashingError>]
    private var calls: [String] = []
    private var fileSystem: (any FileSystem)?

    init(outcomes: [String: Result<ContentFingerprint, ContentHashingError>] = [:]) {
        self.outcomes = outcomes
    }

    /// Checks the file's size, time and kind against this file system, as a real hasher does.
    /// It looks at the file once, so it doesn't notice a file changing during the read.
    func setFileSystem(_ fileSystem: any FileSystem) {
        lock.withLock { self.fileSystem = fileSystem }
    }

    private func beginCall(_ path: String) -> Result<ContentFingerprint, ContentHashingError>? {
        lock.lock()
        defer { lock.unlock() }
        calls.append(path)
        return outcomes[path]
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let outcome = beginCall(path)
        if let fileSystem = lock.withLock({ fileSystem }) {
            let entry: FileEntry?
            do {
                entry = try fileSystem.entry(atPath: path)
            } catch let error as FileSystemError {
                throw ContentHashingError(fileSystem: error)
            } catch {
                throw ContentHashingError.unavailable
            }
            guard let entry else { throw ContentHashingError.notFound }
            guard entry.kind == .regularFile else { throw ContentHashingError.notRegularFile }
            guard entry.fileSize == size, let entryModified = entry.modifiedAt,
                  KnownFile.isSameTime(entryModified, modifiedAt) else {
                throw ContentHashingError.fileChanged
            }
        }
        if let outcome {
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

struct RescanCatalog {
    let database: CatalogDatabase
    let root: RootFolder
    let folder: Folder
    let identity: VolumeIdentity
}

func makeRescanCatalog() throws -> RescanCatalog {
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
        foundBy: .indexJob
    )
    let indexed = try database.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
    // A photo elsewhere, which the connection check can read. Without one,
    // nothing may be marked missing (decision 0016).
    let other = try database.seedFolder(parentID: root.id, path: "Library/Other", indexState: .indexed)
    try database.upsertMediaItems([
        MediaItemDraft(
            volumeID: root.volumeID,
            folderID: other.id,
            kind: .photo,
            path: try RelativePath("Library/Other/known.jpg"),
            metadata: .photo(try PhotoMetadata(width: 100, height: 50)),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 5_000
        ),
    ])
    return RescanCatalog(database: database, root: root, folder: indexed, identity: identity)
}

func rescanAbsolute(_ relative: String) -> String {
    rescanMount + "/" + relative
}

func regularEntry(
    _ name: String,
    size: Int64 = 100,
    modified: Int64 = 1_000
) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: modified)
}

func makeRescanDraft(
    catalog: RescanCatalog,
    path: String,
    width: Int = 100,
    fileSize: Int64 = 100,
    modifiedAt: Int64 = 1_000,
    dateAdded: Int64 = 5_000,
    contentFingerprint: ContentFingerprint? = nil
) throws -> MediaItemDraft {
    try MediaItemDraft(
        volumeID: catalog.root.volumeID,
        folderID: catalog.folder.id,
        kind: .photo,
        path: try RelativePath(path),
        metadata: .photo(try PhotoMetadata(width: width, height: 50)),
        fileSize: fileSize,
        modifiedAt: modifiedAt,
        dateAdded: dateAdded,
        contentFingerprint: contentFingerprint
    )
}

/// Reads other sizes than the catalog has from before, so that a photo read again shows.
func makeRescanDecoder() -> FakeDecoder {
    FakeDecoder(
        photo: { _ in try PhotoMetadata(captureDate: 100, width: 200, height: 100, orientation: .up) },
        video: { _, _ in
            try VideoMetadata(
                captureDate: 200, width: 640, height: 480, durationMilliseconds: 3_000, codec: "h264"
            )
        }
    )
}

func makeRescanIndexer(
    catalog: RescanCatalog,
    fileSystem: TestFileSystem,
    decoder: FakeDecoder,
    hasher: any ContentHasher = RescanHasher(),
    mountResolver: any VolumeMountResolver = FakeMountResolver(path: rescanMount),
    connection: (any VolumeConnection)? = nil,
    batchSize: Int = 2,
    reader: NASReader = NASReader()
) -> CatalogIndexer {
    if let rescanHasher = hasher as? RescanHasher {
        rescanHasher.setFileSystem(fileSystem)
    }
    return CatalogIndexer(
        store: catalog.database,
        writer: catalog.database,
        fileSystem: fileSystem,
        decoder: decoder,
        connection: connection ?? FakeVolumeConnection(mountResolver: mountResolver),
        contentHasher: hasher,
        clock: FakeClock(),
        randomSeed: 7,
        batchSize: batchSize,
        reader: reader,
        eventLog: nil
    )
}

extension CatalogIndexer {
    /// Runs one whole scheduled rescan of the library, which nothing interrupts, and then reads
    /// the photos that it left, as chidori does within minutes. Together they hash at most
    /// `hashingLimit` files, but each always gets its matching done.
    func rescanScheduledFolders(hashingLimit: Int = ScheduledRescan.defaultHashingLimit) async throws {
        var rescan = ScheduledRescan(hashingLimit: hashingLimit)
        try await rescanScheduledFolders(&rescan)
        try await fingerprintWhatIsLeft(after: rescan, hashingLimit: max(0, hashingLimit - rescan.hashAttempts))
    }

    /// Only reads the photos that have no fingerprint yet, as after an index job.
    func fingerprintWhatIsLeft(
        after previous: ScheduledRescan? = nil, hashingLimit: Int = ScheduledRescan.defaultHashingLimit
    ) async throws {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: previous, hashingLimit: hashingLimit)
        try await rescanScheduledFolders(&rescan)
    }
}

func fingerprint(_ hexChar: Character, size: Int64 = 100) throws -> ContentFingerprint {
    try ContentFingerprint(
        fileSize: size,
        sha256: String(repeating: String(hexChar), count: 64)
    )
}


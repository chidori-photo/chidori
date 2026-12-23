import Foundation
import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

let rescanMount = "/Volumes/TestShare"

struct RescanMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

struct RescanClock: CatalogClock {
    let value: Int64

    func nowMilliseconds() -> Int64 {
        value
    }
}

final class RescanFileSystem: FileSystem, @unchecked Sendable {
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

    /// Finds what the parent's listing shows, unless listing the path itself
    /// says that it is gone.
    func entryKind(atPath path: String) throws -> FileEntryKind? {
        try entry(atPath: path)?.kind
    }

    func entry(atPath path: String) throws -> FileEntry? {
        lock.withLock {
            switch failures[path] {
            case .notFound: return nil
            case .notDirectory:
                let name = String(path.split(separator: "/").last ?? "")
                return FileEntry(name: name, kind: .regularFile)
            default: break
            }
            let slash = path.lastIndex(of: "/") ?? path.startIndex
            let name = path[path.index(after: slash)...]
            return entries[String(path[..<slash])]?.first { $0.name == name }
        }
    }

    var listedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return listed
    }
}

final class RescanDecoder: ImageDecoder, @unchecked Sendable {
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

    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        if let failure = beginPhoto(path) {
            throw failure
        }
        return try PhotoMetadata(captureDate: 100, width: 200, height: 100, orientation: .up)
    }

    func videoMetadata(atPath path: String) throws -> VideoMetadata {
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

final class RescanHasher: ContentHasher, @unchecked Sendable {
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

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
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
        indexState: .indexing
    )
    let indexed = try database.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
    // A photo elsewhere, which the connection check can read. Without one,
    // nothing may be marked missing (decision 0016).
    let other = try database.upsertFolder(
        volumeID: root.volumeID,
        parentID: root.id,
        path: try RelativePath("Library/Other"),
        indexState: .indexed
    )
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

func makeRescanIndexer(
    catalog: RescanCatalog,
    fileSystem: RescanFileSystem,
    decoder: RescanDecoder,
    hasher: any ContentHasher = RescanHasher(),
    mountResolver: any VolumeMountResolver = RescanMountResolver(path: rescanMount),
    connection: (any VolumeConnection)? = nil,
    batchSize: Int = 2
) -> CatalogIndexer {
    CatalogIndexer(
        store: catalog.database,
        writer: catalog.database,
        fileSystem: fileSystem,
        decoder: decoder,
        connection: connection ?? FakeVolumeConnection(mountResolver: mountResolver),
        contentHasher: hasher,
        clock: RescanClock(value: 5_000),
        randomSeed: 7,
        batchSize: batchSize
    )
}

extension CatalogIndexer {
    /// Runs one whole scheduled rescan of the library, which nothing interrupts.
    /// Without a limit of its own, it has the app's.
    func rescanScheduledFolders(hashingLimit: Int? = nil) async throws {
        var rescan = hashingLimit.map { ScheduledRescan(hashingLimit: $0) } ?? ScheduledRescan()
        try await rescanScheduledFolders(&rescan)
    }
}

func fingerprint(_ hexChar: Character, size: Int64 = 100) throws -> ContentFingerprint {
    try ContentFingerprint(
        fileSize: size,
        sha256: String(repeating: String(hexChar), count: 64)
    )
}


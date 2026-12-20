import Foundation
import ChidoriDomain

/// Resolves a tracked volume to its current filesystem mount path, if mounted.
///
/// The catalog stores only the logical volume identity (decision 0013); the
/// mount point is session data resolved when an index job runs.
public protocol VolumeMountResolver: Sendable {
    /// Returns the mount path for `volume`, or nil when it is not mounted.
    func mountPath(for volume: Volume) -> String?
}

/// Wall-clock time injected into indexing for `dateAdded` timestamps.
public protocol CatalogClock: Sendable {
    /// Milliseconds since the Unix epoch.
    func nowMilliseconds() -> Int64
}

/// System wall clock backed by Foundation's `Date`, with overflow guards.
public struct SystemCatalogClock: CatalogClock {
    public init() {}

    public func nowMilliseconds() -> Int64 {
        let milliseconds = Date().timeIntervalSince1970 * 1000
        guard milliseconds.isFinite else {
            return 0
        }
        if let value = Int64(exactly: milliseconds.rounded()) {
            return value
        }
        return milliseconds > 0 ? Int64.max : Int64.min
    }
}

/// Typed failures from running a catalog index job.
public enum IndexingError: Error, Equatable, Sendable {
    /// The root volume is not mounted, so no folder state was changed.
    case volumeUnavailable
    /// Listing a folder failed; the job was interrupted for resumption.
    case fileSystemFailure(folderID: Int64, error: FileSystemError)
    /// A photo/video decoder needed by the job is unavailable.
    case imageDecoderUnavailable
}

/// Summary of one completed index job run.
public struct IndexingReport: Equatable, Sendable {
    public let jobID: Int64
    public let processedFolderCount: Int
    public let indexedMediaCount: Int

    public init(jobID: Int64, processedFolderCount: Int, indexedMediaCount: Int) {
        self.jobID = jobID
        self.processedFolderCount = processedFolderCount
        self.indexedMediaCount = indexedMediaCount
    }
}

// Stub entry point for CatalogIndexer; implementation follows failing tests.
public actor CatalogIndexer {
    private let store: any CatalogStore
    private let writer: any CatalogWriter
    private let fileSystem: any FileSystem
    private let decoder: any ImageDecoder
    private let mountResolver: any VolumeMountResolver
    private let clock: any CatalogClock
    private let randomSeed: UInt64
    private let batchSize: Int

    public init(
        store: any CatalogStore,
        writer: any CatalogWriter,
        fileSystem: any FileSystem,
        decoder: any ImageDecoder,
        mountResolver: any VolumeMountResolver,
        clock: any CatalogClock,
        randomSeed: UInt64,
        batchSize: Int = 200
    ) {
        self.store = store
        self.writer = writer
        self.fileSystem = fileSystem
        self.decoder = decoder
        self.mountResolver = mountResolver
        self.clock = clock
        self.randomSeed = randomSeed
        self.batchSize = batchSize
    }

    public func runNextJob() async throws -> IndexingReport? {
        nil
    }
}

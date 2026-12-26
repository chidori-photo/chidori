import Foundation
import ChidoriDomain

/// Resolves a tracked volume to its current filesystem mount path, if mounted.
///
/// The catalog stores only the logical volume identity (decision 0013); the
/// mount point is session data, looked up when it is needed. A lookup can block
/// on a stalled NAS.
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
    /// The root volume is not mounted when the job is about to start. A
    /// queued or interrupted job keeps its state; an orphaned running job is
    /// first interrupted to make it resumable.
    case volumeUnavailable
    /// Listing a folder failed although the volume is connected. A rescan
    /// throws this; an index job records a `FolderFailure` and continues.
    case fileSystemFailure(folderID: Int64, error: FileSystemError)
    /// The volume disconnected while a folder was read; the job was
    /// interrupted so indexed items are never treated as missing.
    case volumeDisconnected(folderID: Int64)
    /// Several folders in a row couldn't be read although the volume seemed to
    /// be connected. The job was interrupted; resuming it skips them.
    case tooManyFolderFailures
    /// ffprobe is missing, so videos can't be read. It stops an index job. A check for
    /// changes throws it only at its end, once everything else is done.
    case imageDecoderUnavailable
    /// The job's interruption could not be persisted; it may still be running.
    case interruptionFailed
    /// A failed rescan could not mark its folder stale; it may still look indexed.
    case staleUpdateFailed
}

extension FolderFailure {
    /// Names the errors that count against one folder. Returns nil for all
    /// others, such as a full disk, damaged catalog data or a missing decoder:
    /// those would fail every other folder too, so they must stop the job.
    init?(indexingError error: any Error) {
        switch error {
        case IndexingError.fileSystemFailure(_, .permissionDenied):
            self = .permissionDenied
        case IndexingError.fileSystemFailure(_, .timedOut):
            self = .timedOut
        case IndexingError.fileSystemFailure:
            self = .unreadable
        default:
            return nil
        }
    }
}

/// Summary of one completed index job run.
public struct IndexingReport: Equatable, Sendable {
    public let jobID: Int64
    public let processedFolderCount: Int
    /// Every stored file, including unsupported ones.
    public let indexedMediaCount: Int
    /// Only the photos and videos among them.
    public let photoAndVideoCount: Int
    /// Whether an earlier run did part of the job. The numbers leave that out.
    public let isResumed: Bool
    /// What the job was about. Nil if the catalog couldn't be read again after the job.
    public let indexed: IndexedFolders?

    public init(
        jobID: Int64,
        processedFolderCount: Int,
        indexedMediaCount: Int,
        photoAndVideoCount: Int = 0,
        isResumed: Bool = false,
        indexed: IndexedFolders? = nil
    ) {
        self.jobID = jobID
        self.processedFolderCount = processedFolderCount
        self.indexedMediaCount = indexedMediaCount
        self.photoAndVideoCount = photoAndVideoCount
        self.isResumed = isResumed
        self.indexed = indexed
    }
}

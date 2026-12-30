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

/// The time, for `dateAdded`, backups and the like, and for waiting until some of it has passed.
public protocol CatalogClock: Sendable {
    /// Milliseconds since the Unix epoch. This jumps when the user or macOS sets the clock.
    func nowMilliseconds() -> Int64
    /// For measuring how long something takes: only the difference between two of these means
    /// anything. It never jumps, and stands still while the Mac sleeps.
    func awakeTime() -> Duration
    /// Returns once `awakeTime` has gone on by this much. Throws `CancellationError` at once if its task is
    /// canceled.
    func wait(for duration: Duration) async throws
}

extension CatalogClock {
    /// The same moment as `nowMilliseconds`, for comparing with other dates.
    public var now: Date { Date(timeIntervalSince1970: Double(nowMilliseconds()) / 1_000) }
}

/// The system's clocks: Foundation's `Date`, with overflow guards, and the time since the Mac
/// started without the time it slept.
public struct SystemCatalogClock: CatalogClock {
    public init() {}

    /// The clock behind `SuspendingClock`. `ContinuousClock` goes on while the Mac sleeps.
    public func awakeTime() -> Duration { .seconds(ProcessInfo.processInfo.systemUptime) }

    public func wait(for duration: Duration) async throws {
        try await Task.sleep(for: duration, clock: .suspending)
    }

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
    /// be connected. The job was interrupted; resuming it reads the others first.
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
    /// What the job was about. Nil if the catalog couldn't be read again after the job.
    public let indexed: IndexedFolders?

    public init(
        jobID: Int64,
        processedFolderCount: Int,
        indexedMediaCount: Int,
        indexed: IndexedFolders? = nil
    ) {
        self.jobID = jobID
        self.processedFolderCount = processedFolderCount
        self.indexedMediaCount = indexedMediaCount
        self.indexed = indexed
    }
}

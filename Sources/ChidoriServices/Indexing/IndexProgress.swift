import Foundation

/// Holds the progress of the running job behind a lock, so that the app reads
/// it at once. As ordinary state of the indexer actor, it could only be read
/// while the actor is idle, and each update of the window would wait for that.
///
/// `@unchecked Sendable` promises the compiler that this class is safe to share
/// between threads; the lock keeps that promise.
final class IndexProgressStore: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: IndexProgress?

    var value: IndexProgress? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// When index jobs last failed to read each folder. In the same kind of box, for the same reason.
///
/// Only since chidori opened, because that is enough to tell a new failure from the one that the
/// user has read about: the catalog has the reason of the last failure, but not its time.
final class FolderFailureTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Int64: Int64] = [:]

    /// By folder ID, in milliseconds since the Unix epoch.
    var all: [Int64: Int64] { lock.withLock { times } }

    func note(folderID: Int64, at time: Int64) {
        lock.withLock { times[folderID] = time }
    }
}

/// How far the running index job has got since it was started or resumed.
///
/// `foundFolderCount` grows while the job runs, because it finds subfolders
/// only when it reads the folder above them.
public struct IndexProgress: Equatable, Sendable {
    /// Folders the run is done with, including those it couldn't read, but not those that it
    /// tries once more.
    public let finishedFolderCount: Int
    /// Folders the run has to read, as far as it knows.
    public let foundFolderCount: Int
    /// How much of the run is done, from 0 to 1. The subfolders that turn up in a folder share
    /// its part, so it waits while there are more and more folders. Because floating-point
    /// numbers are rounded, its last digit can go down then, or end just beside 1.
    /// `finishedFolderCount` by `foundFolderCount` would be nearly 1 whenever the run is through
    /// with one large folder, even if many like it follow.
    public let finishedShare: Double
    /// Photos and videos stored so far. Unsupported files aren't counted.
    public internal(set) var mediaCount: Int
    /// Whether an earlier run did part of the job. The numbers leave that out.
    public let isResumed: Bool
    /// The folder that the run is reading now, then the one it is in, and so on up to
    /// the root folder. In the catalog, all folders of a job look the same until they
    /// are finished.
    public let readingFolderIDs: [Int64]

    public init(
        finishedFolderCount: Int,
        foundFolderCount: Int,
        finishedShare: Double = 0,
        mediaCount: Int,
        isResumed: Bool = false,
        readingFolderIDs: [Int64] = []
    ) {
        self.finishedFolderCount = finishedFolderCount
        self.foundFolderCount = foundFolderCount
        self.finishedShare = finishedShare
        self.mediaCount = mediaCount
        self.isResumed = isResumed
        self.readingFolderIDs = readingFolderIDs
    }
}

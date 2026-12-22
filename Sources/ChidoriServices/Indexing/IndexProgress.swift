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

/// How far the running index job has got since it was started or resumed.
///
/// `foundFolderCount` grows while the job runs, because it finds subfolders
/// only when it reads the folder above them.
public struct IndexProgress: Equatable, Sendable {
    /// Folders the run is done with, including those it couldn't read.
    public let finishedFolderCount: Int
    /// Folders the run has to read, as far as it knows.
    public let foundFolderCount: Int
    /// Photos and videos stored so far. Unsupported files aren't counted.
    public let mediaCount: Int
    /// Whether an earlier run did part of the job. The numbers leave that out.
    public let isResumed: Bool

    public init(
        finishedFolderCount: Int,
        foundFolderCount: Int,
        mediaCount: Int,
        isResumed: Bool = false
    ) {
        self.finishedFolderCount = finishedFolderCount
        self.foundFolderCount = foundFolderCount
        self.mediaCount = mediaCount
        self.isResumed = isResumed
    }
}

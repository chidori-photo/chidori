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

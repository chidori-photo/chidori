import Foundation

/// The slow folders of one index job: they took too long once and are tried once more at its
/// end. One that takes too long again is a failed folder, and the catalog says so.
public struct SlowFolders: Equatable, Sendable {
    /// A new job tries every folder anew, so these are for no other one.
    public let jobID: Int64
    public var folderIDs: Set<Int64>

    public init(jobID: Int64, folderIDs: Set<Int64>) {
        self.jobID = jobID
        self.folderIDs = folderIDs
    }
}

/// Port for remembering slow folders until chidori goes on with the job, also after quitting.
///
/// They aren't in the catalog, because nothing of the user's depends on them. If they are
/// lost, an unfinished job only tries those folders once more than it had to.
public protocol SlowFolderStore: Sendable {
    /// Nil if there are none.
    func load() -> SlowFolders?
    func save(_ folders: SlowFolders?)
}

/// Remembers slow folders only while it exists, for tests and previews.
///
/// `@unchecked Sendable` tells the compiler that the lock protects `folders`.
public final class EphemeralSlowFolderStore: SlowFolderStore, @unchecked Sendable {
    private let lock = NSLock()
    private var folders: SlowFolders?

    public init() {}

    public func load() -> SlowFolders? { lock.withLock { folders } }
    public func save(_ folders: SlowFolders?) { lock.withLock { self.folders = folders } }
}

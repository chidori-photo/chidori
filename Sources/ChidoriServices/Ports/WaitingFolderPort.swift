import Foundation

/// Port for remembering since when folders wait until chidori knows which of the folders in them only got another
/// name outside chidori (issue #643), also after quitting. They don't wait for longer than a day.
///
/// They aren't in the catalog, because nothing of the user's depends on them. If they are lost, the day begins
/// anew.
public protocol WaitingFolderStore: Sendable {
    /// The times by the ID of the folder, in milliseconds since the Unix epoch. Empty if none waits.
    func load() -> [Int64: Int64]
    func save(_ times: [Int64: Int64])
}

/// Remembers waiting folders only while it exists, for tests and previews.
///
/// `@unchecked Sendable` tells the compiler that the lock protects `times`.
public final class EphemeralWaitingFolderStore: WaitingFolderStore, @unchecked Sendable {
    private let lock = NSLock()
    private var times: [Int64: Int64] = [:]

    public init() {}

    public func load() -> [Int64: Int64] { lock.withLock { times } }
    public func save(_ times: [Int64: Int64]) { lock.withLock { self.times = times } }
}

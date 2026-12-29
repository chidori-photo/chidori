/// Why a file couldn't be read for its fingerprint although the NAS was connected.
///
/// A file that changed or left its place is no such case: the check of its folder finds that out.
public enum PhotoReadFailure: CaseIterable, Hashable, Sendable {
    /// The NAS refused access.
    case permissionDenied
    /// The NAS was connected but didn't answer within the time limit.
    case timedOut
    /// The file is damaged, or can't be read for another reason.
    case unreadable
}

/// What couldn't be read the last time that chidori tried, since it was opened.
public struct ReadFailures: Equatable, Sendable {
    /// By item ID.
    public var photos: [Int64: PhotoReadFailure]
    /// The folders that a check couldn't read. What an index job couldn't read is in the catalog.
    public var folderIDs: Set<Int64>

    public init(photos: [Int64: PhotoReadFailure] = [:], folderIDs: Set<Int64> = []) {
        self.photos = photos
        self.folderIDs = folderIDs
    }
}

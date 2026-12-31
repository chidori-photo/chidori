/// What queuing, starting or stopping an index job does to the folders.
///
/// It takes all folders to decide that, but then each folder changes on its own. So the catalog can
/// save a few at a time, and a label that the user sets meanwhile doesn't wait for all of them
/// (decision 0017, section 9).
public struct FolderChanges: Equatable, Sendable {
    /// Those that start `indexing`.
    public let started: Set<Int64>
    /// Those that the user wants indexed.
    public let chosen: Set<Int64>
    /// The stop rule applies to those of them that are still `indexing`.
    public let stopped: Set<Int64>
    /// Those that the user gave up on.
    public let abandoned: Set<Int64>

    public init(
        started: Set<Int64> = [], chosen: Set<Int64> = [], stopped: Set<Int64> = [], abandoned: Set<Int64> = []
    ) {
        self.started = started
        self.chosen = chosen
        self.stopped = stopped
        self.abandoned = abandoned
    }

    /// The change that has to be saved before the job itself, so that starting the job does the rest
    /// also if chidori quits in between.
    ///
    /// A job that goes on leaves out folders that are `indexed` or failed. If a new one is to index
    /// these again, they first become what they would be after a pause: started and stopped at once.
    public func beforeQueuing(_ folders: [Folder]) -> FolderChanges {
        let leftOut = Set(folders.lazy
            .filter { started.contains($0.id) && ($0.indexState == .indexed || $0.failure != nil) }
            .map(\.id))
        return FolderChanges(started: leftOut, stopped: leftOut)
    }

    /// Changes one folder.
    ///
    /// It can be another one by now than when this was decided. A folder that went missing since
    /// doesn't start, and one that is no longer `indexing` isn't stopped.
    /// - Parameter hasItems: Whether the catalog has any item in this folder.
    public func apply(to folder: inout Folder, hasItems: () throws -> Bool) throws {
        if started.contains(folder.id), folder.indexState != .indexing, !folder.isMissing {
            try folder.startIndexing()
        }
        if stopped.contains(folder.id), folder.indexState == .indexing {
            try folder.stopIndexing(hasItems: hasItems())
        }
        if chosen.contains(folder.id) {
            folder.choose()
        }
        if abandoned.contains(folder.id) {
            folder.abandonIndexing()
        }
    }

    /// The IDs of those of `folders` that this changes, in the same order.
    public func folderIDs(changedIn folders: [Folder]) throws -> [Int64] {
        try folders.compactMap { folder in
            var changed = folder
            // Whether it has items decides what it becomes, but not whether it changes.
            try apply(to: &changed) { false }
            return changed == folder ? nil : folder.id
        }
    }
}

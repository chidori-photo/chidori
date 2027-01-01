/// The folders that a running index job has left, and the rules about them: which one is next, what
/// follows if it can't be read, and when a slow folder is tried again (decision 0017).
///
/// `CatalogIndexer` reads and saves. It asks for the `next()` folder and then says how that went,
/// with `finishNext`, `skipNext` or `failNext`. Until then, the same folder is next.
///
/// It lasts for one run. The catalog knows which folders are left when a paused job goes on, and
/// the caller remembers the `slowFolderIDs`.
public struct IndexJobWork: Sendable {
    /// So many folders failing in a row interrupt the job.
    public static let maxFailuresInARow = 5

    /// Folders the run is done with, including those it couldn't read or left out.
    public private(set) var finishedFolderCount = 0
    /// How much of the run those are, from 0 to 1. The subfolders found in a folder share its part.
    public private(set) var finishedShare = 0.0
    /// Those that took too long in this job, also before it was interrupted.
    public private(set) var slowFolderIDs: Set<Int64>

    /// The next folder is the last one, because removing that moves no others.
    private var worklist: [Folder]
    /// The slow folders, each with what is known inside it. They take their turns once the
    /// worklist is empty, and are in the same order as that one.
    private var slowFolders: [[Folder]] = []
    private var folderTriedAgainID: Int64?
    /// How many folders this run couldn't read and left out.
    public private(set) var failedFolderCount = 0
    /// Folders that are gone or couldn't be read, and everything inside them.
    private var skippedFolderIDs: Set<Int64> = []
    /// A slow folder can fail twice, but is only one folder.
    private var failedInARow: Set<Int64> = []

    /// Every folder that was ever on the list, so that none comes twice.
    private var seenFolderIDs: Set<Int64>
    /// The folder that each one is in. The root folder is in none.
    private var parentIDs: [Int64: Int64] = [:]
    /// How much of the run each folder is that was known at the start, and each that was found on
    /// the way.
    private let knownFolderShare: Double
    private var shares: [Int64: Double] = [:]

    /// Checks and sorts the folder tree once, not once per folder. Each folder is finished with
    /// everything inside it before the next one begins, so that the first ones can be used while
    /// the job goes on.
    ///
    /// - Parameters:
    ///   - folders: All folders of the catalog, once the job has started.
    ///   - slowFolderIDs: Those that took too long before the job was interrupted.
    public init(of job: IndexJob, folders: [Folder], slowFolderIDs: Set<Int64>) throws {
        let covered = try job.coveredFolderIDs(in: folders)
        worklist = folders
            .filter { covered.contains($0.id) && $0.indexState == .indexing }
            .sorted { $1.path.isBeforeInTree($0.path) }
        seenFolderIDs = Set(worklist.map(\.id))
        knownFolderShare = 1 / Double(max(worklist.count, 1))
        self.slowFolderIDs = slowFolderIDs
        parentIDs.reserveCapacity(folders.count)
        for folder in folders {
            parentIDs[folder.id] = folder.parentID
        }
    }

    /// Folders the run has to read, as far as it knows, with those it is done with.
    public var foundFolderCount: Int {
        finishedFolderCount + worklist.count + slowFolders.reduce(0) { $0 + $1.count }
    }

    /// Whether so many folders failed in a row that the job has to stop.
    public var hasTooManyFailures: Bool { failedInARow.count >= Self.maxFailuresInARow }

    /// The folder, then the one it is in, and so on up to the root folder.
    public func folderIDs(upFrom folder: Folder) -> [Int64] {
        Array(sequence(first: folder.id) { parentIDs[$0] })
    }

    /// Whether not to read the folder, because it or one above it is gone or couldn't be read.
    public func skips(_ folder: Folder) -> Bool {
        skippedFolderIDs.contains(folder.id)
    }

    /// The folder whose turn it is, or nil if none is left. Its path can have an old spelling,
    /// because listing the folder above it may have found a new one.
    ///
    /// `mutating`, because it puts off those that were too slow before the job was interrupted.
    public mutating func next() -> Folder? {
        while true {
            if worklist.isEmpty, !slowFolders.isEmpty {
                worklist = slowFolders.removeFirst()
                folderTriedAgainID = worklist.last?.id
            }
            guard let next = worklist.last else {
                return nil
            }
            guard slowFolderIDs.contains(next.id), next.id != folderTriedAgainID else {
                return next
            }
            setNextAside()
        }
    }

    /// The next folder was read.
    /// - Parameters:
    ///   - listed: Its subfolders. Those that the job indexes and doesn't know yet come next.
    ///   - missingFolderIDs: The subfolders that are gone, and all folders inside them.
    public mutating func finishNext(listing listed: [Folder], missingFolderIDs: Set<Int64>) {
        skippedFolderIDs.formUnion(missingFolderIDs)
        failedInARow = []
        var found: [Folder] = []
        for folder in listed where folder.indexState == .indexing {
            if seenFolderIDs.insert(folder.id).inserted {
                parentIDs[folder.id] = folder.parentID
                found.append(folder)
            }
        }
        endNext(finding: found)
    }

    /// The next folder is left out, and so are these: those inside it if it is gone or couldn't
    /// be read. None if it was itself left out with another.
    public mutating func skipNext(with folderIDs: Set<Int64> = []) {
        skippedFolderIDs.formUnion(folderIDs)
        endNext()
    }

    /// The next folder couldn't be read for good: it is left out, and counted as failed.
    public mutating func leaveOutFailed(with folderIDs: Set<Int64>) {
        failedFolderCount += 1
        skipNext(with: folderIDs)
    }

    /// The next folder couldn't be read, although the NAS answers.
    ///
    /// Returns whether it is tried once more after everything else, because it was only too slow,
    /// and for the first time. Otherwise it is still next, until `skipNext` leaves it out.
    public mutating func failNext(_ failure: FolderFailure) -> Bool {
        guard let next = worklist.last else {
            return false
        }
        failedInARow.insert(next.id)
        guard failure == .timedOut, slowFolderIDs.insert(next.id).inserted else {
            return false
        }
        setNextAside()
        return true
    }

    /// Leaves the next folder and everything inside it for the end of the job.
    private mutating func setNextAside() {
        guard let next = worklist.popLast() else {
            return
        }
        slowFolders.append(([next] + takeFolders(inside: next)).reversed())
    }

    /// The job is done with the next folder. Those found in it share its part of the run.
    private mutating func endNext(finding found: [Folder] = []) {
        guard let next = worklist.popLast() else {
            return
        }
        finishedFolderCount += 1
        let share = shares.removeValue(forKey: next.id) ?? knownFolderShare
        guard !found.isEmpty else {
            finishedShare += share
            return
        }
        for folder in found {
            shares[folder.id] = share / Double(found.count)
        }
        let nowNext = found + takeFolders(inside: next)
        worklist += nowNext.sorted { $1.path.isBeforeInTree($0.path) }
    }

    /// Takes what is inside `folder` off the worklist. It would come next, so it is at the end.
    private mutating func takeFolders(inside folder: Folder) -> [Folder] {
        var inside: [Folder] = []
        while let last = worklist.last, last.path.isInside(folder.path) {
            inside.append(last)
            worklist.removeLast()
        }
        return inside
    }
}

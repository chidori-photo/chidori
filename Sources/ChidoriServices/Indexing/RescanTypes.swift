import ChidoriDomain

/// How much lazy fingerprint work a folder rescan may perform.
public enum RescanPolicy: Equatable, Sendable {
    /// Folder-open rescan: hashes no files, so opening a folder never blocks
    /// on sampled reads, except for the few that may be another photo than one with a label
    /// or keywords. New items are provisional until a scheduled rescan
    /// hashes them and can reconcile unambiguous rename/move matches.
    case folderOpen
    /// Scheduled rescan: hashes new and changed files for rename/move matching,
    /// auto-adopts
    /// unambiguous one-to-one matches, and read photos and videos again that
    /// couldn't be read before.
    case scheduled
}

/// What a check found, or reading a photo outside of one, and the window doesn't show yet.
public struct FoundChanges: Equatable, Sendable {
    /// Whether the folder list changed, including states such as `stale`.
    public internal(set) var hasFolderChanges = false
    /// The folders whose items may have changed.
    public internal(set) var itemFolderIDs: Set<Int64> = []
    /// The IDs of items whose place in a folder another item took when a photo was
    /// recognized, with that other item as it was then. Only its file details count. The file
    /// there was still the same one, so a selection can stay on it.
    public internal(set) var replacedItems: [Int64: MediaItem] = [:]

    public var isEmpty: Bool { !hasFolderChanges && itemFolderIDs.isEmpty }
}

/// One scheduled rescan of the library: how much it may hash, which folders it
/// is done with and what it changed.
///
/// There are two kinds, so that many photos without a fingerprint never keep a change from
/// being noticed (issue #633):
///
/// - One **looks for changes** in every folder. It reads the fingerprints only of labeled
///   photos and of files that are new, changed or as large as a missing one. At its limit it
///   goes on without them.
/// - The other one **reads what is left**. It takes photos without a fingerprint from the
///   catalog, looks at no folder, and doesn't count as a rescan of the library.
///
/// `CatalogIndexer.rescanScheduledFolders` ends early when it has to make way for
/// other work. Calling it again with the same value continues the rescan, so its
/// parts share one hashing limit. It lives in memory only.
public struct ScheduledRescan: Sendable {
    public static let defaultHashingLimit = 50_000

    /// Whether it looks at folders, or only reads the photos that are left.
    public let looksForChanges: Bool
    /// The folders that it is about, with everything inside them, or nil for the whole library.
    public let folderIDs: [Int64]?
    /// How many files it may hash, counting failed attempts (decision 0017).
    let hashingLimit: Int
    private(set) var hashAttempts = 0
    /// Files that couldn't be hashed. They don't hold up matching, and aren't
    /// tried again unless they change.
    private struct FailedFile: Hashable, Sendable {
        let pathKey: String
        let size: Int64
        let modifiedSecond: Int64
    }
    private var failedFiles: Set<FailedFile> = []
    /// What the check knows about twins, or nil if it hasn't looked for any.
    struct Twins: Sendable {
        /// The folders whose missing items it follows.
        let folderIDs: [Int64]
        /// The present items whose files it still has to read again.
        fileprivate(set) var toRead: Set<Int64>
        /// The missing items with a label or keywords whose twins are in `toRead`, or were.
        var followedIDs: Set<Int64>
    }

    var twins: Twins?

    /// Whether it had to leave out a file because its limit was used up.
    public private(set) var hasReachedLimit = false
    /// Whether matching found more twins of photos that went missing than it may read at once.
    var hasLeftOutTwins = false
    /// Whether it has matched what earlier rescans left over.
    var hasMatchedLeftovers = false
    /// How far looking for photos that can be copies has got.
    enum CopySearch {
        /// After this place in the list of all items, or with the first one if it is nil.
        case goesOn(after: SizePosition?)
        case isDone
    }

    /// Kept while the check gives way. Otherwise the search would never end if the user opened a
    /// folder every few seconds. Each check begins anew, because there can be new photos.
    var copySearch = CopySearch.goesOn(after: nil)
    /// Whether a video couldn't be read because ffprobe is missing. The check then tries
    /// no other one, and says so at its end.
    var lacksFFprobe = false
    var ffprobe: CatalogIndexer.FFprobeUse { lacksFFprobe ? .isMissing : .optional }
    /// The missing folders it has looked for already.
    var lookedUpFolderIDs: Set<Int64> = []
    /// The folders it has checked, or couldn't read.
    var checkedFolderIDs: Set<Int64> = []
    /// What it changed since `takeChanges` was last called.
    public internal(set) var changes = FoundChanges()
    /// When the check began that this one goes on with, or nil if it starts anew.
    let goingOnSince: Int64?
    /// When reading what is left has to end, because the daily check is due then.
    let readsUntil: Int64?

    /// A rescan that looks for changes.
    ///
    /// If `start` isn't nil, it goes on with a check that began then: it leaves out the folders
    /// that were checked since. `previous` is what is still known about that one. What it
    /// couldn't hash isn't tried again. But it looks for twins again: a photo that went missing
    /// since can be in the place of one that was read before.
    public init(
        goingOnSince start: Int64? = nil,
        with previous: ScheduledRescan? = nil,
        hashingLimit: Int = Self.defaultHashingLimit
    ) {
        looksForChanges = true
        folderIDs = nil
        self.hashingLimit = hashingLimit
        goingOnSince = start
        readsUntil = nil
        failedFiles = previous?.failedFiles ?? []
    }

    /// One that looks for changes in these folders and everything inside them. Not yet: it reads nothing.
    public init(ofFolders folderIDs: [Int64], hashingLimit: Int = Self.defaultHashingLimit) {
        looksForChanges = false
        self.folderIDs = folderIDs
        self.hashingLimit = 0
        goingOnSince = nil
        readsUntil = nil
        hasMatchedLeftovers = true
    }

    /// What it found in the chosen folders so far, or nil if it is about the whole library.
    public var folderReport: FolderCheckReport? {
        folderIDs.map { FolderCheckReport(folderIDs: $0, checkedFolderCount: -1) }
    }

    /// One that only reads what `previous` and those before it left. It matches once, at its end.
    ///
    /// What the last one couldn't hash isn't tried again. Otherwise such files would use up the
    /// limit each time, and rescans would never end. From `end` on, it reads nothing more.
    public init(
        readingWhatIsLeftAfter previous: ScheduledRescan?,
        until end: Int64? = nil,
        hashingLimit: Int = Self.defaultHashingLimit
    ) {
        looksForChanges = false
        folderIDs = nil
        self.hashingLimit = hashingLimit
        goingOnSince = nil
        readsUntil = end
        failedFiles = previous?.failedFiles ?? []
        if let twins = previous?.twins, !twins.toRead.isEmpty { self.twins = twins }
        hasMatchedLeftovers = true
    }

    /// Whether an earlier part of the check has looked at the folder, also before quitting.
    func isDone(with folder: Folder, at now: Int64) -> Bool {
        if checkedFolderIDs.contains(folder.id) { return true }
        // A stale folder has to be read again. A time later than now is from a wrong clock.
        guard let goingOnSince, folder.indexState == .indexed, let time = folder.lastCheckedAt else {
            return false
        }
        return time > goingOnSince && time <= now
    }

    /// Call it before reading a file that can wait. Returns false if the limit is used up.
    mutating func takeHashAttempt() -> Bool {
        guard hashAttempts < hashingLimit else {
            hasReachedLimit = true
            return false
        }
        hashAttempts += 1
        return true
    }

    /// Whether `takeHashAttempt` already has the answer that it would have after `count` other files
    /// were read and used. Each of them can still count up to two more reads (`countRead`). Before the
    /// limit is reached with that many files, the next one has to wait for them.
    func isLimitDecided(before count: Int) -> Bool {
        count == 0 || hashAttempts >= hashingLimit || hashAttempts + 2 * count < hashingLimit
    }

    /// Counts a read that the limit doesn't stop: of a file that may be another photo than the
    /// labeled one the catalog knows there, the second one of a file that turned out to be
    /// another photo, because what was begun is finished, and those of matching, which
    /// couldn't decide anything without them.
    mutating func countRead() {
        hashAttempts += 1
    }

    /// Remembers that this file couldn't be hashed.
    mutating func recordHashFailure(of path: RelativePath, size: Int64, modifiedAt: Int64) {
        failedFiles.insert(Self.failedFile(path, size, modifiedAt))
    }

    mutating func recordHashFailure(of item: MediaItem) {
        recordHashFailure(of: item.path, size: item.fileSize, modifiedAt: item.modifiedAt)
    }

    /// Whether hashing this file has failed. If it changed since, it is another one.
    func hasFailed(_ path: RelativePath, size: Int64, modifiedAt: Int64) -> Bool {
        failedFiles.contains(Self.failedFile(path, size, modifiedAt))
    }

    func hasFailed(_ item: MediaItem) -> Bool {
        hasFailed(item.path, size: item.fileSize, modifiedAt: item.modifiedAt)
    }

    private static func failedFile(_ path: RelativePath, _ size: Int64, _ modifiedAt: Int64) -> FailedFile {
        FailedFile(pathKey: path.canonicalKey, size: size, modifiedSecond: KnownFile.second(of: modifiedAt))
    }

    /// Remembers that a twin was read again, or can't be read.
    mutating func recordRead(ofTwin itemID: Int64) {
        twins?.toRead.remove(itemID)
    }

    /// Returns the changes that weren't shown yet, and forgets them.
    public mutating func takeChanges() -> FoundChanges {
        defer { changes = FoundChanges() }
        return changes
    }
}

/// Summary of one folder rescan.
///
/// `addedItemCount` counts newly created items, `updatedItemCount` counts
/// existing items whose file identity, metadata or spelling changed (including a
/// restored missing item), `newlyMissingItemCount` counts items that became
/// missing and were not adopted as a rename/move, and `adoptedRenameMoveCount`
/// counts missing items whose identity moved to a new path. Fingerprint-only
/// backfills of unchanged items are not counted as updates.
/// `addedSubfolderCount` counts child folders registered for the first time, and
/// `updatedSubfolderCount` those whose name changed only in case or Unicode form
/// or whose second spelling appeared or went away, and those that were missing
/// and came back. `missingSubfolderCount` counts those that became missing.
public struct RescanReport: Equatable, Sendable {
    public let folderID: Int64
    public let addedItemCount: Int
    public let updatedItemCount: Int
    public let newlyMissingItemCount: Int
    public let adoptedRenameMoveCount: Int
    public let addedSubfolderCount: Int
    public let updatedSubfolderCount: Int
    public let missingSubfolderCount: Int
    /// Whether the folder itself is gone. It and everything inside it was marked
    /// missing, and all counts are 0.
    public let isFolderMissing: Bool
    /// Whether the folder itself was `stale` and is `indexed` again.
    public internal(set) var becameIndexed = false

    /// Whether the rescan changed anything the folder's contents show.
    public var itemsChanged: Bool {
        addedItemCount > 0
            || updatedItemCount > 0
            || newlyMissingItemCount > 0
            || adoptedRenameMoveCount > 0
            || isFolderMissing
    }

    /// Whether the rescan changed anything the folder list shows about the folders in this one.
    public var subfoldersChanged: Bool {
        addedSubfolderCount > 0
            || updatedSubfolderCount > 0
            || missingSubfolderCount > 0
            || isFolderMissing
    }

    public init(
        folderID: Int64,
        addedItemCount: Int,
        updatedItemCount: Int,
        newlyMissingItemCount: Int,
        adoptedRenameMoveCount: Int,
        addedSubfolderCount: Int,
        updatedSubfolderCount: Int,
        missingSubfolderCount: Int
    ) {
        self.folderID = folderID
        self.addedItemCount = addedItemCount
        self.updatedItemCount = updatedItemCount
        self.newlyMissingItemCount = newlyMissingItemCount
        self.adoptedRenameMoveCount = adoptedRenameMoveCount
        self.addedSubfolderCount = addedSubfolderCount
        self.updatedSubfolderCount = updatedSubfolderCount
        self.missingSubfolderCount = missingSubfolderCount
        isFolderMissing = false
    }

    /// The report of a folder that is gone.
    public init(missingFolderID: Int64) {
        folderID = missingFolderID
        addedItemCount = 0
        updatedItemCount = 0
        newlyMissingItemCount = 0
        adoptedRenameMoveCount = 0
        addedSubfolderCount = 0
        updatedSubfolderCount = 0
        missingSubfolderCount = 0
        isFolderMissing = true
    }
}

/// What a check of chosen folders found in them, for telling the user.
///
/// It isn't the sum of what happened. A photo that was new or missing for a moment, until the check
/// recognized it, only counts as moved.
public struct FolderCheckReport: Equatable, Sendable {
    public let folderIDs: [Int64]
    /// How many of these folders and those inside them it looked at. Those that were never completely
    /// indexed are left out, and so are those that couldn't be read or are missing.
    public let checkedFolderCount: Int
    public var newCount = 0
    public var movedCount = 0
    public var changedCount = 0
    /// Photos that were missing and are there again.
    public var returnedCount = 0
    public var missingCount = 0
    public var newFolderCount = 0
    public var returnedFolderCount = 0
    /// Folders inside the chosen ones that are gone since the check began. What was in them isn't counted.
    public var missingFolderCount = 0
    /// Those of the chosen folders that are gone themselves, whenever that happened.
    public var missingFolders: [Folder] = []
    /// Whether photos are missing after the check that may be in a folder that it didn't look at: those
    /// that went missing during it, and those in folders that did or were chosen.
    public var mayHaveMovedAway = false
    public var unreadableFolderIDs: [Int64] = []
    /// Folders that an index job still has to read, so the check left them out.
    public var waitingFolderCount = 0

    public init(folderIDs: [Int64], checkedFolderCount: Int) {
        self.folderIDs = folderIDs
        self.checkedFolderCount = checkedFolderCount
    }
}

/// How much lazy fingerprint work a folder rescan may perform.
public enum RescanPolicy: Equatable, Sendable {
    /// Folder-open rescan: hashes no files, so opening a folder never blocks
    /// on sampled reads, except for the few that may be another photo than one with a label
    /// or keywords. New items are provisional until a scheduled rescan
    /// hashes them and can reconcile unambiguous rename/move matches.
    case folderOpen
    /// Scheduled rescan: may backfill missing fingerprints for existing items,
    /// hash new or provisional paths for rename/move matching, auto-adopt
    /// unambiguous one-to-one matches, and read photos and videos again that
    /// couldn't be read before.
    case scheduled
}

/// Ends a scheduled pass that used up its hashing allowance. It is a control
/// error, caught before a folder is marked checked or saved as a failure.
struct RescanHashingLimitReached: Error {}

/// What a check found, or reading a photo outside of one, and the window doesn't show yet.
public struct FoundChanges: Equatable, Sendable {
    /// Whether the folder list changed, including states such as `stale`.
    public internal(set) var hasFolderChanges = false
    /// The folders whose items may have changed.
    public internal(set) var itemFolderIDs: Set<Int64> = []
    /// Items whose place in a folder another item took when a photo was
    /// recognized, with that other item. The file there is still the same
    /// one, so a selection can stay on it.
    public internal(set) var replacedItemIDs: [Int64: Int64] = [:]

    public var isEmpty: Bool { !hasFolderChanges && itemFolderIDs.isEmpty }
}

/// One scheduled rescan of the library: how much it may hash, which folders it
/// is done with and what it changed.
///
/// `CatalogIndexer.rescanScheduledFolders` ends early when it has to make way for
/// other work. Calling it again with the same value continues the rescan, so its
/// parts share one hashing limit. It lives in memory only: after a restart, the
/// folders with the oldest check come first anyway.
///
/// It can also be only for photos that were indexed since the last one. Then it
/// checks only their folders, and doesn't count as a rescan of the library.
public struct ScheduledRescan: Sendable {
    public static let defaultHashingLimit = 50_000

    /// How many files it may hash, counting failed attempts (decision 0017).
    let hashingLimit: Int
    private(set) var hashAttempts = 0
    /// The files that couldn't be hashed. They don't hold up matching, and aren't
    /// tried again unless they change.
    private(set) var failedPaths: Set<String> = []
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
    /// The twins it has read again, also in vain. A check that continues this one reads the
    /// others, or it would never get further than the limit.
    private var readTwinIDs: Set<Int64> = []

    /// Whether it used up its limit, so that only matching is left to do.
    public internal(set) var hasReachedLimit = false
    /// Whether matching found more twins of photos that went missing than it may read at once.
    var hasLeftOutTwins = false
    /// Whether it has matched what earlier rescans left over.
    var hasMatchedLeftovers = false
    /// Whether a video couldn't be read because ffprobe is missing. The check then tries
    /// no other one, and says so at its end.
    var lacksFFprobe = false
    /// The missing folders it has looked for already.
    var lookedUpFolderIDs: Set<Int64> = []
    /// The folders it has checked, or couldn't read.
    var checkedFolderIDs: Set<Int64> = []
    /// What it changed since `takeChanges` was last called.
    public internal(set) var changes = FoundChanges()
    /// The folders it is limited to, or nil for all.
    let folderIDs: Set<Int64>?
    /// When the last rescan of the library ended, if this one is only for the
    /// photos indexed since.
    ///
    /// The folders it checks get this time as well, as if they had been part of
    /// that rescan. So their photos aren't new anymore, also after a restart, even
    /// if some can't be hashed.
    let lastRescanAt: Int64?

    public var isOnlyForNewPhotos: Bool { lastRescanAt != nil }

    /// A rescan of the library.
    ///
    /// `previous` is one that reached its hashing limit or lost the volume. What it
    /// couldn't hash isn't tried again. Labeled photos come first in each pass, so
    /// they would otherwise use up the limit every time.
    public init(
        continuing previous: ScheduledRescan? = nil,
        hashingLimit: Int = Self.defaultHashingLimit
    ) {
        self.hashingLimit = hashingLimit
        folderIDs = nil
        lastRescanAt = nil
        failedPaths = previous?.failedPaths ?? []
        readTwinIDs = previous?.readTwinIDs ?? []
    }

    /// A rescan of the folders whose photos were indexed after `lastRescanAt`. It
    /// matches only once, at its end.
    ///
    /// `previous` is one that reached its hashing limit or lost the volume. What
    /// it couldn't hash isn't tried again. Otherwise a folder with more such files
    /// than the limit would never be done.
    public init(
        newPhotosIn folderIDs: Set<Int64>,
        since lastRescanAt: Int64,
        continuing previous: ScheduledRescan? = nil,
        hashingLimit: Int = Self.defaultHashingLimit
    ) {
        self.hashingLimit = hashingLimit
        self.folderIDs = folderIDs
        self.lastRescanAt = lastRescanAt
        failedPaths = previous?.failedPaths ?? []
        hasMatchedLeftovers = true
    }

    /// Call it before each attempt. Throws `RescanHashingLimitReached` if none is left.
    mutating func countHashAttempt() throws {
        guard hashAttempts < hashingLimit else {
            throw RescanHashingLimitReached()
        }
        hashAttempts += 1
    }

    /// Counts a read that the limit doesn't stop: the second one of a file that turned out to
    /// be another photo, because what was begun is finished, and those of matching, which
    /// couldn't decide anything without them.
    mutating func countRead() {
        hashAttempts += 1
    }

    /// Remembers that the file at this canonical path couldn't be hashed.
    mutating func recordHashFailure(of pathKey: String) {
        failedPaths.insert(pathKey)
    }

    mutating func startReadingTwins(_ twins: Twins) {
        self.twins = twins
        self.twins?.toRead.subtract(readTwinIDs)
    }

    /// Remembers that a twin was read again, or can't be read.
    mutating func recordRead(ofTwin itemID: Int64) {
        twins?.toRead.remove(itemID)
        readTwinIDs.insert(itemID)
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

/// How much lazy fingerprint work a folder rescan may perform.
public enum RescanPolicy: Equatable, Sendable {
    /// Folder-open rescan: never hashes files, so opening a folder never blocks
    /// on sampled reads. New items are provisional until a scheduled rescan
    /// hashes them and can reconcile unambiguous rename/move matches.
    case folderOpen
    /// Scheduled rescan: may backfill missing fingerprints for existing items,
    /// hash new or provisional paths for rename/move matching, auto-adopt
    /// unambiguous one-to-one matches, and read photos and videos again that
    /// couldn't be read before.
    case scheduled
}

/// One scheduled rescan of the library: how much it may hash, which folders it
/// is done with and what it changed.
///
/// `CatalogIndexer.rescanScheduledFolders` ends early when it has to make way for
/// other work. Calling it again with the same value continues the rescan, so its
/// parts share one hashing limit. It lives in memory only: after a restart, the
/// folders with the oldest check come first anyway.
public struct ScheduledRescan: Sendable {
    /// What the rescan changed since `takeChanges` was last called.
    public struct Changes: Equatable, Sendable {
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

    public static let defaultHashingLimit = 50_000

    /// How many files it may hash, counting failed attempts (decision 0017).
    let hashingLimit: Int
    private(set) var hashAttempts = 0
    /// The files it tried to hash, also those where that failed. One that can't
    /// be hashed doesn't hold up matching.
    private(set) var attemptedPaths: Set<String> = []
    /// Whether it used up its limit, so that only matching is left to do.
    public internal(set) var hasReachedLimit = false
    /// Whether it has matched what earlier rescans left over.
    var hasMatchedLeftovers = false
    /// The missing folders it has looked for already.
    var lookedUpFolderIDs: Set<Int64> = []
    /// The folders it has checked, or couldn't read.
    var checkedFolderIDs: Set<Int64> = []
    public internal(set) var changes = Changes()

    public init(hashingLimit: Int = Self.defaultHashingLimit) {
        self.hashingLimit = hashingLimit
    }

    /// Counts one attempt to hash the file at this canonical path.
    mutating func countHashAttempt(of pathKey: String) {
        hashAttempts += 1
        attemptedPaths.insert(pathKey)
    }

    /// Returns the changes that weren't shown yet, and forgets them.
    public mutating func takeChanges() -> Changes {
        defer { changes = Changes() }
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

    /// Whether the rescan changed anything the folder's contents show.
    public var itemsChanged: Bool {
        addedItemCount > 0
            || updatedItemCount > 0
            || newlyMissingItemCount > 0
            || adoptedRenameMoveCount > 0
            || isFolderMissing
    }

    /// Whether the rescan changed anything the folder list shows.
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

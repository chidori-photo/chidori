/// How much lazy fingerprint work a folder rescan may perform.
public enum RescanPolicy: Equatable, Sendable {
    /// Folder-open rescan: never hashes files, so opening a folder never blocks
    /// on sampled reads. New items are provisional until a scheduled rescan
    /// hashes them and can reconcile unambiguous rename/move matches.
    case folderOpen
    /// Scheduled rescan: may backfill missing fingerprints for existing items,
    /// hash new or provisional paths for rename/move matching, and auto-adopt
    /// unambiguous one-to-one matches.
    case scheduled
}

/// Summary of one folder rescan.
///
/// `addedItemCount` counts newly created items, `updatedItemCount` counts
/// existing items whose file identity or metadata changed (including a
/// restored missing item), `newlyMissingItemCount` counts items that became
/// missing and were not adopted as a rename/move, and `adoptedRenameMoveCount`
/// counts missing items whose identity moved to a new path. Fingerprint-only
/// backfills of unchanged items are not counted as updates.
public struct RescanReport: Equatable, Sendable {
    public let folderID: Int64
    public let addedItemCount: Int
    public let updatedItemCount: Int
    public let newlyMissingItemCount: Int
    public let adoptedRenameMoveCount: Int

    public init(
        folderID: Int64,
        addedItemCount: Int,
        updatedItemCount: Int,
        newlyMissingItemCount: Int,
        adoptedRenameMoveCount: Int
    ) {
        self.folderID = folderID
        self.addedItemCount = addedItemCount
        self.updatedItemCount = updatedItemCount
        self.newlyMissingItemCount = newlyMissingItemCount
        self.adoptedRenameMoveCount = adoptedRenameMoveCount
    }
}

// Stub entry points for folder rescans; implementation follows failing tests.

/// How much lazy fingerprint work a folder rescan may perform.
public enum RescanPolicy: Equatable, Sendable {
    /// Folder-open rescan: never hashes files, so opening a folder never blocks
    /// on sampled reads; rename/move adoption waits for a scheduled rescan.
    case folderOpen
    /// Scheduled rescan: may backfill missing fingerprints and hash new path
    /// candidates for unambiguous rename/move matching.
    case scheduled
}

/// Summary of one folder rescan.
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

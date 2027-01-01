/// Places of photos about which the NAS didn't say what is there, folders that couldn't be read, and the missing photos
/// with a label, rating or keyword that waited because of them (decision 0017, section 4; issues #1274 and #1386).
///
/// A check has its own (`ScheduledRescan.unknownPlaces`), and the indexer remembers those of all checks, so that
/// nothing waits for good (`CatalogIndexer.waitsForUnknownPlace`).
struct UnknownPlaces: Sendable {
    /// The items whose places these are.
    var itemIDs: Set<Int64> = []
    /// The folders that couldn't be read before. A photo that was moved into one of them is known to nobody.
    var folderIDs: Set<Int64> = []
    /// The missing items that waited, and since when each was missing. One that was found and went missing again has
    /// another time, however it was found (`MoveMatchingCatalog.missingSince`).
    var waitingSince: [Int64: Int64] = [:]

    /// Whether every place is known.
    var isEmpty: Bool { itemIDs.isEmpty && folderIDs.isEmpty }

    /// Whether this missing item has waited for them already and still does.
    func holdUp(_ itemID: Int64) -> Bool { !itemIDs.isEmpty && waitingSince[itemID] != nil }

    mutating func add(_ other: UnknownPlaces) {
        itemIDs.formUnion(other.itemIDs)
        folderIDs.formUnion(other.folderIDs)
        waitingSince.merge(other.waitingSince) { $1 }
    }
}

/// The missing photos with a label, rating or keyword that have waited because of folders that couldn't be read. They
/// go on waiting, whatever else is checked meanwhile, until each of these folders was read, a check of all folders has
/// tried it, or no check may read it anymore (decision 0017, section 4; issue #1386).
///
/// Matching compares the whole library each time. So whenever another folder holds up a label, it does so for all that
/// wait already, and they can share one list of folders.
struct LabelsWaitingForFolders: Sendable {
    private(set) var folderIDs: Set<Int64> = []
    /// Since when each was missing, as in `UnknownPlaces`.
    private var missingSince: [Int64: Int64] = [:]

    /// Since when this item was missing when it began to wait, or nil if it doesn't wait.
    func missingSince(of itemID: Int64) -> Int64? { missingSince[itemID] }

    mutating func add(_ itemID: Int64, missingSince time: Int64, waitingFor folderIDs: Set<Int64>) {
        guard !folderIDs.isEmpty else { return }
        self.folderIDs.formUnion(folderIDs)
        missingSince[itemID] = time
    }

    /// Nothing waits for this folder anymore.
    mutating func stopWaiting(for folderID: Int64) {
        folderIDs.remove(folderID)
        forgetItemsIfDone()
    }

    /// Nothing waits for any other folder anymore.
    mutating func keepOnly(_ unreadIDs: Set<Int64>) {
        folderIDs.formIntersection(unreadIDs)
        forgetItemsIfDone()
    }

    /// Otherwise they would wait again once another folder holds up a label.
    private mutating func forgetItemsIfDone() {
        if folderIDs.isEmpty { missingSince = [:] }
    }
}

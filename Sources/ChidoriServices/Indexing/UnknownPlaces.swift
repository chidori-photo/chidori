/// Places of photos about which the NAS didn't say what is there, and the missing photos with a label, rating or
/// keyword that waited because of them (decision 0017, section 4; issue #1274).
///
/// A check has its own (`ScheduledRescan.unknownPlaces`), and the indexer remembers those of all checks, so that
/// nothing waits for good (`CatalogIndexer.waitsForUnknownPlace`).
struct UnknownPlaces: Sendable {
    /// The items whose places these are.
    var itemIDs: Set<Int64> = []
    /// The missing items that waited, and since when each was missing. One that was found and went missing again has
    /// another time, however it was found (`MoveMatchingCatalog.missingSince`).
    var waitingSince: [Int64: Int64] = [:]

    /// Whether this missing item has waited for them already and still does.
    func holdUp(_ itemID: Int64) -> Bool { !itemIDs.isEmpty && waitingSince[itemID] != nil }

    mutating func add(_ other: UnknownPlaces) {
        itemIDs.formUnion(other.itemIDs)
        waitingSince.merge(other.waitingSince) { $1 }
    }
}

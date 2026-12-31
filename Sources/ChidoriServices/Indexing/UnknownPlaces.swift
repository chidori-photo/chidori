/// Places of photos about which the NAS didn't say what is there, and the missing photos with a label, rating or
/// keyword that waited because of them (decision 0017, section 4; issue #1274).
///
/// A check has its own (`ScheduledRescan.unknownPlaces`), and the indexer remembers those of all checks, so that
/// nothing waits for good (`CatalogIndexer.waitsForUnknownPlace`).
struct UnknownPlaces: Sendable {
    /// The items whose places these are.
    var itemIDs: Set<Int64> = []
    /// The missing items that waited.
    var waitingIDs: Set<Int64> = []
}

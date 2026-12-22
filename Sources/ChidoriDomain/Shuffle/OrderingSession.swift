/// One established random order with its population, configuration and seed
/// (decision 0019, section 6).
///
/// It is a value: whoever shows it keeps the order it has, even while a newer
/// version of the session is being worked out. Copying it doesn't copy the IDs,
/// because Swift's arrays share their memory until one of them changes.
public struct OrderingSession: Sendable {
    public let configuration: ShuffleConfiguration
    public let seed: ShuffleSeed
    /// The order that the grid and filmstrip show.
    public private(set) var snapshot: MediaIDSnapshot
    /// The highest item ID in the catalog when it was last read. Reading only
    /// what is above it finds the items added since.
    public private(set) var lastItemID: Int64
    /// Whether indexing added items since the population was balanced. They follow
    /// at the end, and may be most of the order, so it is worth balancing again.
    /// The few that a rescan finds aren't: they would make all others move.
    public private(set) var needsBalancing = false

    public var population: Population { snapshot.population }

    /// Shuffles a population. The same items, configuration and seed always give
    /// the same order.
    ///
    /// - Throws: `ShuffleError`, or what `checkCancellation` throws.
    public init(
        of population: Population,
        read: PopulationInput,
        configuration: ShuffleConfiguration,
        seed: ShuffleSeed,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws {
        let order = try Shuffle.order(
            of: read.input, by: configuration, seed: seed, checkCancellation: checkCancellation)
        try checkCancellation()
        self.configuration = configuration
        self.seed = seed
        // `ShuffleInput` refuses repeated IDs, and a shuffle has each exactly once.
        snapshot = MediaIDSnapshot(population: population, checkedItemIDs: order)
        lastItemID = read.lastItemID
    }

    /// Adds the items that are newer than `lastItemID` at the end.
    ///
    /// This doesn't look at the items already there, so it is quick enough to run
    /// several times per second while photos are being indexed. It can't notice
    /// items that left, or came in from another folder with an older ID;
    /// `match(_:afterIndexing:)` does.
    ///
    /// - Returns: Whether the order changed.
    public mutating func append(
        _ newer: PopulationItemIDs,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> Bool {
        if !newer.itemIDs.isEmpty {
            let arrivals = try Shuffle.arrivals(
                newer.itemIDs, seed: seed, checkCancellation: checkCancellation)
            snapshot = try snapshot.appending(arrivals)
            needsBalancing = true
        }
        lastItemID = max(lastItemID, newer.lastItemID)
        return !newer.itemIDs.isEmpty
    }

    /// Compares the order with everything the population has now: items that left
    /// disappear, new ones follow at the end, and all others stay in order.
    ///
    /// - Parameter afterIndexing: Whether new items were added by indexing.
    /// - Returns: Whether the order changed.
    public mutating func match(
        _ all: PopulationItemIDs,
        afterIndexing: Bool,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> Bool {
        var cancellation = CancellationCheck(checkCancellation)
        var notShown = Set<Int64>(minimumCapacity: all.itemIDs.count)
        for id in all.itemIDs {
            try cancellation.step()
            notShown.insert(id)
        }
        var gone = Set<Int64>()
        for id in snapshot.itemIDs {
            try cancellation.step()
            // `remove` returns nil if the set doesn't have the ID.
            if notShown.remove(id) == nil { gone.insert(id) }
        }

        lastItemID = max(lastItemID, all.lastItemID)
        guard !gone.isEmpty || !notShown.isEmpty else { return false }
        let order = try Shuffle.updatedOrder(
            snapshot.itemIDs, removing: gone, adding: Array(notShown), seed: seed,
            checkCancellation: checkCancellation)
        // `updatedOrder` has every ID once if the order before did.
        snapshot = MediaIDSnapshot(population: population, checkedItemIDs: order)
        if afterIndexing, !notShown.isEmpty { needsBalancing = true }
        return true
    }
}

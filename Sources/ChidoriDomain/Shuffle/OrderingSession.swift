/// One established order of a population: shuffled (decision 0019, section 6) or
/// sorted (decision 0022).
///
/// It is a value: whoever shows it keeps the order it has, even while a newer
/// version of the session is being worked out. Copying it doesn't copy the IDs,
/// because Swift's arrays share their memory until one of them changes.
public struct OrderingSession: Sendable {
    /// What the order follows from. Only a shuffled one has a seed.
    public enum Order: Hashable, Sendable {
        case shuffled(ShuffleConfiguration, seed: ShuffleSeed)
        case sorted(StoredSortOrder)
    }

    public let order: Order
    /// The order that the grid and filmstrip show.
    public private(set) var snapshot: MediaIDSnapshot
    /// The highest item ID in the catalog when it was last read. Reading only
    /// what is above it finds the items added since.
    public private(set) var lastItemID: Int64
    /// How many items at the start of the order aren't new. All others follow after them,
    /// because new items only ever come at the end.
    private var settledCount: Int

    /// How much of an order must be new to balance it again. Up to half of it, the photos
    /// that the user has seen in their places are at least as many as the new ones, and all
    /// of them would move. Above that, most of the order only follows the order of indexing.
    /// It also means that the order has more than doubled each time, so not even a job that is
    /// paused again and again balances it often.
    private static let largestShareOfNewItems = 0.5

    /// Whether most of a shuffled order is new: added by indexing since the order was made or
    /// `settle` was called. What a rescan finds isn't new. A sorted order has nothing to balance.
    public var needsBalancing: Bool {
        let newCount = snapshot.count - settledCount
        return configuration != nil && Double(newCount) > Double(snapshot.count) * Self.largestShareOfNewItems
    }

    public var population: Population { snapshot.population }

    /// How the population is shuffled, or nil if it is sorted.
    public var configuration: ShuffleConfiguration? {
        if case let .shuffled(configuration, _) = order { configuration } else { nil }
    }

    /// The seed of the shuffle, or nil if the population is sorted. It is the app's, not
    /// the one that the folder or smart collection is shuffled with.
    public var seed: ShuffleSeed? {
        if case let .shuffled(_, seed) = order { seed } else { nil }
    }

    /// The seed that the items are shuffled with, also those that arrive later.
    private var sourceSeed: ShuffleSeed? { seed?.derived(for: population.source) }

    /// Shuffles a population. The same folder or collection, items, configuration and seed
    /// always give the same order.
    ///
    /// - Parameter seed: The app's. The order follows from it and the population's source.
    /// - Throws: `ShuffleError`, or what `checkCancellation` throws.
    public init(
        of population: Population,
        read: PopulationInput,
        configuration: ShuffleConfiguration,
        seed: ShuffleSeed,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws {
        let itemIDs = try Shuffle.order(
            of: read.input, by: configuration, seed: seed.derived(for: population.source),
            checkCancellation: checkCancellation)
        try checkCancellation()
        order = .shuffled(configuration, seed: seed)
        // `ShuffleInput` refuses repeated IDs, and a shuffle has each exactly once.
        snapshot = MediaIDSnapshot(population: population, checkedItemIDs: itemIDs)
        settledCount = itemIDs.count
        lastItemID = read.lastItemID
    }

    /// Takes over a population that the catalog has sorted.
    public init(of population: Population, read: PopulationItemIDs, sortedBy order: StoredSortOrder) {
        self.order = .sorted(order)
        // The catalog reads each item once and refuses impossible IDs.
        snapshot = MediaIDSnapshot(population: population, checkedItemIDs: read.itemIDs)
        settledCount = read.itemIDs.count
        lastItemID = read.lastItemID
    }

    /// Adds the items that are newer than `lastItemID` at the end.
    ///
    /// This doesn't look at the items already there, so it is quick enough to run
    /// several times per second while photos are being indexed. It can't notice
    /// items that left, or came in from another folder with an older ID;
    /// `match(_:afterIndexing:)` does.
    ///
    /// Where new items belong in a sorted order can't be told from their IDs. So it
    /// stays as it is, and so does `lastItemID`: they still count as new until
    /// `match(_:afterIndexing:)` takes them in, however long that takes.
    ///
    /// - Returns: Whether the order changed.
    public mutating func append(
        _ newer: PopulationItemIDs,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> Bool {
        if !newer.itemIDs.isEmpty {
            guard let sourceSeed else { return false }
            let arrivals = try Shuffle.arrivals(
                newer.itemIDs, seed: sourceSeed, checkCancellation: checkCancellation)
            snapshot = try snapshot.appending(arrivals)
        }
        lastItemID = max(lastItemID, newer.lastItemID)
        return !newer.itemIDs.isEmpty
    }

    /// From now on, no item counts as new. Call it when indexing has ended and the order stays:
    /// the user has seen the items in their places by then. Otherwise those of several jobs
    /// would add up, and a job that finds a single photo could make all of them move.
    public mutating func settle() {
        settledCount = snapshot.count
    }

    /// Compares the order with everything the population has now: items that left
    /// disappear, new ones follow at the end, and all others stay in order. A sorted
    /// order becomes the one that was read, so its items can also change places.
    ///
    /// - Parameters:
    ///   - all: For a sorted order, sorted in the same way. For a shuffled one, it
    ///     doesn't matter how.
    ///   - afterIndexing: Whether new items were added by indexing.
    /// - Returns: Whether the order changed.
    public mutating func match(
        _ all: PopulationItemIDs,
        afterIndexing: Bool,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> Bool {
        guard let sourceSeed else {
            lastItemID = max(lastItemID, all.lastItemID)
            // Equal arrays have the same items in the same places, so no `Set` of
            // millions of IDs is needed.
            guard all.itemIDs != snapshot.itemIDs else { return false }
            snapshot = MediaIDSnapshot(population: population, checkedItemIDs: all.itemIDs)
            return true
        }
        var cancellation = CancellationCheck(checkCancellation)
        var notShown = Set<Int64>(minimumCapacity: all.itemIDs.count)
        for id in all.itemIDs {
            try cancellation.step()
            notShown.insert(id)
        }
        var gone = Set<Int64>()
        var settledGoneCount = 0
        for (index, id) in snapshot.itemIDs.enumerated() {
            try cancellation.step()
            // `remove` returns nil if the set doesn't have the ID.
            if notShown.remove(id) == nil {
                gone.insert(id)
                if index < settledCount { settledGoneCount += 1 }
            }
        }

        lastItemID = max(lastItemID, all.lastItemID)
        guard !gone.isEmpty || !notShown.isEmpty else { return false }
        let itemIDs = try Shuffle.updatedOrder(
            snapshot.itemIDs, removing: gone, adding: Array(notShown), seed: sourceSeed,
            checkCancellation: checkCancellation)
        let hadNewItems = settledCount < snapshot.count
        // `updatedOrder` has every ID once if the order before did.
        snapshot = MediaIDSnapshot(population: population, checkedItemIDs: itemIDs)
        if afterIndexing || hadNewItems {
            // After new items, those of a rescan can't be told apart anymore. That only happens
            // if balancing failed when indexing ended.
            settledCount -= settledGoneCount
        } else {
            settle()
        }
        return true
    }
}

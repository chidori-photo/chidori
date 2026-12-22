extension Shuffle {
    /// The order of a view that is already open, after items were added or removed.
    ///
    /// Photos must not jump while someone looks at them, so nothing is shuffled
    /// again: removed items disappear, all others keep their order, and added ones
    /// follow at the end, shuffled among themselves.
    ///
    /// - Parameters:
    ///   - established: The order shown now, each item once.
    ///   - removed: Items that left the population. An item whose file goes missing
    ///     hasn't left it, so it keeps its place. IDs that aren't in the order are
    ///     ignored.
    ///   - added: Items that are new in the population, in any order. One that is
    ///     already in the order keeps its place, unless it is also in `removed`:
    ///     then it left and came back, and follows at the end like a new one.
    ///   - seed: The seed of the established order.
    ///   - checkCancellation: As for `order(of:by:seed:checkCancellation:)`. It is
    ///     the only thing that throws.
    public static func updatedOrder(
        _ established: [Int64],
        removing removed: Set<Int64>,
        adding added: [Int64],
        seed: ShuffleSeed,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> [Int64] {
        var cancellation = CancellationCheck(checkCancellation)
        var arrivals = Set(added)
        // Most items aren't affected, and one lookup is enough to tell.
        let changed = removed.union(added)
        let kept = try established.filter { item in
            try cancellation.step()
            guard changed.contains(item) else { return true }
            guard !removed.contains(item) else { return false }
            arrivals.remove(item)
            return true
        }

        // The order of a `Set` is different in every launch, but `arrivals` sorts.
        return kept + (try Self.arrivals(
            Array(arrivals), seed: seed, checkCancellation: checkCancellation))
    }

    /// New items in the order in which they follow at the end of an open view.
    ///
    /// - Parameter itemIDs: Each ID once, in any order.
    static func arrivals(
        _ itemIDs: [Int64],
        seed: ShuffleSeed,
        checkCancellation: @escaping () throws -> Void
    ) throws -> [Int64] {
        var cancellation = CancellationCheck(checkCancellation)
        var order = try cancellation.sorted(itemIDs)
        // Numbers from all IDs of the batch, so another batch has another pattern
        // even if it has the same size and first item. Only exactly the same items
        // are shuffled the same way again.
        var random = seed.generator(for: .arrivals, itemIDs: order)
        try random.shuffle(&order, in: order.indices, cancellation: &cancellation)
        return order
    }
}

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
        let kept = try established.filter { item in
            try cancellation.step()
            return !removed.contains(item)
        }
        var arrivals = Set(added).subtracting(kept).sorted()
        guard let first = arrivals.first else { return kept }
        var random = seed.generator(for: .arrivals, itemID: first)
        try random.shuffle(&arrivals, in: arrivals.indices, cancellation: &cancellation)
        return kept + arrivals
    }
}

extension Shuffle {
    /// The order of a view that is already open, after its population changed.
    ///
    /// Photos must not jump while someone looks at them, so nothing is shuffled
    /// again: items that left the population disappear, all others keep their
    /// order, and new ones follow at the end, shuffled among themselves.
    ///
    /// - Parameters:
    ///   - established: The order shown now, each item once.
    ///   - population: All items the view should show now. That includes missing
    ///     ones, so an item keeps its place when its file goes missing. A `Set`
    ///     can't hold an item twice; its own order is random and never used.
    ///   - seed: The seed of the established order.
    ///   - checkCancellation: As for `order(of:by:seed:checkCancellation:)`. It is
    ///     the only thing that throws.
    public static func updatedOrder(
        _ established: [Int64],
        population: Set<Int64>,
        seed: ShuffleSeed,
        checkCancellation: @escaping () throws -> Void = {}
    ) throws -> [Int64] {
        var cancellation = CancellationCheck(checkCancellation)
        let kept = try established.filter { item in
            try cancellation.step()
            return population.contains(item)
        }
        // The usual case while nothing is new; `Set(kept)` would cost much more.
        guard kept.count < population.count else { return kept }

        var arrivals = population.subtracting(kept).sorted()
        // The catalog never gives out an ID twice, so the first one is different
        // for each batch, and no two batches are shuffled by the same pattern.
        var random = seed.generator(for: .arrivals, itemID: arrivals[0])
        try random.shuffle(&arrivals, in: arrivals.indices, cancellation: &cancellation)
        return kept + arrivals
    }
}

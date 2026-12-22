/// The rule for items that belong to several groups at once, as they will with
/// keywords and collections: each counts for exactly one of them.
public enum ExclusiveAssignment {
    /// Chooses one of an item's groups at random.
    ///
    /// The choice depends only on the item, its groups and the seed. The order of
    /// `groups`, repeated ones and other items don't matter.
    ///
    /// - Returns: `.withoutValue` if the item has no group.
    public static func group(
        of itemID: Int64,
        among groups: [ShuffleGroupKey],
        seed: ShuffleSeed
    ) -> ShuffleGroupKey {
        var choices: [ShuffleGroupKey] = []
        for group in groups.sorted() where group != choices.last {
            choices.append(group)
        }
        guard !choices.isEmpty else {
            return .withoutValue
        }
        var random = seed.generator(for: .groupChoice, itemIDs: [itemID])
        return choices[Int(random.number(below: UInt64(choices.count)))]
    }
}

/// The swaps of matching since the catalog was opened: two items that exchanged
/// their photos (decision 0017), in order.
///
/// Whoever knows an item only by its ID can't see that it stands for another photo
/// now. So a reader notes `number` before it reads a list of IDs, and later asks
/// which items were swapped after that.
public struct MediaItemSwaps: Equatable, Sendable {
    private struct Swap: Equatable {
        let oldItemID: Int64
        let provisionalItemID: Int64
    }

    private var swaps: [Swap] = []
    /// How many swaps every reader of the catalog sees by now. One that is just
    /// being saved doesn't count yet, but `partners(after:)` has it already. So a
    /// reader can take a swap for later than it was, but never miss one.
    public private(set) var number = 0

    public init() {}

    /// Notes a swap before it is saved.
    public mutating func begin(oldItemID: Int64, provisionalItemID: Int64) {
        swaps.append(Swap(oldItemID: oldItemID, provisionalItemID: provisionalItemID))
    }

    /// The swap that began was saved, or not.
    public mutating func end(isSaved: Bool) {
        if isSaved {
            number = swaps.count
        } else {
            swaps.removeLast()
        }
    }

    /// The items swapped after `number`, each with the one that has its photo.
    public func partners(after number: Int) -> [Int64: Int64] {
        var partners: [Int64: Int64] = [:]
        for swap in swaps.dropFirst(number) {
            partners[swap.oldItemID] = swap.provisionalItemID
            partners[swap.provisionalItemID] = swap.oldItemID
        }
        return partners
    }
}

/// The selected photos and videos. One of them is active, as in Lightroom Classic:
/// Loupe view, the details and everything else that shows a single photo use it.
///
/// It holds only IDs, so all photos of a view can be selected before any of their
/// details are loaded. There is an active one exactly when something is selected.
public struct MediaSelection: Equatable, Sendable {
    public private(set) var itemIDs: Set<Int64>
    public private(set) var activeID: Int64?
    /// Where the range ends that starts at the active one. Extending the selection
    /// again moves this end, so a range can also get shorter.
    public private(set) var rangeEndID: Int64?

    public var count: Int { itemIDs.count }
    public var isEmpty: Bool { itemIDs.isEmpty }

    /// One selected item, or none.
    public init(_ itemID: Int64? = nil) {
        itemIDs = itemID.map { [$0] } ?? []
        activeID = itemID
    }

    /// Several selected items, among them the active one.
    public init(_ itemIDs: Set<Int64>, activeID: Int64) {
        self.itemIDs = itemIDs.union([activeID])
        self.activeID = activeID
    }

    public func contains(_ itemID: Int64) -> Bool {
        itemIDs.contains(itemID)
    }

    /// What a click does. One of the selected items becomes the active one, and the
    /// others stay selected. Any other item replaces the selection.
    public mutating func choose(_ itemID: Int64) {
        guard contains(itemID) else {
            self = MediaSelection(itemID)
            return
        }
        activeID = itemID
        rangeEndID = nil
    }

    /// Adds an item or removes it. The active one stays the same, unless it is the
    /// one removed: then the nearest selected one in `order` follows it.
    public mutating func toggle(_ itemID: Int64, in order: [Int64]) {
        rangeEndID = nil
        if itemIDs.remove(itemID) == nil {
            itemIDs.insert(itemID)
            activeID = activeID ?? itemID
        } else if activeID == itemID {
            activeID = nearest(to: itemID, in: order)
        }
    }

    /// Selects everything from the active item to this one. What was selected
    /// elsewhere stays, but an earlier range from the active item is replaced.
    public mutating func extend(to itemID: Int64, in order: [Int64]) {
        guard let activeID, let start = order.firstIndex(of: activeID),
              let end = order.firstIndex(of: itemID) else {
            self = MediaSelection(itemID)
            return
        }
        let oldEnd = rangeEndID.flatMap { order.firstIndex(of: $0) } ?? start
        let old = min(start, oldEnd)...max(start, oldEnd)
        let new = min(start, end)...max(start, end)
        // Changes only what differs. Each press of an arrow key ends up here, and
        // the range can have a million items.
        for index in old where !new.contains(index) {
            itemIDs.remove(order[index])
        }
        for index in new where !old.contains(index) {
            itemIDs.insert(order[index])
        }
        rangeEndID = itemID
    }

    /// Selects everything in `order`. Without an active item, `candidate` becomes it.
    public mutating func selectAll(in order: [Int64], activating candidate: Int64? = nil) {
        guard let first = order.first else {
            self = MediaSelection()
            return
        }
        itemIDs = Set(order)
        rangeEndID = nil
        activeID = [activeID, candidate].compactMap { $0 }.first(where: contains) ?? first
    }

    /// The items after and before the active one. Nil where the order ends.
    ///
    /// - Parameter withinSelection: Skips what isn't selected.
    public func neighbors(
        in order: [Int64], withinSelection: Bool
    ) -> (next: Int64?, previous: Int64?) {
        guard let activeID, let index = order.firstIndex(of: activeID) else {
            return (nil, nil)
        }
        func isWanted(_ itemID: Int64) -> Bool { !withinSelection || contains(itemID) }
        return (
            order[(index + 1)...].first(where: isWanted),
            order[..<index].last(where: isWanted)
        )
    }

    /// Lets the next range start anew, because the items have another order now.
    public mutating func endRange() {
        rangeEndID = nil
    }

    /// Drops the items that are no longer in the view, and returns them.
    ///
    /// With a million items selected, two costs remain: a lookup for each item of
    /// `newOrder` until all selected ones are found, and a new set of those that are gone.
    /// With few selected, comparing the numbers is faster than looking them up (`fewItems`).
    ///
    /// - Parameter replacements: The items that took the place of others. One that is
    ///   in the view is selected instead of the one that is gone.
    @discardableResult
    public mutating func follow(
        from oldOrder: [Int64], to newOrder: [Int64], replacements: [Int64: Int64] = [:]
    ) -> Set<Int64> {
        let gone = Self.items(itemIDs, missingFrom: newOrder)
        guard !gone.isEmpty else {
            return []
        }
        // Through the replacements, which are few, and not through all that is gone.
        let candidates = Set(replacements.lazy.filter { gone.contains($0.key) }.map(\.value))
        let arrived = candidates.subtracting(Self.items(candidates, missingFrom: newOrder))
        func replacement(of itemID: Int64) -> Int64? {
            replacements[itemID].flatMap { arrived.contains($0) ? $0 : nil }
        }
        // The same result either way, with fewer steps.
        if newOrder.count < gone.count {
            itemIDs.formIntersection(newOrder)
        } else {
            itemIDs.subtract(gone)
        }
        itemIDs.formUnion(arrived)
        if let end = rangeEndID, gone.contains(end) {
            rangeEndID = replacement(of: end)
        }
        if let active = activeID, gone.contains(active) {
            activeID = replacement(of: active) ?? nearest(to: active, in: oldOrder)
                ?? firstSelected(in: newOrder)
            rangeEndID = nil
        }
        return gone
    }

    /// Drops the items that are no longer in the view, as `follow` does. If none is left, the
    /// next item after the active one is selected, or else the last one before it.
    ///
    /// - Parameters:
    ///   - all: Tells where the active item was. Nothing is selected if it doesn't have it.
    ///   - kept: Those of `all` that are in the view now, in the same order. Only asked for if
    ///     another item is active then, because finding them can take long.
    /// - Returns: The item of `kept` nearest to the one that isn't active anymore, whether or
    ///   not it is selected now.
    @discardableResult
    public mutating func goOn(
        from oldOrder: [Int64], to newOrder: [Int64], in all: MediaIDSnapshot, keeping kept: () -> MediaIDSnapshot,
        replacements: [Int64: Int64] = [:]
    ) -> Int64? {
        let before = activeID
        follow(from: oldOrder, to: newOrder, replacements: replacements)
        guard let before, activeID != before else {
            return nil
        }
        let nearest = all.nearest(to: before, in: kept())
        if isEmpty {
            self = MediaSelection(nearest)
        }
        return nearest
    }

    /// Drops these items. If the active one is among them, the nearest selected one
    /// in `order` follows it.
    public mutating func remove(_ gone: Set<Int64>, in order: [Int64]) {
        itemIDs.subtract(gone)
        if let end = rangeEndID, gone.contains(end) {
            rangeEndID = nil
        }
        if let active = activeID, gone.contains(active) {
            activeID = nearest(to: active, in: order)
            rangeEndID = nil
        }
    }

    /// The next selected item after this one, or else the last one before it.
    private func nearest(to itemID: Int64, in order: [Int64]) -> Int64? {
        guard !isEmpty, let index = order.firstIndex(of: itemID) else {
            return nil
        }
        return firstSelected(in: order[index...]) ?? firstSelected(in: order[..<index].reversed())
    }

    /// Up to so many items are compared with each one of an order. More are looked up
    /// in their set, which takes about the same time however many there are.
    ///
    /// Measured in a release build with the selected ones at the end of 3,500,000 IDs:
    /// comparing takes 0.8 ms for each selected one, so 26 ms for 32 of them, and
    /// looking up takes 30 ms for one and 37 to 53 ms for more. Both are equal at
    /// about 50. The limit is lower, so that comparing is never the slower way.
    private static let fewItems = 32

    /// Those of `itemIDs` that aren't in `order`.
    private static func items(_ itemIDs: Set<Int64>, missingFrom order: [Int64]) -> Set<Int64> {
        // Either way stops as soon as all are found.
        itemIDs.count <= fewItems
            ? itemIDs.filter { !order.contains($0) } : itemIDs.subtracting(order)
    }

    /// The first of these items that is selected.
    private func firstSelected(in items: some Sequence<Int64>) -> Int64? {
        guard !isEmpty else {
            return nil
        }
        guard count <= Self.fewItems else {
            return items.first(where: contains)
        }
        let selected = Array(itemIDs)
        return items.first { selected.contains($0) }
    }
}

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
    ///
    /// - Parameter replacements: The items that took the place of others. One that is
    ///   in the view is selected instead of the one that is gone.
    @discardableResult
    public mutating func follow(
        from oldOrder: [Int64], to newOrder: [Int64], replacements: [Int64: Int64] = [:]
    ) -> Set<Int64> {
        // Stops as soon as all are found, so one selected photo costs little.
        let gone = itemIDs.subtracting(newOrder)
        guard !gone.isEmpty else {
            return []
        }
        // Through the replacements, which are few, and not through all that is gone.
        let candidates = Set(replacements.lazy.filter { gone.contains($0.key) }.map(\.value))
        let arrived = candidates.isEmpty ? [] : candidates.intersection(newOrder)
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
                ?? newOrder.first(where: contains)
            rangeEndID = nil
        }
        return gone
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
        return order[index...].first(where: contains) ?? order[..<index].last(where: contains)
    }
}

/// The selected photos and videos, and the active one of them.
///
/// Stub: it can only hold one.
public struct MediaSelection: Equatable, Sendable {
    public private(set) var itemIDs: Set<Int64>
    public private(set) var activeID: Int64?

    public var count: Int { itemIDs.count }
    public var isEmpty: Bool { itemIDs.isEmpty }

    public init(_ itemID: Int64? = nil) {
        itemIDs = itemID.map { [$0] } ?? []
        activeID = itemID
    }

    public init(_ itemIDs: Set<Int64>, activeID: Int64) {
        self.init(activeID)
    }

    public func contains(_ itemID: Int64) -> Bool { itemIDs.contains(itemID) }
    public mutating func choose(_ itemID: Int64) { self = MediaSelection(itemID) }
    public mutating func toggle(_ itemID: Int64, in order: [Int64]) { self = MediaSelection(itemID) }
    public mutating func extend(to itemID: Int64, in order: [Int64]) { self = MediaSelection(itemID) }
    public mutating func selectAll(in order: [Int64], activating candidate: Int64? = nil) {}
    public mutating func endRange() {}

    @discardableResult
    public mutating func follow(
        from oldOrder: [Int64], to newOrder: [Int64], replacements: [Int64: Int64] = [:]
    ) -> Set<Int64> { [] }
}

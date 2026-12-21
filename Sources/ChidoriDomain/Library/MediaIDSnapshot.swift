import Foundation

/// Immutable ordered list of media item IDs that a grid or filmstrip renders.
///
/// Snapshots carry item identity only, never model objects, so even a huge
/// folder stays a flat array of 64-bit IDs. Construction rejects a non-positive
/// folder ID and non-positive or duplicate item IDs.
public struct MediaIDSnapshot: Hashable, Sendable {
    public let folderID: Int64
    public let itemIDs: [Int64]

    public init(folderID: Int64, itemIDs: [Int64]) throws {
        guard folderID > 0 else {
            throw CatalogError.invalidIDSnapshot
        }
        var seen = Set<Int64>()
        seen.reserveCapacity(itemIDs.count)
        for id in itemIDs {
            guard id > 0, seen.insert(id).inserted else {
                throw CatalogError.invalidIDSnapshot
            }
        }
        self.folderID = folderID
        self.itemIDs = itemIDs
    }

    public var count: Int { itemIDs.count }
    public var isEmpty: Bool { itemIDs.isEmpty }

    public subscript(index: Int) -> Int64 {
        itemIDs[index]
    }
}

import Foundation

/// Immutable ordered list of media item IDs that a grid or filmstrip renders.
public struct MediaIDSnapshot: Hashable, Sendable {
    public let folderID: Int64
    public let itemIDs: [Int64]

    public init(folderID: Int64, itemIDs: [Int64]) throws {
        self.folderID = folderID
        self.itemIDs = itemIDs
    }

    public var count: Int { itemIDs.count }
    public var isEmpty: Bool { itemIDs.isEmpty }
    public subscript(index: Int) -> Int64 { itemIDs[index] }
}

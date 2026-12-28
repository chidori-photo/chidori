import Foundation

/// Immutable ordered list of media item IDs that a grid or filmstrip renders.
///
/// Snapshots carry item identity only, never model objects, so even a huge
/// folder stays a flat array of 64-bit IDs. Construction rejects a non-positive
/// folder or collection ID and non-positive or duplicate item IDs.
public struct MediaIDSnapshot: Hashable, Sendable {
    /// The folder the items are from, and whether those of its subfolders are
    /// included, or the smart collection.
    public let population: Population
    public let itemIDs: [Int64]

    /// A snapshot of the items directly in one folder.
    public init(folderID: Int64, itemIDs: [Int64]) throws {
        try self.init(population: Population(folderID: folderID), itemIDs: itemIDs)
    }

    public init(population: Population, itemIDs: [Int64]) throws {
        let sourceID = switch population.source {
        case .folder(let id), .collection(let id): id
        }
        guard sourceID > 0 else {
            throw CatalogError.invalidIDSnapshot
        }
        var seen = Set<Int64>()
        seen.reserveCapacity(itemIDs.count)
        for id in itemIDs {
            guard id > 0, seen.insert(id).inserted else {
                throw CatalogError.invalidIDSnapshot
            }
        }
        self.population = population
        self.itemIDs = itemIDs
    }

    /// Only for IDs that are known to be positive and unique, because checking
    /// millions of them takes about as long as shuffling them.
    init(population: Population, checkedItemIDs: [Int64]) {
        self.population = population
        itemIDs = checkedItemIDs
    }

    /// This snapshot with newer items at the end.
    ///
    /// Catalog IDs only go up, so each new one must be higher than all that are
    /// here. That proves that none is repeated without looking up millions of IDs
    /// again, several times per second while photos are being indexed.
    public func appending(_ newItemIDs: [Int64]) throws -> MediaIDSnapshot {
        let highest = itemIDs.max() ?? 0
        guard newItemIDs.allSatisfy({ $0 > highest }),
              Set(newItemIDs).count == newItemIDs.count else {
            throw CatalogError.invalidIDSnapshot
        }
        return MediaIDSnapshot(population: population, checkedItemIDs: itemIDs + newItemIDs)
    }

    /// This snapshot with only the given items, in the same order. IDs that it doesn't
    /// have are ignored.
    public func keeping(_ kept: Set<Int64>) -> MediaIDSnapshot {
        MediaIDSnapshot(population: population, checkedItemIDs: itemIDs.filter(kept.contains))
    }

    /// What a filtered view shows after a refresh. This snapshot has all items that the view would
    /// have without the filter.
    ///
    /// What is in view stays, also if it no longer fits, and what was hidden stays hidden. Only
    /// items that are new here are shown because they fit. So nothing comes or goes because of a
    /// change to its label, rating or keywords.
    ///
    /// - Parameters:
    ///   - shown: What is in view.
    ///   - known: All items that `shown` was chosen from.
    ///   - found: Those of this snapshot that fit now, in its order.
    ///   - replacements: Items that stand for the photo of another one since. They take its place.
    public func keepingInView(
        _ shown: MediaIDSnapshot, of known: MediaIDSnapshot, addingNew found: MediaIDSnapshot,
        replacements: [Int64: Int64] = [:]
    ) -> MediaIDSnapshot {
        if replacements.isEmpty, known.itemIDs == itemIDs {
            return shown
        }
        var kept = Set(shown.itemIDs)
        for (old, new) in replacements where kept.contains(old) {
            kept.insert(new)
        }
        let knownIDs = Set(known.itemIDs)
        kept.formUnion(found.itemIDs.lazy.filter { !knownIDs.contains($0) })
        return keeping(kept)
    }

    /// The item of `kept` that is where this one was: the item itself if it was kept, or
    /// else the next one after it, or the last one before it. Nil if this snapshot
    /// doesn't have the item, or if nothing was kept.
    ///
    /// - Parameter kept: Made of this snapshot by `keeping(_:)`, so both have the same
    ///   order. That is why one pass is enough, without looking up any ID.
    public func nearest(to itemID: Int64, in kept: MediaIDSnapshot) -> Int64? {
        guard let index = itemIDs.firstIndex(of: itemID) else {
            return nil
        }
        // How many of the kept ones come before the item.
        var position = 0
        for id in itemIDs[..<index] where position < kept.count && kept[position] == id {
            position += 1
        }
        return position < kept.count ? kept[position] : kept.itemIDs.last
    }

    public var count: Int { itemIDs.count }
    public var isEmpty: Bool { itemIDs.isEmpty }

    public subscript(index: Int) -> Int64 {
        itemIDs[index]
    }
}

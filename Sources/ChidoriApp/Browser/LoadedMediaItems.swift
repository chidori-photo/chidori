import Observation
import ChidoriDomain

/// The details of the open folder's photos and videos that are in memory, by ID.
///
/// The model, the grid and the filmstrip share this one object. That is why it
/// is a class: a struct would be copied for each of them. The order of the folder
/// isn't known here; it is in the folder's `MediaIDSnapshot`.
///
/// `@Observable` lets SwiftUI notice changes. Only `changeCount` is watched, not
/// the dictionary: a view that reads any item is updated after any change, which
/// costs the same for ten items as for a hundred thousand.
@MainActor
@Observable
final class LoadedMediaItems {
    private struct Entry {
        var item: MediaItem
        /// The refresh after which the item was read.
        var refresh: Int
    }

    @ObservationIgnored private var entries: [Int64: Entry] = [:]
    /// The items that `release` looks through. Every loaded one is here or in `setAside`,
    /// or in both if it was used after it was set aside.
    @ObservationIgnored private var recency = RecencyList()
    /// Selected items that `release` came across. They stay out of its way until the
    /// selection changes, or it would pass up to 100,000 of them for each page.
    @ObservationIgnored private var setAside = RecencyList()
    /// The selection that `setAside` belongs to.
    @ObservationIgnored private var selectionRevision = 0
    @ObservationIgnored private var refresh = 0
    /// Items that were read, but are in another folder than those of the view.
    @ObservationIgnored private var elsewhere: Set<Int64> = []
    /// Goes up with every change to what the items show.
    private(set) var changeCount = 0

    init(_ items: [MediaItem] = []) {
        for item in items {
            insert(item)
        }
    }

    var count: Int { entries.count }

    subscript(id: Int64) -> MediaItem? {
        // `@Observable` generates `access`. It tells SwiftUI that the view that
        // is being built depends on this property.
        access(keyPath: \.changeCount)
        return entries[id]?.item
    }

    /// Those of `ids` whose items are loaded.
    func loadedIDs(among ids: Set<Int64>) -> Set<Int64> {
        entries.keys(among: ids)
    }

    func summary(of ids: Set<Int64>) -> PhotoSummary {
        var summary = PhotoSummary()
        for id in ids {
            guard let item = entries[id]?.item else {
                summary.isComplete = false
                continue
            }
            summary.labels.insert(item.colorLabel)
            if item.countsForRatings { summary.ratings.insert(item.rating) }
            summary.countWithoutKeywords += item.canGetKeywords ? 0 : 1
        }
        return summary
    }

    /// Whether the item has to be read from the catalog: it isn't loaded, or was
    /// loaded before the last refresh and may have changed since.
    func needsReading(_ id: Int64) -> Bool {
        entries[id]?.refresh != refresh
    }

    /// Adds an item that was just read, or replaces its details. Returns the
    /// item it replaced.
    @discardableResult
    func insert(_ item: MediaItem) -> MediaItem? {
        recency.use(item.id)
        let old = entries.updateValue(Entry(item: item, refresh: refresh), forKey: item.id)?.item
        if old != item {
            changeCount += 1
        }
        return old
    }

    /// Adds older details of an item, which stay only until it is read. Does nothing if it is
    /// loaded.
    func insertUntilRead(_ item: MediaItem) {
        if entries[item.id] == nil {
            insert(item)
            entries[item.id]?.refresh = refresh - 1
        }
    }

    func remove(_ id: Int64) {
        recency.remove(id)
        setAside.remove(id)
        if entries.removeValue(forKey: id) != nil {
            changeCount += 1
        }
    }

    /// Notes that the item is shown now, so it is released later than others.
    func noteUse(of id: Int64) {
        if entries[id] != nil {
            recency.use(id)
        }
    }

    /// Notes that the catalog may have newer details of every item. They stay
    /// until they are read again.
    func markAllOutdated() {
        refresh += 1
    }

    /// The same for a few items.
    func markOutdated(_ ids: [Int64]) {
        for id in ids {
            entries[id]?.refresh = refresh - 1
        }
    }

    /// Remembers items that were read but don't belong to the view. They can come back.
    func noteElsewhere(_ ids: Set<Int64>) {
        elsewhere.formUnion(ids)
    }

    /// Returns and forgets them.
    func takeItemsElsewhere() -> Set<Int64> {
        defer { elsewhere = [] }
        return elsewhere
    }

    /// Releases the items that weren't used for the longest time until at most
    /// `limit` are left, but none of `kept` and no selected one. Returns the released IDs.
    ///
    /// - Parameters:
    ///   - kept: A few items that stay. They can be others each time.
    ///   - selectionRevision: Another number whenever `isSelected` may answer differently.
    func release(
        downTo limit: Int, keeping kept: Set<Int64>, selectionRevision: Int, isSelected: (Int64) -> Bool
    ) -> [Int64] {
        if self.selectionRevision != selectionRevision {
            self.selectionRevision = selectionRevision
            // The items set aside come first again, before those just read. Moving the
            // others behind them is quicker, because they are few.
            while let id = recency.removeOldest(keeping: []) {
                setAside.use(id)
            }
            // Exchanges the two lists without copying them.
            swap(&recency, &setAside)
        }
        var released: [Int64] = []
        while entries.count > limit, let id = recency.removeOldest(keeping: kept) {
            if isSelected(id) {
                setAside.use(id)
                continue
            }
            entries.removeValue(forKey: id)
            released.append(id)
        }
        if !released.isEmpty {
            changeCount += 1
        }
        return released
    }
}

/// What a menu says about many items, found out in one pass through them.
struct PhotoSummary {
    /// The different labels of those that are loaded, where nil stands for no label.
    var labels: Set<Label?> = []
    /// Their different ratings, without those of files that can't get one and have none.
    var ratings: Set<Rating> = []
    /// How many of those can't get keywords.
    var countWithoutKeywords = 0
    /// Whether all of them are loaded.
    var isComplete = true
}

extension Dictionary {
    /// The keys that are also in `wanted`. Goes through the smaller of the two, because
    /// one can have a few entries and the other a million.
    func keys(among wanted: Set<Key>) -> Set<Key> {
        wanted.count < count
            ? wanted.filter { self[$0] != nil }
            // `lazy` passes on one key at a time instead of building an array first.
            : Set(keys.lazy.filter(wanted.contains))
    }
}

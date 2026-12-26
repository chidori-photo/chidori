import Foundation

/// How many new photos are above the ones in view. The grid leaves those where they are, so
/// nobody would notice the others.
///
/// A photo is new if chidori found it after the folder, order or filter was opened. Its ID
/// tells: the catalog gives each photo a higher one than all before, and never uses one again
/// (`AUTOINCREMENT`). So a photo that comes back, or that chidori recognizes after a move,
/// isn't new. A new photo that the user sees is no news anymore.
///
/// After each refresh, one pass over all IDs finds the places of the new photos. With
/// 3,500,000 IDs, that takes 1 to 2.5 ms, and less than 5 ms if 500,000 are new and scattered
/// among the others. So it can run on the main thread. While the user scrolls, a binary search in
/// these places is enough.
struct NewPhotosAbove {
    private(set) var count = 0
    /// The highest ID that the grid had when the view opened. All photos up to it are old. Nil
    /// until then.
    private var first: Int64?
    /// The highest ID that chidori has found so far, also of photos that the filter hides.
    /// After the next refresh, only photos after it can be news, besides those that are
    /// `unseen`.
    private var highest: Int64 = 0
    /// One bit for each ID from `first` on. It is set if the photo is new and the user hasn't
    /// seen it. Building a `Set` of 500,000 IDs would take 80 ms.
    private var unseen: [UInt64] = []
    /// The photos in the grid, and where those that are `unseen` are among them, in ascending order.
    private var itemIDs: [Int64] = []
    private var places: [Int] = []
    /// Where the user has been among these photos last. Nil until they are in view.
    private var topmost: Int?

    /// Whether it matters what the user sees. Without new photos, scrolling costs nothing.
    var hasNews: Bool { count > 0 || !places.isEmpty }

    /// The grid shows these photos now. The first ones aren't new: they are there when the view
    /// opens. The number stays until `see` says where the user is.
    ///
    /// - Parameter highestOfAll: The highest ID among those that the filter hides, too.
    mutating func show(_ itemIDs: [Int64], highestOfAll: Int64) {
        defer { highest = max(highest, first ?? 0, highestOfAll) }
        guard let first else {
            self.itemIDs = itemIDs
            first = itemIDs.max() ?? 0
            return
        }
        // What is the same as before needs no second look.
        let common = min(itemIDs.count, self.itemIDs.count)
        var start = 0
        while start < common, itemIDs[start] == self.itemIDs[start] {
            start += 1
        }
        guard start < max(itemIDs.count, self.itemIDs.count) else {
            return
        }
        self.itemIDs = itemIDs
        topmost = nil
        let newest = max(highest, itemIDs[start...].max() ?? 0)
        unseen.append(contentsOf: repeatElement(0, count: max(0, Int(newest - first) / 64 + 1 - unseen.count)))
        let (highest, unseen) = (highest, unseen)
        let kept = places[..<firstPlace(from: start)]
        places = Array(unsafeUninitializedCapacity: kept.count + itemIDs.count - start) { places, count in
            count = places.initialize(fromContentsOf: kept)
            // Most often, none of 64 photos is new, and comparing them all at once is fast.
            for block in stride(from: start, to: itemIDs.count, by: 64) {
                let block = block..<min(block + 64, itemIDs.count)
                var highestInBlock = first
                for index in block {
                    highestInBlock = max(highestInBlock, itemIDs[index])
                }
                guard highestInBlock > first else {
                    continue
                }
                // Writes each index, and goes on to the next element only if the photo is news.
                // An `if` that the processor can't foresee takes half as long again.
                for index in block {
                    let id = itemIDs[index]
                    // Nothing sets the first bit.
                    let bit = Int(max(0, id - first))
                    places.initializeElement(at: count, to: index)
                    count += (id > highest ? 1 : 0) | Int(unseen[bit / 64] >> (bit % 64) & 1)
                }
            }
        }
        for place in places[kept.count...] {
            let bit = Int(itemIDs[place] - first)
            self.unseen[bit / 64] |= 1 << (bit % 64)
        }
        self.highest = newest
    }

    /// The user sees these photos. Those aren't news anymore, and neither are the ones below
    /// once the user went up.
    ///
    /// - Parameter isScrolled: Whether the user went there. Photos also come into view when
    ///   the grid gets another size, or a message goes.
    mutating func see(_ inView: ClosedRange<Int>, isScrolled: Bool) {
        guard let first else {
            return
        }
        let above = firstPlace(from: inView.lowerBound)
        let hasGoneUp = isScrolled && inView.lowerBound < topmost ?? 0
        let end = hasGoneUp ? places.count : firstPlace(from: inView.upperBound + 1)
        for place in places[above..<end] {
            let bit = Int(itemIDs[place] - first)
            unseen[bit / 64] &= ~(1 << (bit % 64))
        }
        places.removeSubrange(above..<end)
        topmost = inView.lowerBound
        count = above
    }

    /// The first of the `places` at or after this index.
    private func firstPlace(from index: Int) -> Int {
        var (low, high) = (0, places.count)
        while low < high {
            let middle = (low + high) / 2
            if places[middle] < index {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}

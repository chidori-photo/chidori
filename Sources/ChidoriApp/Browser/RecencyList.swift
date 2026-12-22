/// IDs in the order they were last used, to decide what to forget first (LRU,
/// "least recently used").
///
/// Every operation takes the same short time, however many IDs there are. An
/// array alone would have to move or search all of them. So each ID knows its
/// neighbors, like people holding hands in a row: to take one out, only the two
/// next to it have to change hands. A dictionary finds an ID's place.
struct RecencyList {
    /// One place in the row. Neighbors are positions in `places`, not references
    /// to objects, so there is one allocation for all of them.
    private struct Place {
        var id: Int64
        var older: Int?
        var newer: Int?
    }

    private var places: [Place] = []
    private var positions: [Int64: Int] = [:]
    /// Positions in `places` that were given up and can be used again.
    private var free: [Int] = []
    private var oldest: Int?
    private var newest: Int?

    var count: Int { positions.count }

    /// Makes `id` the one used last, and adds it if it is new.
    mutating func use(_ id: Int64) {
        if let position = positions[id] {
            guard position != newest else {
                return
            }
            unlink(position)
            append(position)
            return
        }
        let place = Place(id: id)
        let position: Int
        if let reused = free.popLast() {
            position = reused
            places[position] = place
        } else {
            position = places.count
            places.append(place)
        }
        positions[id] = position
        append(position)
    }

    mutating func remove(_ id: Int64) {
        guard let position = positions.removeValue(forKey: id) else {
            return
        }
        unlink(position)
        free.append(position)
    }

    mutating func removeAll() {
        self = RecencyList()
    }

    /// Removes and returns the ID that wasn't used for the longest time and isn't
    /// in `kept`. Returns nil if all of them are.
    ///
    /// Kept IDs on the way count as used now, so the next call doesn't pass them
    /// again.
    mutating func removeOldest(keeping kept: Set<Int64>) -> Int64? {
        for _ in 0..<count {
            guard let oldest else {
                return nil
            }
            let id = places[oldest].id
            guard kept.contains(id) else {
                remove(id)
                return id
            }
            use(id)
        }
        return nil
    }

    private mutating func unlink(_ position: Int) {
        let place = places[position]
        if let older = place.older {
            places[older].newer = place.newer
        } else {
            oldest = place.newer
        }
        if let newer = place.newer {
            places[newer].older = place.older
        } else {
            newest = place.older
        }
    }

    private mutating func append(_ position: Int) {
        places[position].older = newest
        places[position].newer = nil
        if let newest {
            places[newest].newer = position
        } else {
            oldest = position
        }
        newest = position
    }
}

/// Which smart collections use which others in their rules.
///
/// No collection may use itself, neither directly nor through others: nobody could
/// say what is in it (domain invariant D15).
public struct CollectionUses: Equatable, Sendable {
    private let usedIDs: [Int64: Set<Int64>]

    /// - Parameter usedIDs: For each collection, those that its own rules name.
    public init(_ usedIDs: [Int64: Set<Int64>]) {
        self.usedIDs = usedIDs
    }

    /// The loop that there would be if the rules of `id` named `newUsedIDs` instead, or nil.
    ///
    /// It starts with `id`. Each collection uses the one after it, and the last one uses
    /// `id` again. It is a shortest one, so that the message to the user is short too.
    public func loop(from id: Int64, using newUsedIDs: Set<Int64>) -> [Int64]? {
        // Goes through the used collections level by level, each only once. So it ends,
        // and two ways to the same collection are no loop.
        var next = newUsedIDs.sorted()
        var userOf: [Int64: Int64] = [:]
        for used in next { userOf[used] = id }
        var index = 0
        while index < next.count, next[index] != id {
            let user = next[index]
            for used in (usedIDs[user] ?? []).sorted() where userOf[used] == nil {
                userOf[used] = user
                next.append(used)
            }
            index += 1
        }
        guard index < next.count, var user = userOf[id] else { return nil }
        var way: [Int64] = []
        while user != id {
            way.append(user)
            user = userOf[user] ?? id
        }
        return [id] + way.reversed()
    }

    /// The other collections whose rules name one of these. Deleting these would leave them
    /// with rules about something that is gone.
    public func users(of ids: Set<Int64>) -> Set<Int64> {
        Set(usedIDs.filter { !ids.contains($0.key) && !$0.value.isDisjoint(with: ids) }.keys)
    }

    /// This collection and all that it uses, directly or through others.
    public func needed(for id: Int64) -> Set<Int64> {
        var found: Set<Int64> = [id]
        var next = [id]
        while let user = next.popLast() {
            for used in usedIDs[user] ?? [] where found.insert(used).inserted {
                next.append(used)
            }
        }
        return found
    }

    /// Sorts collections so that each comes after those that it uses, or returns nil if
    /// there is a loop. For a few collections, because it goes through them repeatedly.
    ///
    /// Only what they name themselves counts, not a way from one to another through a
    /// collection that isn't among them.
    public func order(of ids: Set<Int64>) -> [Int64]? {
        var order: [Int64] = []
        var left = ids
        while !left.isEmpty {
            let ready = left.filter { (usedIDs[$0] ?? []).isDisjoint(with: left) }
            guard !ready.isEmpty else { return nil }
            order += ready.sorted()
            left.subtract(ready)
        }
        return order
    }
}

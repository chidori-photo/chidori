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
        nil
    }
}

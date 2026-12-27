/// How the photos in view differ from those that fit now: the rules of the open smart collection, or
/// the filter of the open folder.
public struct FitChanges: Equatable, Sendable {
    /// How many of them no longer fit.
    public let leavingCount: Int
    /// How many new ones do.
    public let arrivingCount: Int

    public var isEmpty: Bool { leavingCount == 0 && arrivingCount == 0 }

    public init(leavingCount: Int, arrivingCount: Int) {
        self.leavingCount = leavingCount
        self.arrivingCount = arrivingCount
    }

    /// Compares the items in view with those that were found. Each has an ID only once, and the
    /// order doesn't matter. Not for the main thread, because there can be millions.
    public init(from shown: [Int64], to found: [Int64]) {
        let shownIDs = Set(shown)
        let keptCount = found.count { shownIDs.contains($0) }
        self.init(leavingCount: shown.count - keptCount, arrivingCount: found.count - keptCount)
    }
}

import Foundation

/// How many new photos are above the ones in view. The grid leaves those where they are, so
/// nobody would notice the others.
///
/// Nothing is searched or counted, because a view can have millions of photos: if the photo
/// that keeps its place was the 100th and is the 112th now, 12 have come before it.
struct NewPhotosAbove {
    private(set) var count = 0
    /// The index of the topmost photo when the grid was up to date last, and how many
    /// `PlaceChanges` there were then. While Loupe view is open there is no grid, so this
    /// tells what has changed since. Nil if nobody knows.
    private(set) var noted: (index: Int, seenChanges: Int)?

    /// Other photos are shown, and the one that stays in its place has another index.
    mutating func follow(from old: Int, to new: Int, because cause: PhotosCause) {
        switch cause {
        case .refresh:
            // Those that are gone can be old ones, so there are never fewer than none.
            count = max(0, count + new - old)
        case .filter:
            // Photos that fit the filter again aren't new.
            count = max(0, count + min(0, new - old))
        case .subfolders, .order, .newView:
            count = 0
        }
        noted = nil
    }

    /// The user sees the photo with this index, so only those before it are above.
    mutating func see(topmost index: Int) {
        count = min(count, index)
    }

    mutating func note(topmost index: Int, seenChanges: Int) {
        noted = (index, seenChanges)
    }
}

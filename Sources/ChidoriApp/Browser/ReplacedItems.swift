import ChidoriDomain

/// The items that stand for selected photos whose own item is gone, because a check recognized the
/// photo in another one. They are selected instead.
///
/// Each stands for one photo, and not for whatever its ID stands for later. So it is only here as the
/// check found it, and who selects it says so with `AppModel.selectInstead`.
///
/// What a check reports is true for the library as it was then. Later, the same item can stand for a
/// photo that the user never chose, and it would get the next label. So the first order of the folder
/// that was read after the report decides, and nothing is kept beyond that:
///
/// - The old item isn't in it: the other one takes its place in the view that shows this order.
/// - The old item is still there, or again: the report is forgotten.
///
/// An order that was read before the report can be shown after it, because sorting millions of photos
/// takes a while. It can still have the old item, which means nothing. That is what `Moment` is for:
/// whoever reads an order takes `now` before that, and passes it on together with the order.
struct ReplacedItems {
    /// Which reports there were before something was read from the catalog.
    struct Moment: Comparable {
        fileprivate let reportCount: Int

        /// For an order of which nobody knows when it was read.
        static let unknown = Moment(reportCount: 0)

        static func < (one: Moment, other: Moment) -> Bool { one.reportCount < other.reportCount }
    }

    private struct Report {
        let other: MediaItem
        let number: Int
    }

    /// Those that no order has decided about, by the ID of the old item.
    private var reports: [Int64: Report] = [:]
    /// The old items that the newest order doesn't have, with those that it has instead. The view
    /// doesn't show this order yet, because the filter is still looking through it.
    private(set) var confirmed: [Int64: MediaItem] = [:]
    private var reportCount = 0

    var now: Moment { Moment(reportCount: reportCount) }
    var isEmpty: Bool { reports.isEmpty && confirmed.isEmpty }
    /// The old items that no order has decided about.
    var undecidedIDs: [Int64] { Array(reports.keys) }

    /// - Parameter found: The IDs of the old items, each with the item that stands for its photo.
    mutating func report(_ found: [Int64: MediaItem]) {
        guard !found.isEmpty else {
            return
        }
        reportCount += 1
        for (itemID, other) in found {
            reports[itemID] = Report(other: other, number: reportCount)
            confirmed[itemID] = nil
        }
    }

    /// Call it for every order that was read, also if it is the same as before.
    ///
    /// - Parameters:
    ///   - moment: `now` from before it was read.
    ///   - isOfCollection: A smart collection also lacks photos that only don't fit its rules. So its
    ///     order tells about none that it is gone. A folder without its subfolders does: the other
    ///     item is where the old one was, so an order that has it would have the old one too.
    mutating func orderWasRead(_ order: [Int64], after moment: Moment, isOfCollection: Bool = false) {
        guard !isEmpty else {
            return
        }
        // One pass through the order, which can have millions of IDs, however many were reported.
        var asked = Set(reports.keys).union(confirmed.keys)
        asked.formUnion(reports.values.map(\.other.id))
        asked.formUnion(confirmed.values.map(\.id))
        let missing = asked.subtracting(order)
        confirmed = confirmed.filter { missing.contains($0.key) && !missing.contains($0.value.id) }
        for (itemID, report) in reports {
            if missing.contains(itemID) {
                reports[itemID] = nil
                if !isOfCollection, !missing.contains(report.other.id) {
                    confirmed[itemID] = report.other
                }
            } else if report.number <= moment.reportCount {
                reports[itemID] = nil
            }
        }
    }

    /// Forgets the reports about these items, because they were just read where they were.
    mutating func areThere(_ itemIDs: some Sequence<Int64>) {
        for itemID in itemIDs {
            reports[itemID] = nil
        }
    }

    /// What takes the place of items that leave the view now.
    ///
    /// - Parameter gone: Items that the catalog doesn't have anymore, although no order says so yet.
    func replacements(alsoFor gone: Set<Int64> = []) -> [Int64: MediaItem] {
        reports.filter { gone.contains($0.key) }.mapValues(\.other).merging(confirmed) { $1 }
    }

    /// Forgets what was about items that aren't in view anymore. The others that stand for them have
    /// taken their place by now.
    mutating func viewShows(_ itemIDs: [Int64]) {
        guard !isEmpty else {
            return
        }
        let missing = Set(reports.keys).union(confirmed.keys).subtracting(itemIDs)
        for itemID in missing {
            reports[itemID] = nil
            confirmed[itemID] = nil
        }
    }
}

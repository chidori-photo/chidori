import Darwin
import Foundation
import ChidoriDomain

// Shuffle benchmark (decision 0019): how long does each strategy take, and how
// much memory does it need?
//
// Everything is synthetic and in memory; nothing reads the catalog or the NAS.
// macOS only tells the highest memory use of a whole process, so every
// measurement runs in a process of its own: this program starts itself again
// with the measurement as arguments.
//
// Set CHIDORI_SHUFFLE_COUNTS to other numbers of photos, separated by commas.

/// How the photos are spread over groups.
enum Shape: String, CaseIterable {
    /// About as many groups as each group has photos.
    case balanced
    /// One group with 90% of the photos; all others are alone in their group.
    case skewed
    /// Two branches: one with 90% of the photos in 1,000 folders side by side, and one with
    /// 1,000 folders each inside the one before. The hierarchical shuffle goes down there.
    case branches

    private static let foldersPerBranch = 1_000

    /// The group of photo `index`, counted from 0.
    func group(of index: Int, count: Int) -> Int {
        switch self {
        case .balanced: index % max(1, Int(Double(count).squareRoot()))
        case .skewed: max(0, index - count * 9 / 10)
        // Groups 0 and 1 are the open folder and the large branch, without photos of their own.
        case .branches:
            2 + index % Self.foldersPerBranch + (index < count * 9 / 10 ? 0 : Self.foldersPerBranch)
        }
    }

    func groupCount(count: Int) -> Int {
        switch self {
        case .balanced: max(1, Int(Double(count).squareRoot()))
        case .skewed: count - count * 9 / 10
        case .branches: 2 + 2 * Self.foldersPerBranch
        }
    }

    /// The folder that a folder is in. Folder 1 is open, and folder `g + 1` has group `g`.
    func parent(of folder: Int) -> Int? {
        guard folder > 1 else { return nil }
        guard self == .branches else {
            // Each has up to 10 subfolders, so there are about as many levels as the number
            // of groups has digits.
            return (folder - 2) / 10 + 1
        }
        let firstDeep = 3 + Self.foldersPerBranch
        return folder == 2 || folder == firstDeep ? 1 : folder < firstDeep ? 2 : folder - 1
    }
}

let strategies: [(name: String, configuration: ShuffleConfiguration)] = {
    guard let half = ShuffleStrength(0.5), let none = ShuffleStrength(0),
          let full = ShuffleStrength(1), let two = ShuffleRunLimit(2) else { return [] }
    return [
        ("uniform", .uniform),
        ("stratified", .stratified(by: .folder)),
        ("weighted 0", .weighted(by: .folder, strength: none)),
        ("weighted 0.5", .weighted(by: .folder, strength: half)),
        ("weighted 1", .weighted(by: .folder, strength: full)),
        ("distributed", .distributed(by: .folder)),
        ("hierarchical", .hierarchical()),
        ("weighted 0.5, limit 2", .weighted(by: .folder, strength: half, runLimit: two)),
    ]
}()

/// The most memory this process ever used, in MB. On macOS `ru_maxrss` is in
/// bytes, unlike on Linux.
func peakMemory() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_maxrss) / 1_048_576
}

func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
}

/// Remembers the longest time between two cancellation checks, which is how long
/// a canceled shuffle may go on.
final class LongestPause {
    private let clock = ContinuousClock()
    private var last: ContinuousClock.Instant
    private(set) var pause = Duration.zero

    init() { last = clock.now }

    func check() {
        let now = clock.now
        pause = max(pause, now - last)
        last = now
    }
}

func measure(strategy: Int, shape: Shape, count: Int) throws {
    let (name, configuration) = strategies[strategy]
    let groupCount = shape.groupCount(count: count)

    let tree = try ShuffleFolderTree(
        (1...groupCount).map { id in
            .init(folderID: Int64(id), parentID: shape.parent(of: id).map(Int64.init))
        })
    var items: [ShuffleItem] = []
    items.reserveCapacity(count)
    // Steps of a large prime visit all IDs in a scattered order, the worst case
    // for sorting. The catalog usually returns them sorted.
    for index in 0..<count {
        let position = index * 982_451_653 % count
        items.append(
            ShuffleItem(
                id: Int64(position + 1),
                group: .folder(Int64(shape.group(of: position, count: count) + 1))))
    }

    let clock = ContinuousClock()
    let itemIDs = items.map(\.id)
    let memoryBefore = peakMemory()
    var prepared: ShuffleInput?
    let pause = LongestPause()
    let preparing = try clock.measure {
        prepared = configuration.grouping == nil
            ? try ShuffleInput(ungrouped: itemIDs, checkCancellation: pause.check)
            : try ShuffleInput(
                items, groupedBy: .folder, in: tree, checkCancellation: pause.check)
    }
    guard let input = prepared else { return }

    var times: [Double] = []
    var memory = 0.0
    for run in 0..<5 {
        var order: [Int64] = []
        pause.check()
        let time = try clock.measure {
            order = try Shuffle.order(
                of: input, by: configuration, seed: ShuffleSeed(rawValue: UInt64(run)),
                checkCancellation: pause.check)
        }
        pause.check()
        times.append(milliseconds(time))
        if run == 0 { memory = peakMemory() - memoryBefore }
        guard order.count == count else { fatalError("lost photos") }
    }
    print(
        "| \(count) | \(shape.rawValue) | \(name) | "
            + String(
                format: "%.1f | %.1f | %.1f | %.1f |", milliseconds(preparing), times.sorted()[2],
                milliseconds(pause.pause), memory))
}

/// The rule for an open view: with 200 new photos, as in a refresh while photos
/// are being indexed, and with 1% of the photos new and 1% gone.
func measureUpdate(count: Int) throws {
    let established = Array(1...Int64(count))
    let onePercent = Int64(count / 100)
    let changes: [(removed: Set<Int64>, added: Int64)] = [
        ([], 200), (Set((0..<onePercent).map { $0 * 100 + 1 }), onePercent),
    ]
    let clock = ContinuousClock()
    var medians: [String] = []
    for change in changes {
        let added = Array(Int64(count) + 1...Int64(count) + change.added)
        var times: [Double] = []
        for run in 0..<5 {
            let time = try clock.measure {
                _ = try Shuffle.updatedOrder(
                    established, removing: change.removed, adding: added,
                    seed: ShuffleSeed(rawValue: UInt64(run)))
            }
            times.append(milliseconds(time))
        }
        medians.append(String(format: "%.1f", times.sorted()[2]))
    }
    print("| \(count) | " + medians.joined(separator: " | ") + " |")
}

@main
enum ShuffleBench {
    static func main() throws {
        let arguments = CommandLine.arguments
        if arguments.count == 4, let strategy = Int(arguments[1]),
            strategies.indices.contains(strategy), let shape = Shape(rawValue: arguments[2]),
            let count = Int(arguments[3])
        {
            return try measure(strategy: strategy, shape: shape, count: count)
        }

        let counts = (ProcessInfo.processInfo.environment["CHIDORI_SHUFFLE_COUNTS"] ?? "")
            .split(separator: ",").compactMap { Int($0) }.filter { $0 > 0 }
        let sizes = counts.isEmpty ? [1_000, 10_000, 100_000, 1_000_000] : counts

        print("Time in ms, median of 5 shuffles. Memory in MB, for sorting and shuffling,")
        print("without the list of photos passed in.\n")
        print("| Photos | Groups | Strategy | Sorting the input | Shuffling | Longest pause between cancellation checks | Peak memory |")
        print("|---:|---|---|---:|---:|---:|---:|")
        for count in sizes {
            for shape in Shape.allCases {
                for strategy in strategies.indices {
                    fflush(stdout)
                    let process = Process()
                    process.executableURL = Bundle.main.executableURL
                    process.arguments = ["\(strategy)", shape.rawValue, "\(count)"]
                    try process.run()
                    process.waitUntilExit()
                }
            }
        }
        print("\nUpdating an open view, in ms:\n")
        print("| Photos | 200 new | 1% new, 1% gone |")
        print("|---:|---:|---:|")
        for count in sizes { try measureUpdate(count: count) }
    }
}

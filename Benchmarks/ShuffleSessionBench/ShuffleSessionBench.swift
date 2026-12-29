import Darwin
import Foundation
import Synchronization
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence
import LibraryShape

// Benchmark of ordering sessions, shuffled (decision 0019) and sorted (decision
// 0022): how long does it take from the
// catalog to a finished order, and to keep that order up to date?
//
// It makes a catalog of its own in a temporary folder and removes it again. It
// never opens the real one and never reads the NAS. macOS only tells the highest
// memory use of a whole process, so every measurement runs in a process of its
// own: this program starts itself again with the measurement as arguments.
//
// Set CHIDORI_SHUFFLE_COUNTS to other numbers of photos, separated by commas, and
// CHIDORI_LIBRARY to another shape of the library (`LibraryShape`).

let configurations: [(name: String, configuration: ShuffleConfiguration)] = {
    guard let half = ShuffleStrength(0.5), let two = ShuffleRunLimit(2) else { return [] }
    return [
        ("uniform", .uniform),
        ("stratified by folder", .stratified(by: .folder)),
        ("stratified by top-level folder", .stratified(by: .topLevelFolder)),
        ("stratified by day", .stratified(by: .captureDay)),
        ("stratified by label", .stratified(by: .colorLabel)),
        ("stratified by kind", .stratified(by: .kind)),
        ("weighted 0.5 by folder, limit 2", .weighted(by: .folder, strength: half, runLimit: two)),
        ("distributed by folder", .distributed(by: .folder)),
        ("hierarchical", .hierarchical()),
    ]
}()

/// The orders that SQLite sorts.
let sortOrders: [(name: String, order: StoredSortOrder)] = [
    ("sorted by filename", .filename),
    ("sorted by capture date", .captureDate),
    ("sorted by date added", .dateAdded),
]

/// What a process of its own measures.
enum Measurement: String {
    case start, refresh, cancel, startSorted, refreshSorted, cancelSorted, photoCounts, keywordCounts, catalogCheck
}

/// A refresh changed the order when it shouldn't have, or the other way around.
struct UnexpectedOrder: Error {}

/// A clock that can be put forward or back, so that a measurement can be in the pause
/// between two sorts or after it, without waiting.
final class BenchClock: Sendable {
    private let skipped = Mutex(Duration.zero)

    var now: ContinuousClock.Instant { ContinuousClock.now + skipped.withLock { $0 } }
    func skip(_ duration: Duration) { skipped.withLock { $0 += duration } }
}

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

func median(_ values: [Double]) -> Double {
    values.sorted()[values.count / 2]
}

func row(_ cells: [String]) {
    print("| " + cells.joined(separator: " | ") + " |")
}

/// One benchmarked catalog and the time it takes to use it.
struct Bench {
    let path: String
    let clock = ContinuousClock()

    func sessions(_ catalog: CatalogDatabase) -> OrderingSessions {
        OrderingSessions(catalog: catalog, seed: ShuffleSeed(rawValue: 1)) {
            ShuffleSeed(rawValue: 1)
        }
    }

    func start(_ index: Int, folderID: Int64) async throws {
        let (name, configuration) = configurations[index]
        let population = Population(folderID: folderID, includesSubfolders: true)
        try await measureStart(name) { sessions in
            try await sessions.start(population, configuration: configuration)
        } read: { catalog in
            _ = try await catalog.shuffleInput(of: population, for: configuration, checkCancellation: {})
        }
    }

    func startSorted(_ index: Int, folderID: Int64) async throws {
        let (name, order) = sortOrders[index]
        let population = Population(folderID: folderID, includesSubfolders: true)
        try await measureStart(name) { sessions in
            try await sessions.start(population, sortedBy: order)
        } read: { catalog in
            _ = try await catalog.sortedItemIDs(of: population, by: order)
        }
    }

    /// From the catalog to a finished order, and how much of that is reading and
    /// sorting the photos.
    private func measureStart(
        _ name: String,
        start: (OrderingSessions) async throws -> OrderingUpdate,
        read: (CatalogDatabase) async throws -> Void
    ) async throws {
        let catalog = try CatalogDatabase(path: path)
        let before = peakMemory()
        var memory = 0.0
        var count = 0
        var times: [Double] = []
        for run in 0..<5 {
            let sessions = sessions(catalog)
            times.append(milliseconds(try await clock.measure {
                count = try await start(sessions).session.snapshot.count
            }))
            if run == 0 { memory = peakMemory() - before }
        }
        var reads: [Double] = []
        for _ in 0..<5 {
            reads.append(milliseconds(try await clock.measure { try await read(catalog) }))
        }

        // A clone is a new file for macOS, so nothing of it is cached yet.
        let clone = path + "-uncached"
        try FileManager.default.copyItem(atPath: path, toPath: clone)
        defer { for end in ["", "-wal", "-shm"] { unlink(clone + end) } }
        let uncached = sessions(try CatalogDatabase(path: clone))
        let uncachedTime = try await clock.measure {
            _ = try await start(uncached)
        }
        row([
            "\(count)", name, String(format: "%.0f", median(reads)), String(format: "%.0f", median(times)),
            String(format: "%.0f", milliseconds(uncachedTime)), String(format: "%.0f", memory),
        ])
    }

    /// The three kinds of refresh, with the whole library open.
    func refresh(count: Int) async throws {
        let catalog = try CatalogDatabase(path: path)
        let indexer = try SyntheticCatalog(path: path)
        let sessions = sessions(catalog)
        let library = Population(folderID: 1, includesSubfolders: true)
        _ = try await sessions.start(library, configuration: .stratified(by: .folder))
        var seed = UInt64(count)
        func times(_ reason: OrderingRefresh, adding photos: Int) async throws -> String {
            var times: [Double] = []
            for _ in 0..<5 {
                if photos > 0 {
                    seed += 1
                    try indexer.add(photos, to: 3, seed: seed)
                }
                times.append(milliseconds(try await clock.measure {
                    _ = try await sessions.refresh(reason, of: library)
                }))
            }
            return String(format: "%.1f", median(times))
        }
        row([
            "\(count)", try await times(.whileIndexing, adding: 0),
            try await times(.whileIndexing, adding: 200), try await times(.afterChanges, adding: 0),
            try await times(.afterChanges, adding: 200), try await times(.indexingEnded, adding: 200),
        ])
    }

    /// The refreshes of a sorted session. The photos are added to the open folder.
    func refreshSorted(_ index: Int, folderID: Int64) async throws {
        let (name, order) = sortOrders[index]
        let catalog = try CatalogDatabase(path: path)
        let indexer = try SyntheticCatalog(path: path)
        let benchClock = BenchClock()
        let sessions = OrderingSessions(
            catalog: catalog, seed: ShuffleSeed(rawValue: 1),
            makeSeed: { ShuffleSeed(rawValue: 1) },
            now: { benchClock.now })
        let population = Population(folderID: folderID, includesSubfolders: true)
        let count = try await sessions.start(population, sortedBy: order).session.snapshot.count
        // Every process adds photos of its own to the same catalog.
        var seed = UInt64(1_000_000_000) + UInt64(index) * 1_000 + UInt64(folderID) * 100_000
        /// `isChange` says whether the order has to be another one afterwards, which
        /// proves that this measured what it says.
        func times(
            _ reason: OrderingRefresh, adding photos: Int, afterPause: Bool = true, isChange: Bool
        ) async throws -> String {
            var times: [Double] = []
            for _ in 0..<5 {
                // Sorts, so the pause begins now.
                let before = try await sessions.refresh(.afterChanges, of: population)?.revision
                if photos > 0 {
                    seed += 1
                    try indexer.add(photos, to: folderID, seed: seed)
                }
                // Put back, the clock says that the pause isn't over, however long adding
                // the photos took.
                benchClock.skip(.seconds(afterPause ? 3_600 : -3_600))
                var after: Int?
                times.append(milliseconds(try await clock.measure {
                    after = try await sessions.refresh(reason, of: population)?.revision
                }))
                guard (after != before) == isChange else { throw UnexpectedOrder() }
            }
            return String(format: "%.1f", median(times))
        }
        row([
            "\(count)", name,
            try await times(.whileIndexing, adding: 0, isChange: false),
            try await times(.whileIndexing, adding: 200, afterPause: false, isChange: false),
            try await times(.whileIndexing, adding: 200, isChange: true),
            try await times(.afterChanges, adding: 0, isChange: false),
            try await times(.afterChanges, adding: 200, isChange: true),
            try await times(.indexingEnded, adding: 200, isChange: true),
        ])
    }

    func cancel() async throws {
        let sessions = sessions(try CatalogDatabase(path: path))
        for (name, configuration) in configurations where configuration.needsFolderTree || configuration == .uniform {
            try await measureCancel(name) {
                try await sessions.start(
                    Population(folderID: 1, includesSubfolders: true), configuration: configuration)
            }
        }
    }

    func cancelSorted(folderID: Int64) async throws {
        let sessions = sessions(try CatalogDatabase(path: path))
        for (name, order) in sortOrders {
            try await measureCancel(name) {
                try await sessions.start(
                    Population(folderID: folderID, includesSubfolders: true), sortedBy: order)
            }
        }
    }

    /// How long a canceled start goes on, canceled at 20 moments spread over the
    /// time it takes.
    private func measureCancel(
        _ name: String, _ start: @escaping @Sendable () async throws -> OrderingUpdate
    ) async throws {
        let count = try await start().session.snapshot.count
        let whole = try await clock.measure { _ = try await start() }
        var times: [Double] = []
        for step in 0..<20 {
            let task = Task { try await start() }
            try await Task.sleep(for: whole * step / 20)
            times.append(milliseconds(await clock.measure {
                task.cancel()
                _ = await task.result
            }))
        }
        row(["\(count)", name, String(format: "%.1f", median(times)), String(format: "%.1f", times.max() ?? 0)])
    }
}

@main
enum ShuffleSessionBench {
    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        if let first = arguments.first, let measurement = Measurement(rawValue: first) {
            return try await measure(measurement, Array(arguments.dropFirst()))
        }

        let counts = (ProcessInfo.processInfo.environment["CHIDORI_SHUFFLE_COUNTS"] ?? "")
            .split(separator: ",").compactMap { Int($0) }.filter { $0 >= SyntheticCatalog.folderCount }
        let usual = measuresPhotoCounts || measuresCatalogCheck ? [3_500_000] : [1_000_000, 3_500_000]
        for count in counts.isEmpty ? usual : counts {
            try run(photoCount: count)
        }
    }

    /// Makes one catalog, and measures it in other processes.
    private static func run(photoCount: Int) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-shuffle-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("catalog.sqlite").path
        let middleFolderID = try autoreleasepool {
            let catalog = try SyntheticCatalog(path: path)
            let middleFolderID = try catalog.fill(photoCount: photoCount)
            let sizes = try catalog.sizes()
            print("\n\(photoCount) photos in \(LibraryShape.ofThisRun). "
                + "Catalog \(sizes.catalog) MB, of which the shuffle index \(sizes.index) MB.")
            return middleFolderID
        }
        // The folders that are opened together with their subfolders: the whole library and
        // a part of it. The number of photos in each row tells them apart.
        let openFolderIDs = [1, middleFolderID]

        if measuresCatalogCheck {
            return try runAgain([Measurement.catalogCheck.rawValue, path])
        }
        if measuresPhotoCounts {
            try runAgain([Measurement.photoCounts.rawValue, path])
            try autoreleasepool { try SyntheticCatalog(path: path).addKeywords() }
            return try runAgain([Measurement.keywordCounts.rawValue, path])
        }

        print("\nStarting a session, in ms (median of 5), and memory in MB:\n")
        row(["Photos", "Order", "Reading and sorting", "Until the order is there",
            "The same, nothing cached", "Peak memory"])
        row(["---:", "---", "---:", "---:", "---:", "---:"])
        for index in configurations.indices {
            try runAgain([Measurement.start.rawValue, path, "\(index)", "1"])
        }
        for index in [0, 1] {
            try runAgain([Measurement.start.rawValue, path, "\(index)", "\(middleFolderID)"])
        }
        for folderID in openFolderIDs {
            for index in sortOrders.indices {
                try runAgain([Measurement.startSorted.rawValue, path, "\(index)", "\(folderID)"])
            }
        }

        print("\nCanceling a start, in ms until it has stopped:\n")
        row(["Photos", "Order", "Median", "Longest"])
        row(["---:", "---", "---:", "---:"])
        try runAgain([Measurement.cancel.rawValue, path])
        for folderID in openFolderIDs {
            try runAgain([Measurement.cancelSorted.rawValue, path, "0", "\(folderID)"])
        }

        // Last, because it adds photos.
        print("\nRefreshing a shuffled order, in ms (median of 5):\n")
        row(["Photos", "While indexing, none new", "While indexing, 200 new", "Compare all, none new",
            "Compare all, 200 new", "Indexing ended, 200 new"])
        row(["---:", "---:", "---:", "---:", "---:", "---:"])
        try runAgain([Measurement.refresh.rawValue, path, "\(photoCount)"])

        print("\nRefreshing a sorted order, in ms (median of 5):\n")
        row(["Photos", "Order", "While indexing, none new", "While indexing, 200 new, in the pause",
            "While indexing, 200 new, after the pause", "Sort again, none new", "Sort again, 200 new",
            "Indexing ended, 200 new"])
        row(["---:", "---", "---:", "---:", "---:", "---:", "---:", "---:"])
        for folderID in openFolderIDs {
            for index in sortOrders.indices {
                try runAgain([Measurement.refreshSorted.rawValue, path, "\(index)", "\(folderID)"])
            }
        }
    }

    private static func runAgain(_ arguments: [String]) throws {
        fflush(stdout)
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.executableLoad)
        }
    }

    private static func measure(_ measurement: Measurement, _ arguments: [String]) async throws {
        let bench = Bench(path: arguments[0])
        // The count of photos or the place of an order in its list, and the open folder.
        // Not every measurement needs them.
        let number = arguments.count > 1 ? Int(arguments[1]) ?? 0 : 0
        let folderID = arguments.count > 2 ? Int64(arguments[2]) ?? 1 : 1
        switch measurement {
        case .start:
            try await bench.start(number, folderID: folderID)
        case .refresh:
            try await bench.refresh(count: number)
        case .cancel:
            try await bench.cancel()
        case .startSorted:
            try await bench.startSorted(number, folderID: folderID)
        case .refreshSorted:
            try await bench.refreshSorted(number, folderID: folderID)
        case .cancelSorted:
            try await bench.cancelSorted(folderID: folderID)
        case .photoCounts:
            try await bench.photoCounts()
        case .keywordCounts:
            try await bench.keywordCounts()
        case .catalogCheck:
            try await bench.catalogCheck()
        }
    }
}

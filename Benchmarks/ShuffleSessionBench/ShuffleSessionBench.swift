import Darwin
import Foundation
import ChidoriDomain
import ChidoriServices
import ChidoriPersistence

// Benchmark of ordering sessions (decision 0019): how long does it take from the
// catalog to a finished order, and to keep that order up to date?
//
// It makes a catalog of its own in a temporary folder and removes it again. It
// never opens the real one and never reads the NAS. macOS only tells the highest
// memory use of a whole process, so every measurement runs in a process of its
// own: this program starts itself again with the measurement as arguments.
//
// Set CHIDORI_SHUFFLE_COUNTS to other numbers of photos, separated by commas.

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

/// What a process of its own measures.
enum Measurement: String {
    case start, refresh, cancel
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
        OrderingSessions(catalog: catalog, writer: catalog) { ShuffleSeed(rawValue: 1) }
    }

    /// From the catalog to a finished order, and how much of that is reading and
    /// sorting the photos.
    func start(_ index: Int, folderID: Int64) async throws {
        let (name, configuration) = configurations[index]
        let population = Population(folderID: folderID, includesSubfolders: true)
        let catalog = try CatalogDatabase(path: path)
        let before = peakMemory()
        var memory = 0.0
        var count = 0
        var times: [Double] = []
        for run in 0..<5 {
            let sessions = sessions(catalog)
            times.append(milliseconds(try await clock.measure {
                count = try await sessions.start(population, configuration: configuration)
                    .session.snapshot.count
            }))
            if run == 0 { memory = peakMemory() - before }
        }
        var reads: [Double] = []
        for _ in 0..<5 {
            reads.append(milliseconds(try clock.measure {
                _ = try catalog.shuffleInput(of: population, for: configuration, checkCancellation: {})
            }))
        }

        // A clone is a new file for macOS, so nothing of it is cached yet.
        let clone = path + "-uncached"
        try FileManager.default.copyItem(atPath: path, toPath: clone)
        defer { for end in ["", "-wal", "-shm"] { unlink(clone + end) } }
        let uncached = sessions(try CatalogDatabase(path: clone))
        let uncachedTime = try await clock.measure {
            _ = try await uncached.start(population, configuration: configuration)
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

    /// How long a canceled start goes on, canceled at 20 moments spread over the
    /// time it takes.
    func cancel(count: Int) async throws {
        let sessions = sessions(try CatalogDatabase(path: path))
        for (name, configuration) in configurations where configuration.needsFolderTree || configuration == .uniform {
            func start() async throws {
                _ = try await sessions.start(
                    Population(folderID: 1, includesSubfolders: true), configuration: configuration)
            }
            try await start()
            let whole = try await clock.measure { try await start() }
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
        for count in counts.isEmpty ? [1_000_000, 3_500_000] : counts {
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
        try autoreleasepool {
            let catalog = try SyntheticCatalog(path: path)
            try catalog.fill(photoCount: photoCount)
            let sizes = try catalog.sizes()
            print("\n\(photoCount) photos in \(SyntheticCatalog.folderCount) folders. "
                + "Catalog \(sizes.catalog) MB, of which the shuffle index \(sizes.index) MB.")
        }

        print("\nStarting a session, in ms (median of 5), and memory in MB:\n")
        row(["Photos", "Strategy", "Reading and sorting", "Until the order is there",
            "The same, nothing cached", "Peak memory"])
        row(["---:", "---", "---:", "---:", "---:", "---:"])
        for index in configurations.indices {
            try runAgain([Measurement.start.rawValue, path, "\(index)", "1"])
        }
        for index in [0, 1] {
            try runAgain([Measurement.start.rawValue, path, "\(index)", "\(SyntheticCatalog.middleFolderID)"])
        }

        print("\nCanceling a start, in ms until it has stopped:\n")
        row(["Photos", "Strategy", "Median", "Longest"])
        row(["---:", "---", "---:", "---:"])
        try runAgain([Measurement.cancel.rawValue, path, "\(photoCount)"])

        // Last, because it adds photos.
        print("\nRefreshing, in ms (median of 5):\n")
        row(["Photos", "While indexing, none new", "While indexing, 200 new", "Compare all, none new",
            "Compare all, 200 new", "Indexing ended, 200 new"])
        row(["---:", "---:", "---:", "---:", "---:", "---:"])
        try runAgain([Measurement.refresh.rawValue, path, "\(photoCount)"])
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
        let number = Int(arguments[1]) ?? 0
        switch measurement {
        case .start:
            try await bench.start(number, folderID: Int64(arguments[2]) ?? 1)
        case .refresh:
            try await bench.refresh(count: number)
        case .cancel:
            try await bench.cancel(count: number)
        }
    }
}

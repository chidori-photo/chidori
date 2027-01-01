import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriImaging
import ChidoriServices

/// Measures how long thumbnails in view take on a slow NAS, with and without indexing beside
/// them (docs/benchmarks/waiting-thumbnails.md). Nothing is read from a real NAS:
///
/// 1. the production `ThumbnailService` and `NASReader` with a made-up NAS and made-up decoding,
///    which both only sleep. So a busy Mac hardly changes the times;
/// 2. how much memory and time real decoding takes with 8, 12 or 16 at once.
@main
struct WaitingThumbnailsBench {
    static let rounds = 3
    /// Small thumbnails in a large window.
    static let window = 100

    static func main() async throws {
        guard !FingerprintBench.isWanted else {
            return try await FingerprintBench.main()
        }
        try measureDecoding()
        for decoding in [0.05, 0.13] {
            print("\n\(window) new photos in view, \(Int(decoding * 1_000)) ms to decode each, "
                + "median (slowest) of \(rounds)")
            for way in Way.allCases {
                for setting in Setting.all {
                    try await measureNewWindow(setting, way, decoding: decoding)
                }
            }
        }
        print("\nIndexing while the user scrolls to another window every 0.5 s for 20 s")
        for setting in Setting.all where setting.places != 12 {
            try await measureScrolling(setting)
        }
    }

    // MARK: - A new window

    /// How the user gets to photos that they haven't seen.
    enum Way: String, CaseIterable {
        /// In a new order, all photos in view are others at once.
        case newOrder = "new order"
        /// Drags the scroller for two seconds, past 40 windows.
        case scrolling
    }

    static func measureNewWindow(_ setting: Setting, _ way: Way, decoding: Double) async throws {
        var columns: [String] = []
        for indexes in [false, true] {
            var times: [Double] = []
            var indexReads: [Int] = []
            for _ in 0..<rounds {
                let world = try World(setting, decoding: decoding)
                let indexing = indexes ? world.startIndexing() : nil
                try await Task.sleep(for: .milliseconds(400))
                if way == .scrolling {
                    for _ in 0..<40 {
                        let passed = world.request(window, .visible) + world.request(window / 2, .prefetch)
                        try await Task.sleep(for: .milliseconds(50))
                        for task in passed { task.cancel() }
                    }
                }
                let readsBefore = world.indexReads.count
                let start = ContinuousClock.now
                let visible = world.request(window, .visible)
                let ahead = world.request(window / 2, .prefetch)
                for task in visible { try await task.value }
                times.append((ContinuousClock.now - start) / .seconds(1))
                indexReads.append(world.indexReads.count - readsBefore)
                indexing?.cancel()
                for task in ahead { task.cancel() }
                // The reads that nobody waits for anymore end before the next round.
                try await Task.sleep(for: .milliseconds(500))
            }
            times.sort()
            columns.append(String(format: "%.2f s (%.2f)", times[rounds / 2], times[rounds - 1]))
            if indexes { columns.append("\(indexReads.sorted()[rounds / 2]) index reads started") }
        }
        print("  \(way.rawValue), \(setting.name): alone \(columns[0]), while indexing \(columns[1]), \(columns[2])")
    }

    // MARK: - For minutes

    static func measureScrolling(_ setting: Setting) async throws {
        let world = try World(setting, decoding: 0.05)
        let indexing = world.startIndexing()
        try await Task.sleep(for: .seconds(1))
        let before = world.indexReads.count
        for _ in 0..<40 {
            let tasks = world.request(100, .visible)
            try await Task.sleep(for: .milliseconds(500))
            // They overlap for a moment, so something is always awaited. The app gives up the old ones
            // before it has asked for all of the new ones, which this doesn't measure.
            Task {
                try? await Task.sleep(for: .milliseconds(20))
                for task in tasks { task.cancel() }
            }
        }
        let count = world.indexReads.count - before
        indexing.cancel()
        print("  \(setting.name): \(count) index reads, \(String(format: "%.1f", Double(count) / 20)) a second")
    }

    // MARK: - Real decoding

    static func measureDecoding() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chidori-waiting-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        print("Making 64 thumbnails from files on this Mac")
        for (name, width, height) in [("12 megapixels", 4_032, 3_024), ("48 megapixels", 8_064, 6_048)] {
            for type in [UTType.jpeg, .heic] {
                let path = directory.appendingPathComponent("photo.\(type.preferredFilenameExtension ?? "")").path
                try writePhoto(toPath: path, type: type, width: width, height: height)
                for places in [8, 12, 16] {
                    let peak = PeakMemory()
                    let start = ContinuousClock.now
                    let queue = OperationQueue()
                    queue.maxConcurrentOperationCount = places
                    let times = Times()
                    for _ in 0..<64 {
                        queue.addOperation {
                            let begin = ContinuousClock.now
                            _ = try? ChidoriImageDecoder().thumbnailJPEG(
                                atPath: path, kind: .photo, spec: .current, cancellation: ReadCancellation())
                            times.add((ContinuousClock.now - begin) / .milliseconds(1))
                        }
                    }
                    queue.waitUntilAllOperationsAreFinished()
                    let seconds = (ContinuousClock.now - start) / .seconds(1)
                    print(String(
                        format: "  %@ %@, %d at once: %.2f s, one takes %.0f ms, %.0f MB more memory at most",
                        name, type.preferredFilenameExtension ?? "", places, seconds, times.median, peak.stop()))
                }
            }
        }
    }

    static func writePhoto(toPath path: String, type: UTType, width: Int, height: Int) throws {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let pixels = context.data?.assumingMemoryBound(to: UInt32.self) else {
            throw BenchError()
        }
        // Colors with some noise, so that a file is about as large as a camera's.
        var random: UInt32 = 1
        for index in 0..<(width * height) {
            random = random &* 1_664_525 &+ 1_013_904_223
            let shade = UInt32(index % width * 230 / width)
            pixels[index] = (shade | shade << 8 | 128 << 16) &+ (random >> 28) &* 0x01_01_01
        }
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, type.identifier as CFString, 1, nil
        ) else {
            throw BenchError()
        }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw BenchError() }
    }
}

struct BenchError: Error {}

/// One way of sharing the NAS.
struct Setting {
    let name: String
    let places: Int
    let threads: Int
    let makesWay: Bool
    /// Gives the place back before decoding, which then has as many threads of its own.
    var splits = false

    static let all = [
        Setting(name: "8 places, 16 threads, nothing makes way", places: 8, threads: 16, makesWay: false),
        Setting(name: "8 places, 16 threads", places: 8, threads: 16, makesWay: true),
        Setting(name: "8 places, 16 threads, decoding elsewhere", places: 8, threads: 16, makesWay: true, splits: true),
        Setting(name: "12 places, 20 threads", places: 12, threads: 20, makesWay: true),
        Setting(name: "16 places, 16 threads", places: 16, threads: 16, makesWay: true),
        Setting(name: "16 places, 24 threads", places: 16, threads: 24, makesWay: true),
    ]
}

/// A NAS that serves all reads one after another, each after a few round trips. One read alone
/// takes 40 ms, and 16 at once get 75 a second, as measured (docs/benchmarks/index-reads.md).
final class SlowNAS: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var freeAt = 0.0
    nonisolated(unsafe) private var answersAtOnce = false

    /// While this is on, nothing takes any time.
    var isInstant: Bool {
        get { lock.withLock { answersAtOnce } }
        set { lock.withLock { answersAtOnce = newValue } }
    }

    func read(transfer: Double = 0.0133, roundTrips: Double = 0.0267) {
        guard !isInstant else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let end = lock.withLock {
            freeAt = max(now, freeAt) + transfer
            return freeAt + roundTrips
        }
        Self.sleep(end - now)
    }

    private static let timers = DispatchQueue(
        label: "bench.slow-nas", qos: .userInteractive, attributes: .concurrent)

    /// `Thread.sleep` took twice as long on threads for work in the background, because macOS puts
    /// off their timers. A `strict` timer elsewhere wakes them in time.
    private static func sleep(_ seconds: Double) {
        let isOver = DispatchSemaphore(value: 0)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: timers)
        timer.schedule(deadline: .now() + seconds, leeway: .nanoseconds(0))
        timer.setEventHandler { isOver.signal() }
        timer.activate()
        isOver.wait()
    }
}

/// Everything of one run.
final class World: Sendable {
    let nas = SlowNAS()
    let indexReads = Times()
    private let service: ThumbnailService
    private let indexReader: NASReader
    private let decodingThreads: NASReader?
    private let decoding: Double
    private let lastID = Times()

    init(_ setting: Setting, decoding: Double) throws {
        let userWaits = UserWaits()
        self.decoding = decoding
        decodingThreads = setting.splits ? NASReader(maxReads: setting.places, maxThreads: setting.threads) : nil
        indexReader = NASReader(makesWayFor: setting.makesWay ? userWaits : nil)
        service = ThumbnailService(
            generator: SleepingGenerator(nas: nas, decoding: setting.splits ? 0 : decoding),
            fileStore: NoFiles(), cacheIndex: NoIndex(), clock: NoClock(),
            budget: try ThumbnailCacheBudget(highWaterBytes: 1_000, lowWaterBytes: 500),
            reader: NASReader(maxReads: setting.places, maxThreads: setting.threads),
            userWaits: userWaits)
    }

    /// Keeps 16 reads going, as an index job does.
    func startIndexing() -> Task<Void, Never> {
        Task { [self] in
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<indexReader.maxReads {
                    group.addTask { [self] in
                        while !Task.isCancelled {
                            try? await indexReader.read { [self] in
                                indexReads.add(0)
                                nas.read()
                            }
                        }
                    }
                }
            }
        }
    }

    func request(_ count: Int, _ priority: ThumbnailPriority) -> [Task<Void, any Error>] {
        (0..<count).map { _ in
            let id = Int64(lastID.add(0))
            return Task { [self] in
                let request = try ThumbnailRequest(
                    itemID: id, kind: .photo, absolutePath: "/\(id).jpg", mountPath: "/", volumeID: 1,
                    relativePath: RelativePath("\(id).jpg"), fileSize: 1, modifiedAt: 1, editVersion: 0)
                _ = try await service.requestThumbnail(for: request, priority: priority)
                try await decodingThreads?.read { [decoding] in Thread.sleep(forTimeInterval: decoding) }
            }
        }
    }
}

struct SleepingGenerator: ThumbnailGenerator {
    let nas: SlowNAS
    let decoding: Double

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> ReadPicture {
        nas.read()
        // ImageIO can't be stopped, so a canceled one goes on too.
        Thread.sleep(forTimeInterval: decoding)
        return ReadPicture(data: Data([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xD9]), file: nil)
    }
}

struct NoFiles: ThumbnailFileStore {
    func readThumbnail(for key: ThumbnailKey) throws -> Data? { nil }
    func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {}
    func removeThumbnail(for key: ThumbnailKey) throws {}
}

struct NoIndex: ThumbnailCacheIndex {
    func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? { nil }
    func upsert(_ entry: ThumbnailCacheEntry) throws {}
    func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {}
    func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] { [] }
    func totalBytes() throws -> Int64 { 0 }
    func remove(keys: [ThumbnailKey], deletingFile deleteFile: (ThumbnailKey) throws -> Void) throws {}
}

struct NoClock: CatalogClock {
    func nowMilliseconds() -> Int64 { 1 }
    func awakeTime() -> Duration { .zero }
    func wait(for duration: Duration) async throws { try await SystemCatalogClock().wait(for: duration) }
}

final class Times: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var values: [Double] = []

    var count: Int { lock.withLock { values.count } }
    var median: Double { lock.withLock { values.sorted()[values.count / 2] } }

    /// Returns how many there are now.
    @discardableResult
    func add(_ value: Double) -> Int {
        lock.withLock {
            values.append(value)
            return values.count
        }
    }
}

/// Looks every 2 ms at how much memory this process uses.
final class PeakMemory: Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var isRunning = true
    nonisolated(unsafe) private var highest = 0.0
    private let start = PeakMemory.current()
    private let ended = DispatchSemaphore(value: 0)

    init() {
        Thread { [self] in
            while lock.withLock({ isRunning }) {
                let now = Self.current()
                lock.withLock { highest = max(highest, now) }
                usleep(2_000)
            }
            ended.signal()
        }.start()
    }

    /// Returns the most, in MB, above what it was at the start.
    func stop() -> Double {
        lock.withLock { isRunning = false }
        ended.wait()
        return highest - start
    }

    private static func current() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                _ = task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.phys_footprint) / 1e6
    }
}

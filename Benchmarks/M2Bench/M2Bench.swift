import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ChidoriDomain
import ChidoriFileSystem
import ChidoriImaging
import ChidoriPersistence
import ChidoriServices

// M2 exit benchmark for the production thumbnail pipeline.
//
// Defaults to synthetic local JPEGs so it is reproducible without the library.
// Set CHIDORI_M2_SOURCE_DIR to a directory of stills to run the same workload
// against real files. Library paths and names are never printed or stored.

struct BenchError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Options {
    let visible: Int
    let prefetch: Int
    let scrollItems: Int
    let capMiB: Int
    let concurrency: Int
    let itemCount: Int
    let sourceDirectory: URL?

    static func fromEnvironment() -> Options {
        let environment = ProcessInfo.processInfo.environment
        let source = environment["CHIDORI_M2_SOURCE_DIR"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        return Options(
            visible: intValue(environment["CHIDORI_M2_VISIBLE"], default: 40),
            prefetch: intValue(environment["CHIDORI_M2_PREFETCH"], default: 20),
            scrollItems: intValue(environment["CHIDORI_M2_SCROLL_ITEMS"], default: 160),
            capMiB: intValue(environment["CHIDORI_M2_CAP_MIB"], default: 2),
            concurrency: max(1, intValue(environment["CHIDORI_M2_CONCURRENCY"], default: 8)),
            itemCount: max(1, intValue(environment["CHIDORI_M2_ITEMS"], default: 200)),
            sourceDirectory: source
        )
    }

    private static func intValue(_ raw: String?, default fallback: Int) -> Int {
        guard let raw, let value = Int(raw), value > 0 else {
            return fallback
        }
        return value
    }
}

final class CountingGenerator: ThumbnailGenerator, @unchecked Sendable {
    private let decoder = ChidoriImageDecoder()
    private let lock = NSLock()
    private var calls = 0
    private var active = 0
    private var peak = 0

    private func beginCall() {
        lock.lock()
        calls += 1
        active += 1
        peak = max(peak, active)
        lock.unlock()
    }

    private func endCall() {
        lock.lock()
        active -= 1
        lock.unlock()
    }

    func thumbnailJPEG(
        atPath path: String,
        kind: MediaKind,
        spec: ThumbnailSpec
    ) async throws -> Data {
        beginCall()
        defer { endCall() }
        return try await decoder.thumbnailJPEG(atPath: path, kind: kind, spec: spec)
    }

    var stats: (calls: Int, peak: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (calls, peak)
    }
}

func milliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000
        + Double(components.attoseconds) / 1_000_000_000_000_000
}

func writeSyntheticJPEG(to url: URL, width: Int, height: Int, seed: Int) throws {
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
              data: nil,
              width: width,
              height: height,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: colorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else {
        throw BenchError("could not create synthetic image context")
    }
    let red = Double((seed * 37) % 200 + 30) / 255.0
    let green = Double((seed * 53) % 200 + 30) / 255.0
    let blue = Double((seed * 71) % 200 + 30) / 255.0
    context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let colors = [
        CGColor(red: red, green: 0.2, blue: 0.8, alpha: 1),
        CGColor(red: 0.9, green: green, blue: 0.1, alpha: 1),
        CGColor(red: 0.1, green: 0.7, blue: blue, alpha: 1),
    ] as CFArray
    if let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: colors,
        locations: [0, 0.5, 1]
    ) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: width, y: height),
            options: []
        )
    }
    for step in 0..<24 {
        let fraction = Double((step * 17 + seed) % 100) / 100.0
        context.setFillColor(
            CGColor(red: fraction, green: 1 - fraction, blue: 0.4, alpha: 0.35)
        )
        let size = CGFloat(80 + ((step * 37 + seed * 13) % 220))
        let x = CGFloat((step * 191 + seed * 29) % max(width, 1))
        let y = CGFloat((step * 127 + seed * 43) % max(height, 1))
        context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
    }
    guard let image = context.makeImage() else {
        throw BenchError("could not render synthetic image")
    }
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.jpeg.identifier as CFString,
        1,
        nil
    ) else {
        throw BenchError("could not create synthetic JPEG destination")
    }
    CGImageDestinationAddImage(
        destination,
        image,
        [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
    )
    guard CGImageDestinationFinalize(destination) else {
        throw BenchError("could not write synthetic JPEG")
    }
}

func prepareSource(options: Options, root: URL) throws -> (urls: [URL], kind: String) {
    if let sourceDirectory = options.sourceDirectory {
        let allowed: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "psd", "heic", "heif"]
        let contents = try FileManager.default.contentsOfDirectory(
            at: sourceDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        let files = contents
            .filter { url in
                allowed.contains(url.pathExtension.lowercased())
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else {
            throw BenchError("source directory has no supported still images")
        }
        return (Array(files.prefix(options.itemCount)), "directory")
    }
    let directory = root.appendingPathComponent("source", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var urls: [URL] = []
    urls.reserveCapacity(options.itemCount)
    for index in 0..<options.itemCount {
        let url = directory.appendingPathComponent(
            String(format: "item_%05d.jpg", index + 1)
        )
        try writeSyntheticJPEG(to: url, width: 1600, height: 1200, seed: index)
        urls.append(url)
    }
    return (urls, "synthetic")
}

func makeRequests(for urls: [URL]) throws -> [ThumbnailRequest] {
    var requests: [ThumbnailRequest] = []
    requests.reserveCapacity(urls.count)
    for (index, url) in urls.enumerated() {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw BenchError("could not stat source file \(index + 1)")
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let modifiedMilliseconds = Int64((modified * 1_000).rounded())
        requests.append(
            try ThumbnailRequest(
                itemID: Int64(index + 1),
                kind: .photo,
                absolutePath: url.path,
                volumeID: 1,
                relativePath: try RelativePath(
                    String(format: "Library/item_%05d.jpg", index + 1)
                ),
                fileSize: size,
                modifiedAt: modifiedMilliseconds,
                editVersion: 0
            )
        )
    }
    return requests
}

func makeService(
    cacheRoot: URL,
    budget: ThumbnailCacheBudget,
    generator: CountingGenerator,
    concurrency: Int
) throws -> (ThumbnailService, ThumbnailCacheDatabase) {
    let thumbnails = cacheRoot.appendingPathComponent("thumbnails", isDirectory: true)
    try FileManager.default.createDirectory(at: thumbnails, withIntermediateDirectories: true)
    let index = try ThumbnailCacheDatabase(
        path: cacheRoot.appendingPathComponent("cache-index.sqlite").path
    )
    let service = ThumbnailService(
        generator: generator,
        fileStore: LocalThumbnailFileStore(rootURL: thumbnails),
        cacheIndex: index,
        clock: SystemCatalogClock(),
        budget: budget,
        spec: .current,
        maxConcurrentGenerations: concurrency,
        accessBatchSize: 32
    )
    return (service, index)
}

struct FirstVisitResult {
    let coldMilliseconds: Double
    let warmMilliseconds: Double
    let visible: Int
    let prefetch: Int
    let generatorCalls: Int
    let peakConcurrency: Int
    let cacheBytes: Int64
    let cacheEntries: Int
    let averageThumbnailBytes: Int64
    let warmCacheHits: Int
}

func runFirstVisit(
    requests: [ThumbnailRequest],
    options: Options,
    root: URL
) async throws -> FirstVisitResult {
    let visible = min(options.visible, requests.count)
    let prefetchEnd = min(requests.count, visible + options.prefetch)
    let budget = try ThumbnailCacheBudget(
        highWaterBytes: 64 * 1_048_576,
        lowWaterBytes: 48 * 1_048_576
    )
    let generator = CountingGenerator()
    let (service, index) = try makeService(
        cacheRoot: root.appendingPathComponent("first-visit", isDirectory: true),
        budget: budget,
        generator: generator,
        concurrency: options.concurrency
    )
    let clock = ContinuousClock()

    func requestVisible(in service: ThumbnailService) async throws -> [ThumbnailResult] {
        try await withThrowingTaskGroup(of: ThumbnailResult.self) { group in
            for request in requests.prefix(visible) {
                group.addTask {
                    try await service.requestThumbnail(for: request, priority: .visible)
                }
            }
            var results: [ThumbnailResult] = []
            for try await result in group {
                results.append(result)
            }
            return results
        }
    }

    let coldStart = clock.now
    var coldMilliseconds = 0.0
    try await withThrowingTaskGroup(of: (ThumbnailPriority, ThumbnailResult).self) { group in
        for request in requests.prefix(visible) {
            group.addTask {
                (.visible, try await service.requestThumbnail(for: request, priority: .visible))
            }
        }
        for request in requests[visible..<prefetchEnd] {
            group.addTask {
                (.prefetch, try await service.requestThumbnail(for: request, priority: .prefetch))
            }
        }
        var visibleDone = 0
        while let next = try await group.next() {
            if next.0 == .visible {
                visibleDone += 1
                if visibleDone == visible {
                    coldMilliseconds = milliseconds(
                        coldStart.duration(to: clock.now)
                    )
                }
            }
        }
    }
    let entriesAfterCold = try index.entries()
    let cacheBytes = try index.totalBytes()

    let warmStart = clock.now
    let warmResults = try await requestVisible(in: service)
    let warmMilliseconds = milliseconds(warmStart.duration(to: clock.now))
    let warmCacheHits = warmResults.filter(\.cacheHit).count
    let finalStats = generator.stats

    return FirstVisitResult(
        coldMilliseconds: coldMilliseconds,
        warmMilliseconds: warmMilliseconds,
        visible: visible,
        prefetch: prefetchEnd - visible,
        generatorCalls: finalStats.calls,
        peakConcurrency: finalStats.peak,
        cacheBytes: cacheBytes,
        cacheEntries: entriesAfterCold.count,
        averageThumbnailBytes: entriesAfterCold.isEmpty
            ? 0
            : cacheBytes / Int64(entriesAfterCold.count),
        warmCacheHits: warmCacheHits
    )
}

struct ScrollResult {
    let steps: Int
    let wallMilliseconds: Double
    let maxCacheBytes: Int64
    let finalCacheBytes: Int64
    let capBytes: Int64
    let finalEntries: Int
    let cancelledPrefetchTasks: Int
    let generatorCalls: Int
    let peakConcurrency: Int
}

func runSustainedScroll(
    requests: [ThumbnailRequest],
    options: Options,
    root: URL
) async throws -> ScrollResult {
    let totalItems = min(options.scrollItems, requests.count)
    let window = min(options.visible, totalItems)
    let prefetch = min(options.prefetch, max(0, totalItems - window))
    let capBytes: Int64 = Int64(options.capMiB) * 1_048_576
    let budget = try ThumbnailCacheBudget(
        highWaterBytes: capBytes,
        lowWaterBytes: capBytes * 3 / 4
    )
    let generator = CountingGenerator()
    let (service, index) = try makeService(
        cacheRoot: root.appendingPathComponent("scroll", isDirectory: true),
        budget: budget,
        generator: generator,
        concurrency: options.concurrency
    )
    let step = max(1, window / 2)
    let lastOffset = max(0, totalItems - window)
    var offsets = Array(stride(from: 0, through: lastOffset, by: step))
    if offsets.last != lastOffset {
        offsets.append(lastOffset)
    }
    var visibleTasks: [Int64: Task<ThumbnailResult, Error>] = [:]
    var prefetchTasks: [Int64: Task<Void, Never>] = [:]
    var retiredPrefetch: [Task<Void, Never>] = []
    var cancelledPrefetchTasks = 0
    var maxCacheBytes: Int64 = 0
    let clock = ContinuousClock()
    let scrollStart = clock.now

    for offset in offsets {
        let visibleEnd = min(offset + window, totalItems)
        let prefetchEnd = min(visibleEnd + prefetch, totalItems)
        let desiredPrefetchIDs = Set(
            requests[visibleEnd..<prefetchEnd].map(\.itemID)
        )
        for (itemID, task) in prefetchTasks where !desiredPrefetchIDs.contains(itemID) {
            task.cancel()
            prefetchTasks.removeValue(forKey: itemID)
            cancelledPrefetchTasks += 1
        }
        for request in requests[visibleEnd..<prefetchEnd]
        where prefetchTasks[request.itemID] == nil
            && visibleTasks[request.itemID] == nil {
            prefetchTasks[request.itemID] = Task {
                _ = try? await service.requestThumbnail(for: request, priority: .prefetch)
            }
        }
        for request in requests[offset..<visibleEnd] {
            if let prefetched = prefetchTasks.removeValue(forKey: request.itemID) {
                retiredPrefetch.append(prefetched)
            }
            if visibleTasks[request.itemID] == nil {
                visibleTasks[request.itemID] = Task {
                    try await service.requestThumbnail(for: request, priority: .visible)
                }
            }
        }
        for request in requests[offset..<visibleEnd] {
            if let task = visibleTasks.removeValue(forKey: request.itemID) {
                _ = try await task.value
            }
        }
        for task in retiredPrefetch {
            task.cancel()
            cancelledPrefetchTasks += 1
        }
        retiredPrefetch.removeAll()
        let total = try index.totalBytes()
        maxCacheBytes = max(maxCacheBytes, total)
        if total > budget.highWaterBytes {
            throw BenchError(
                "cache exceeded high-water mark: \(total) > \(budget.highWaterBytes)"
            )
        }
    }
    for task in prefetchTasks.values {
        task.cancel()
        cancelledPrefetchTasks += 1
    }
    prefetchTasks.removeAll()
    let wallMilliseconds = milliseconds(scrollStart.duration(to: clock.now))
    let finalBytes = try index.totalBytes()
    let entries = try index.entries()
    let stats = generator.stats
    if stats.peak > options.concurrency {
        throw BenchError(
            "generator peak concurrency \(stats.peak) exceeded \(options.concurrency)"
        )
    }
    return ScrollResult(
        steps: offsets.count,
        wallMilliseconds: wallMilliseconds,
        maxCacheBytes: maxCacheBytes,
        finalCacheBytes: finalBytes,
        capBytes: capBytes,
        finalEntries: entries.count,
        cancelledPrefetchTasks: cancelledPrefetchTasks,
        generatorCalls: stats.calls,
        peakConcurrency: stats.peak
    )
}

func run() async throws {
    let options = Options.fromEnvironment()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        "chidori-m2-bench-\(UUID().uuidString)",
        isDirectory: true
    )
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = try prepareSource(options: options, root: root)
    let requests = try makeRequests(for: source.urls)
    guard requests.count >= 2 else {
        throw BenchError("need at least two source images")
    }
    let visible = min(options.visible, requests.count)
    let prefetch = min(options.prefetch, max(0, requests.count - visible))
    let scrollItems = min(options.scrollItems, requests.count)

    let firstVisit = try await runFirstVisit(requests: requests, options: options, root: root)
    let scroll = try await runSustainedScroll(requests: requests, options: options, root: root)

    print("M2_BENCH")
    print("source=\(source.kind)")
    print("items=\(requests.count)")
    print("visible=\(visible)")
    print("prefetch=\(prefetch)")
    print("concurrency=\(options.concurrency)")
    print("first_visit_cold_ms=\(String(format: "%.1f", firstVisit.coldMilliseconds))")
    print("first_visit_warm_ms=\(String(format: "%.1f", firstVisit.warmMilliseconds))")
    print("first_visit_generator_calls=\(firstVisit.generatorCalls)")
    print("first_visit_peak_concurrency=\(firstVisit.peakConcurrency)")
    print("first_visit_cache_bytes=\(firstVisit.cacheBytes)")
    print("first_visit_cache_entries=\(firstVisit.cacheEntries)")
    print("first_visit_avg_thumb_bytes=\(firstVisit.averageThumbnailBytes)")
    print("first_visit_warm_cache_hits=\(firstVisit.warmCacheHits)/\(firstVisit.visible)")
    print("scroll_items=\(scrollItems)")
    print("scroll_steps=\(scroll.steps)")
    print("scroll_wall_ms=\(String(format: "%.1f", scroll.wallMilliseconds))")
    print("scroll_cap_bytes=\(scroll.capBytes)")
    print("scroll_max_cache_bytes=\(scroll.maxCacheBytes)")
    print("scroll_final_cache_bytes=\(scroll.finalCacheBytes)")
    print("scroll_final_entries=\(scroll.finalEntries)")
    print("scroll_cancelled_prefetch_tasks=\(scroll.cancelledPrefetchTasks)")
    print("scroll_generator_calls=\(scroll.generatorCalls)")
    print("scroll_peak_concurrency=\(scroll.peakConcurrency)")

    guard firstVisit.coldMilliseconds <= 2_000 else {
        throw BenchError(
            "first visit target missed: \(String(format: "%.1f", firstVisit.coldMilliseconds)) ms > 2000 ms"
        )
    }
    guard firstVisit.warmCacheHits == firstVisit.visible else {
        throw BenchError("warm visit did not hit the cache for every visible cell")
    }
    guard scroll.maxCacheBytes <= scroll.capBytes else {
        throw BenchError("sustained scroll exceeded the cache cap")
    }
    print("RESULT=PASS")
}

@main
struct M2Bench {
    static func main() async {
        do {
            try await run()
        } catch {
            print("RESULT=FAIL")
            print("error=\(error)")
            exit(1)
        }
    }
}

// Covers features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// Notes what it decodes, by the tag of `jpeg(tag:)`. The tag 9 stands for a damaged file, and
/// for 8 there isn't enough memory.
private final class RecordingDecoder: ThumbnailDecoder, @unchecked Sendable {
    static let damaged: UInt8 = 9
    static let tooMuch: UInt8 = 8

    private let lock = NSLock()
    private let beforeDecode: @Sendable () -> Void
    private var recorded: [UInt8] = []
    private var active = 0
    private var highestActive = 0

    init(beforeDecode: @escaping @Sendable () -> Void = {}) {
        self.beforeDecode = beforeDecode
    }

    /// The tags in the order in which decoding began.
    var tags: [UInt8] { lock.withLock { recorded } }
    var maxActive: Int { lock.withLock { highestActive } }

    func decodeThumbnail(_ jpeg: Data) throws(LargePhotoError) -> LargePhoto {
        let tag = jpeg[jpeg.startIndex + 4]
        lock.withLock {
            recorded.append(tag)
            active += 1
            highestActive = max(highestActive, active)
        }
        defer { lock.withLock { active -= 1 } }
        beforeDecode()
        guard tag != Self.tooMuch else {
            throw .noMemory
        }
        guard tag != Self.damaged, let size = PixelSize(width: 1, height: 1),
              let photo = LargePhoto(size: size, fullSize: size, pixels: Data([tag, tag, tag, 255])) else {
            throw .damaged
        }
        return photo
    }
}

private struct Thumbnails {
    let files = TestFileStore()
    let index = TestCacheIndex()
    let generator: TestGenerator
    let service: ThumbnailService
    let decoder: RecordingDecoder
    let decoding: ThumbnailDecoding

    /// - Parameter made: The tag of every thumbnail that the generator makes.
    /// - Parameter oneAtATime: If there is a gate, it holds the generator, which then makes
    ///   only one thumbnail at a time.
    init(
        made: UInt8 = 1, decoder: RecordingDecoder = RecordingDecoder(), maxDecodes: Int = 4,
        oneAtATime gate: TestGate? = nil
    ) throws {
        generator = TestGenerator { _, _ in
            gate?.wait()
            return jpeg(tag: made)
        }
        service = ThumbnailService(
            generator: generator, fileStore: files, cacheIndex: index, clock: FakeClock(),
            budget: try budget(high: 1_000_000, low: 500_000),
            reader: NASReader(maxReads: gate == nil ? 8 : 1))
        self.decoder = decoder
        decoding = ThumbnailDecoding(decoder: decoder, maxDecodes: maxDecodes)
    }

    /// Starts decoding a thumbnail that was just loaded.
    func decode(
        _ tag: UInt8, _ priority: CurrentThumbnailPriority = CurrentThumbnailPriority(.visible)
    ) throws -> Task<LargePhoto, any Error> {
        let item = try request(itemID: Int64(tag), path: "\(tag).jpg")
        let loaded = ThumbnailResult(data: jpeg(tag: tag), key: try key(for: item), cacheHit: true)
        return Task { try await decoding.photo(of: loaded, priority: priority, from: service) { item } }
    }

    /// Loads a thumbnail as the app does, and decodes what came.
    func load(_ item: ThumbnailRequest) async throws -> LargePhoto {
        let loaded = try await service.requestThumbnail(for: item)
        return try await decoding.photo(of: loaded, priority: CurrentThumbnailPriority(.visible), from: service) { item }
    }
}

// One after another, because a gate here blocks some of Swift's few shared threads.
@Suite(.serialized)
struct ThumbnailDecodingTests {
    @Test func onlyAFewThumbnailsAreDecodedAtOnce() async throws {
        let gate = TestGate()
        defer { gate.open() }
        let thumbnails = try Thumbnails(decoder: RecordingDecoder { gate.wait() }, maxDecodes: 2)
        let tasks = try (1...5).map { try thumbnails.decode(UInt8($0)) }
        try await waitUntil {
            await thumbnails.decoding.waitingCount == 3 && thumbnails.decoder.tags.count == 2
        }
        gate.open()
        for (number, task) in zip(1..., tasks) {
            #expect(try await task.value.pixels.first == UInt8(number))
        }
        #expect(thumbnails.decoder.maxActive == 2)
    }

    @Test func thumbnailsInViewAreDecodedBeforeThoseLoadedAhead() async throws {
        let gate = TestGate()
        defer { gate.open() }
        let thumbnails = try Thumbnails(decoder: RecordingDecoder { gate.wait() }, maxDecodes: 1)
        var tasks: [Task<LargePhoto, any Error>] = []
        for (tag, priority) in [(1, .prefetch), (2, .prefetch), (3, .visible), (4, .visible)]
            as [(UInt8, ThumbnailPriority)] {
            tasks.append(try thumbnails.decode(tag, CurrentThumbnailPriority(priority)))
            try await waitUntil {
                await thumbnails.decoding.waitingCount == Int(tag) - 1 && !thumbnails.decoder.tags.isEmpty
            }
        }
        gate.open()
        for task in tasks {
            _ = try await task.value
        }
        #expect(thumbnails.decoder.tags == [1, 3, 4, 2])
    }

    @Test func whatIsInViewWhenItsTurnComesCounts() async throws {
        let gate = TestGate()
        defer { gate.open() }
        let thumbnails = try Thumbnails(decoder: RecordingDecoder { gate.wait() }, maxDecodes: 1)
        let priorities = [.visible, .visible, .prefetch, .prefetch].map(CurrentThumbnailPriority.init)
        var tasks: [Task<LargePhoto, any Error>] = []
        for (index, priority) in priorities.enumerated() {
            tasks.append(try thumbnails.decode(UInt8(index + 1), priority))
            try await waitUntil {
                await thumbnails.decoding.waitingCount == index && !thumbnails.decoder.tags.isEmpty
            }
        }
        // While they wait, the second photo scrolls out of view and the fourth into it.
        priorities[1].value = .prefetch
        priorities[3].value = .visible
        gate.open()
        for task in tasks {
            _ = try await task.value
        }
        #expect(thumbnails.decoder.tags == [1, 4, 2, 3])
    }

    @Test func aThumbnailNobodyWaitsForIsNotDecoded() async throws {
        let gate = TestGate()
        defer { gate.open() }
        let thumbnails = try Thumbnails(decoder: RecordingDecoder { gate.wait() }, maxDecodes: 1)
        let first = try thumbnails.decode(1)
        try await waitUntil { !thumbnails.decoder.tags.isEmpty }
        let gone = try thumbnails.decode(2)
        try await waitUntil { await thumbnails.decoding.waitingCount == 1 }
        let last = try thumbnails.decode(3)
        try await waitUntil { await thumbnails.decoding.waitingCount == 2 }
        gone.cancel()
        // It leaves at once and doesn't keep its file in memory until its turn would come. It
        // had no turn to hand over, so the last one still waits.
        try await waitUntil { await thumbnails.decoding.waitingCount == 1 }
        #expect(thumbnails.decoder.tags == [1])
        gate.open()
        await #expect(throws: CancellationError.self) { try await gone.value }
        _ = try await (first.value, last.value)
        #expect(thumbnails.decoder.tags == [1, 3])
        // The free place wasn't lost either.
        _ = try await thumbnails.decode(4).value
        #expect(thumbnails.decoder.maxActive == 1)
    }

    /// The photo can scroll away just before its thumbnail would begin to wait.
    @Test func aThumbnailThatWasCanceledBeforeItWaitsLeavesAtOnce() async throws {
        let gate = TestGate()
        defer { gate.open() }
        let thumbnails = try Thumbnails(decoder: RecordingDecoder { gate.wait() }, maxDecodes: 1)
        let first = try thumbnails.decode(1)
        try await waitUntil { !thumbnails.decoder.tags.isEmpty }
        let hasLeft = TestCounter()
        let (waitingToStart, start) = AsyncStream.makeStream(of: Void.self)
        let gone = Task {
            // Cancelled before it goes on, once the test says so.
            for await _ in waitingToStart { break }
            defer { _ = hasLeft.increment() }
            let item = try request(itemID: 2, path: "2.jpg")
            let loaded = ThumbnailResult(data: jpeg(tag: 2), key: try key(for: item), cacheHit: true)
            return try await thumbnails.decoding.photo(
                of: loaded, priority: CurrentThumbnailPriority(.visible), from: thumbnails.service) { item }
        }
        gone.cancel()
        start.finish()
        try await waitUntil { hasLeft.value == 1 }
        #expect(await thumbnails.decoding.waitingCount == 0)
        gate.open()
        await #expect(throws: CancellationError.self) { try await gone.value }
        _ = try await first.value
        #expect(thumbnails.decoder.tags == [1])
    }

    @Test func aDamagedCachedThumbnailIsMadeAgain() async throws {
        let thumbnails = try Thumbnails()
        let item = try request(itemID: 1, path: "a.jpg")
        let itemKey = try key(for: item)
        try thumbnails.files.writeThumbnail(jpeg(tag: RecordingDecoder.damaged), for: itemKey)
        // Two views find the damaged file. Only the first of them replaces it.
        let found = try await thumbnails.service.requestThumbnail(for: item)
        try #require(found.cacheHit)
        for _ in 1...2 {
            let photo = try await thumbnails.decoding.photo(
                of: found, priority: CurrentThumbnailPriority(.visible), from: thumbnails.service) { item }
            #expect(photo.pixels.first == 1)
        }
        #expect(thumbnails.generator.calls().count == 1)
        #expect(try thumbnails.files.readThumbnail(for: itemKey) == jpeg(tag: 1))
        #expect(thumbnails.index.contains(itemKey))
    }

    /// Finding out where the volume is mounted can take long, and a good thumbnail shows
    /// without it.
    @Test func onlyADamagedCachedThumbnailNeedsARequest() async throws {
        let thumbnails = try Thumbnails()
        let requests = TestCounter()
        for (tag, expected) in [(UInt8(1), 0), (RecordingDecoder.damaged, 1)] {
            let item = try request(itemID: Int64(tag), path: "\(tag).jpg")
            let found = ThumbnailResult(data: jpeg(tag: tag), key: try key(for: item), cacheHit: true)
            _ = try await thumbnails.decoding.photo(
                of: found, priority: CurrentThumbnailPriority(.visible), from: thumbnails.service
            ) {
                _ = requests.increment()
                return item
            }
            #expect(requests.value == expected)
        }
    }

    /// Its photo can scroll into view while it waits to be made. If it doesn't, nobody waits for it.
    @Test(arguments: [false, true])
    func aDamagedThumbnailIsMadeAgainBeforeThoseLoadedAheadOnlyIfInView(isInView: Bool) async throws {
        let gate = TestGate()
        defer { gate.open() }
        let thumbnails = try Thumbnails(oneAtATime: gate)
        let (running, ahead) = (try request(itemID: 1, path: "running.jpg"), try request(itemID: 2, path: "ahead.jpg"))
        let first = Task { try await thumbnails.service.requestThumbnail(for: running) }
        try await waitUntil { thumbnails.generator.calls().count == 1 }
        let second = Task { try await thumbnails.service.requestThumbnail(for: ahead, priority: .prefetch) }
        try await waitUntil { await thumbnails.service.queuedJobCount == 1 }
        let priority = CurrentThumbnailPriority(.prefetch)
        let damaged = try thumbnails.decode(RecordingDecoder.damaged, priority)
        try await waitUntil { await thumbnails.service.queuedJobCount == 2 }
        if isInView { priority.value = .visible }
        gate.open()
        _ = try await (first.value, second.value, damaged.value)
        let names = thumbnails.generator.calls().map { $0.split(separator: "/").last }
        #expect(names == (isInView ? ["running.jpg", "9.jpg", "ahead.jpg"] : ["running.jpg", "ahead.jpg", "9.jpg"]))
    }

    /// Otherwise each look at the photo would read its file on the NAS again and again.
    /// The one from the cache is damaged, and the file is another one by now.
    @Test func aThumbnailMadeAgainSaysThatItShowsAnotherFile() async throws {
        let item = try request(itemID: 1, path: "a.jpg")
        let files = TestFileSystem()
        files.set("/Volumes/library", [
            FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 200, modifiedAt: 1_000),
        ])
        let service = ThumbnailService(
            generator: TestGenerator { _, _ in jpeg(tag: 2) }, fileSystem: files, fileStore: TestFileStore(),
            cacheIndex: TestCacheIndex(), clock: FakeClock(), budget: try budget(high: 1_000_000, low: 500_000))
        let decoding = ThumbnailDecoding(decoder: RecordingDecoder())
        let found = ThumbnailResult(
            data: jpeg(tag: RecordingDecoder.damaged), key: try key(for: item), cacheHit: true)
        let photo = try await decoding.photo(
            of: found, priority: CurrentThumbnailPriority(.visible), from: service) { item }
        #expect(photo.pixels.first == 2 && photo.source == .anotherFile(.init(size: 200, modifiedAt: 1_000)))
    }

    @Test func aThumbnailThatIsDamagedAgainIsMadeOnlyOnceAndNotKept() async throws {
        let thumbnails = try Thumbnails(made: RecordingDecoder.damaged)
        let item = try request(itemID: 1, path: "a.jpg")
        let itemKey = try key(for: item)
        try thumbnails.files.writeThumbnail(jpeg(tag: RecordingDecoder.damaged), for: itemKey)
        await #expect(throws: LargePhotoError.damaged) { try await thumbnails.load(item) }
        #expect(thumbnails.generator.calls().count == 1)
        #expect(!thumbnails.files.contains(itemKey))
        #expect(!thumbnails.index.contains(itemKey))

        // Now the cache has none. What was only just made isn't made a second time.
        await #expect(throws: LargePhotoError.damaged) { try await thumbnails.load(item) }
        #expect(thumbnails.generator.calls().count == 2)
        #expect(!thumbnails.files.contains(itemKey))
    }

    /// - Parameter cached: The tag of the file in the cache, if there is one.
    @Test(arguments: [nil, RecordingDecoder.tooMuch, RecordingDecoder.damaged])
    func withoutMemoryToDecodeItAGoodFileStays(cached: UInt8?) async throws {
        let thumbnails = try Thumbnails(made: RecordingDecoder.tooMuch)
        let item = try request(itemID: 1, path: "a.jpg")
        let itemKey = try key(for: item)
        if let cached {
            try thumbnails.files.writeThumbnail(jpeg(tag: cached), for: itemKey)
        }
        await #expect(throws: LargePhotoError.noMemory) { try await thumbnails.load(item) }
        #expect(thumbnails.generator.calls().count == (cached == RecordingDecoder.tooMuch ? 0 : 1))
        #expect(try thumbnails.files.readThumbnail(for: itemKey) == jpeg(tag: RecordingDecoder.tooMuch))
        #expect(thumbnails.index.contains(itemKey))
    }
}

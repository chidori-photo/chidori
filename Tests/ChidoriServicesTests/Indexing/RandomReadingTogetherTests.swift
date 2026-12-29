// Covers "Reading several photos at once changes nothing about the result" in
// features/app/scheduled-rescans.feature.
import Foundation
import GRDB
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriPersistence
@testable import ChidoriServices

/// The connection check may read any file. Which one depends on what was read before, and three that
/// are gone would count as an outage. Here each one answers, so that chance decides nothing.
private struct AnsweringNAS: VolumeConnection {
    let nas: FakeNAS

    func currentMount(of volume: Volume) -> VolumeMount? { nas.currentMount(of: volume) }
    func readFirstBytes(atPath path: String) -> UncachedReadResult { .succeeded }
}

/// Counts the reads in progress. Each takes a moment that depends on its file, so they end in
/// another order than they began.
private final class CountedReads: Sendable {
    private let state = Mutex((now: 0, most: 0, hashed: [String]()))
    private let seed: UInt64

    init(seed: UInt64) { self.seed = seed }

    var mostAtOnce: Int { state.withLock { $0.most } }

    func takeHashed() -> [String] {
        state.withLock { state in
            defer { state.hashed = [] }
            return state.hashed.sorted()
        }
    }

    func read(_ path: String, isHash: Bool) {
        state.withLock { state in
            state.now += 1
            state.most = max(state.most, state.now)
            if isHash { state.hashed.append(path) }
        }
        let number = path.utf8.reduce(seed) { $0 &* 31 &+ UInt64($1) }
        Thread.sleep(forTimeInterval: Double(number % 5) * 0.0005)
        state.withLock { $0.now -= 1 }
    }
}

/// What the catalog and the check have after one part of a run.
private struct Stage: Equatable {
    let items: [MediaItem]
    let folders: [Folder]
    let failedIDs: [Int64]
    /// This, the two below and `hashed` are left out after an outage: with several reads at once, some
    /// more had begun by then.
    let hashAttempts: Int
    let hasReachedLimit: Bool
    let twinsToRead: Set<Int64>?
    let changes: FoundChanges
    let error: String?
    /// The files that were hashed.
    let hashed: [String]
}

/// How often something happened that the test is about.
private struct Events {
    var mostAtOnce = 0
    var failures = 0
    var changedFiles = 0
    var outages = 0
    var fullLimits = 0
    var moves = 0
    var otherPhotos = 0
    var videosWithoutTool = 0

    static func + (lhs: Events, rhs: Events) -> Events {
        Events(
            mostAtOnce: max(lhs.mostAtOnce, rhs.mostAtOnce), failures: lhs.failures + rhs.failures,
            changedFiles: lhs.changedFiles + rhs.changedFiles, outages: lhs.outages + rhs.outages,
            fullLimits: lhs.fullLimits + rhs.fullLimits, moves: lhs.moves + rhs.moves,
            otherPhotos: lhs.otherPhotos + rhs.otherPhotos,
            videosWithoutTool: lhs.videosWithoutTool + rhs.videosWithoutTool
        )
    }
}

/// Makes a library, changes it on the NAS and checks it. Everything follows from the seed, but not
/// which read ends first.
private func run(seed: UInt64, reader: NASReader) async throws -> (stages: [Stage], events: Events) {
    var random = SplitMix64(seed: seed)
    var events = Events()
    let library = try MoveLibrary()
    let nas = library.nas
    let catalog = library.catalog.database
    let folders = (0..<3).map { "Library/F\($0)" }
    for folder in folders { nas.addFolders(folder) }

    struct File { var size, modified: Int64, content: Character }
    var files: [String: File] = [:]
    var number: Int64 = 0
    func put(_ file: File, _ path: String) {
        files[path] = file
        nas.addFile(path, size: file.size, modified: file.modified, content: file.content)
    }
    func newFile() -> File {
        number += 1
        let content = "0123456789abcdef".randomElement(using: &random)!
        // Half of them share a size and a time, so there are copies and twins.
        return Bool.random(using: &random)
            ? File(size: 300 + Int64.random(in: 0...1, using: &random), modified: 5_000, content: content)
            : File(size: 1_000 + number, modified: number * 10_000, content: content)
    }
    func newPath() -> String {
        number += 1
        let isVideo = Int.random(in: 0..<12, using: &random) == 0
        return folders.randomElement(using: &random)! + "/\(number)." + (isVideo ? "mkv" : "jpg")
    }
    func somePaths(_ count: ClosedRange<Int>) -> [String] {
        Array(files.keys.sorted().shuffled(using: &random).prefix(Int.random(in: count, using: &random)))
    }

    // MARK: Before

    nas.setVideoError(nil)
    for _ in 0..<45 { put(newFile(), newPath()) }
    try await library.indexEverything()
    try await library.rescanAll()
    let unread = Set(somePaths(0...25))
    let unreadIDs = try library.allItems().filter { unread.contains($0.path.displayPath) }.map(\.id)
    try await catalog.write { db in
        for id in unreadIDs {
            try db.execute(
                sql: "UPDATE media_items SET quick_hash = NULL, is_provisional = 1 WHERE id = ?", arguments: [id]
            )
        }
    }
    for path in somePaths(5...30) { try library.label(path) }

    // MARK: What changes on the NAS

    for path in somePaths(0...3) {
        nas.remove(path)
        files[path] = nil
    }
    for path in somePaths(0...8) {
        guard let file = files[path] else { continue }
        nas.remove(path)
        files[path] = nil
        put(file, newPath())
    }
    // Twins change places, which no listing shows.
    let twins = files.keys.sorted().filter { files[$0]!.size == 300 }.shuffled(using: &random)
    for (one, other) in zip(twins.prefix(4), twins.dropFirst(4).prefix(4)) {
        let (first, second) = (files[one]!, files[other]!)
        put(second, one)
        put(first, other)
    }
    for path in somePaths(0...5) { put(newFile(), path) }
    for _ in 0..<Int.random(in: 0...20, using: &random) { put(newFile(), newPath()) }
    for path in somePaths(0...3) { put(files[path]!, newPath()) }
    if Int.random(in: 0..<4, using: &random) == 0 { nas.setVideoError(.toolUnavailable) }

    // MARK: What goes wrong

    let failing = Set(somePaths(0...6))
    for path in somePaths(0...4) { nas.setUnreadable(path) }
    for path in somePaths(0...2) { nas.failLookup(of: path, .ioFailure(5)) }
    let hasOutage = Int.random(in: 0..<3, using: &random) == 0
    // After an outage, some files were read that would have had their turn only later. So none may
    // change because of that.
    let changing = Mutex(hasOutage ? [:] : Dictionary(uniqueKeysWithValues: somePaths(0...6).map { ($0, files[$0]!) }))
    let lastBeforeOutage = Mutex(hasOutage ? somePaths(1...1).first : nil)
    let changedCount = Mutex(0)
    let reads = CountedReads(seed: seed)
    nas.setBeforeMetadata { reads.read($0, isHash: false) }
    nas.setBeforeHash { path in
        reads.read(path, isHash: true)
        let isOutage = lastBeforeOutage.withLock { last in
            guard last == path else { return false }
            last = nil
            return true
        }
        if isOutage { throw ContentHashingError.unavailable }
        if failing.contains(path) { throw ContentHashingError.ioFailure(5) }
    }
    nas.setAfterReading { path in
        guard let file = changing.withLock({ $0.removeValue(forKey: path) }) else { return }
        changedCount.withLock { $0 += 1 }
        nas.addFile(path, size: file.size, modified: file.modified + 100_000, content: file.content == "a" ? "b" : "a")
    }

    // MARK: The checks

    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: nas, decoder: nas.decoder, connection: AnsweringNAS(nas: nas),
        batchSize: Int.random(in: 1...30, using: &random), contentHasher: nas, clock: library.clock, reader: reader
    )
    let labeled = try library.allItems().filter { $0.colorLabel != nil }
    var stages: [Stage] = []
    func check(_ rescan: inout ScheduledRescan) async throws -> Bool {
        var failure: String?
        var isOutage = false
        do {
            try await indexer.rescanScheduledFolders(&rescan)
        } catch {
            failure = "\(error)"
            if case IndexingError.volumeDisconnected = error { isOutage = true }
        }
        let items = try library.allItems().sorted { $0.id < $1.id }
        let failed = items.filter { rescan.hasFailed($0) }.map(\.id)
        let hashed = reads.takeHashed()
        stages.append(Stage(
            items: items, folders: try catalog.folders(), failedIDs: failed,
            hashAttempts: isOutage ? 0 : rescan.hashAttempts,
            hasReachedLimit: !isOutage && rescan.hasReachedLimit,
            twinsToRead: isOutage ? nil : rescan.twins?.toRead, changes: rescan.takeChanges(), error: failure,
            hashed: isOutage ? [] : hashed
        ))
        events.failures += failed.count
        events.outages += isOutage ? 1 : 0
        events.fullLimits += rescan.hasReachedLimit ? 1 : 0
        events.videosWithoutTool += rescan.lacksFFprobe ? 1 : 0
        return !isOutage
    }
    let limit = Bool.random(using: &random) ? Int.random(in: 0...40, using: &random) : .max
    let start = library.clock.nowMilliseconds()
    library.clock.advance(by: 1)
    var rescan = ScheduledRescan(hashingLimit: limit)
    if try await !check(&rescan) {
        rescan = ScheduledRescan(goingOnSince: start, with: rescan, hashingLimit: limit)
        _ = try await check(&rescan)
    }
    for _ in 1...3 {
        rescan = ScheduledRescan(readingWhatIsLeftAfter: rescan, hashingLimit: limit)
        if try await !check(&rescan) {
            rescan = ScheduledRescan(readingWhatIsLeftAfter: rescan, hashingLimit: limit)
            _ = try await check(&rescan)
        }
    }
    nas.setVideoError(nil)
    rescan = ScheduledRescan()
    if try await !check(&rescan) {
        rescan = ScheduledRescan(goingOnSince: start, with: rescan)
        _ = try await check(&rescan)
    }

    let after = Dictionary(uniqueKeysWithValues: try library.allItems().map { ($0.id, $0) })
    for item in labeled {
        guard let now = after[item.id] else { continue }
        if now.path != item.path { events.moves += 1 }
        if now.isMissing, files[item.path.displayPath] != nil { events.otherPhotos += 1 }
    }
    events.changedFiles = changedCount.withLock { $0 }
    events.mostAtOnce = reads.mostAtOnce
    return (stages, events)
}

/// `CHIDORI_RANDOM_SEEDS=1000 just test --filter readingSeveralPhotosAtOnce` tries more.
private let seedCount = ProcessInfo.processInfo.environment["CHIDORI_RANDOM_SEEDS"].flatMap(UInt64.init) ?? 60

@Test func readingSeveralPhotosAtOnceHasTheResultOfOneAfterTheOther() async throws {
    let total = try await withThrowingTaskGroup(of: Events.self) { group in
        for seed in 1...seedCount {
            group.addTask {
                let one = try await run(seed: seed, reader: NASReader(maxReads: 1))
                let eight = try await run(seed: seed, reader: NASReader())
                #expect(one.events.mostAtOnce == 1)
                #expect(eight.stages.count == one.stages.count, "seed \(seed)")
                let parts = zip(eight.stages, one.stages).enumerated()
                if let part = parts.first(where: { $0.element.0 != $0.element.1 }) {
                    let found = differences(part.element.0, part.element.1).joined(separator: "; ")
                    Issue.record("seed \(seed), part \(part.offset + 1): \(found)")
                }
                return eight.events
            }
        }
        return try await group.reduce(Events(), +)
    }
    print("Reading several at once:", total)
    // On a busy Mac maybe never all eight. ReadingTogetherTests holds up reads to see that limit.
    #expect((2...8).contains(total.mostAtOnce))
    // Otherwise the comparison shows nothing.
    #expect(total.failures > 100)
    #expect(total.changedFiles > 25)
    #expect(total.outages > 7)
    #expect(total.fullLimits > 25)
    #expect(total.moves > 25)
    #expect(total.otherPhotos > 25)
    #expect(total.videosWithoutTool > 5)
}

private func differences(_ eight: Stage, _ one: Stage) -> [String] {
    var found: [String] = []
    if eight.items.count != one.items.count { found.append("\(eight.items.count) items instead of \(one.items.count)") }
    for (now, expected) in zip(eight.items, one.items) where now != expected {
        func text(_ item: MediaItem) -> String {
            "\(item.id) \(item.path.displayPath) \(item.kind) \(item.fileSize) \(item.modifiedAt) "
                + "\(item.contentFingerprint?.sha256.prefix(1) ?? "-") \(item.isMissing ? "missing " : "")"
                + "\(item.isProvisional ? "provisional " : "")\(item.colorLabel?.rawValue ?? "")"
        }
        found.append("\(text(now)) instead of \(text(expected))")
        if found.count > 2 { break }
    }
    if eight.folders != one.folders { found.append("folders") }
    if eight.failedIDs != one.failedIDs { found.append("failed \(eight.failedIDs) instead of \(one.failedIDs)") }
    if eight.hashAttempts != one.hashAttempts {
        found.append("\(eight.hashAttempts) attempts instead of \(one.hashAttempts)")
    }
    if eight.hasReachedLimit != one.hasReachedLimit { found.append("limit") }
    if eight.twinsToRead != one.twinsToRead { found.append("twins to read") }
    if eight.changes != one.changes { found.append("changes to show") }
    if eight.error != one.error { found.append("\(eight.error ?? "no error") instead of \(one.error ?? "none")") }
    if eight.hashed != one.hashed { found.append("read \(eight.hashed) instead of \(one.hashed)") }
    return found
}

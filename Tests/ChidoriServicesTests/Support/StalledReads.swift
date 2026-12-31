import Foundation
import ChidoriDomain
import ChidoriServices
import TestSupport
import Testing

/// NAS reads that block their thread until the test releases them, like reads
/// of a stalled NAS. Canceling the calling task doesn't end them.
///
/// Reads are numbered from 1 in the order they start. `block()` can also stand
/// for any other call, such as a listing. A forgotten read ends by itself after
/// 3 minutes, so that it can't block the other tests forever, and fails the test. That is
/// long, because a test may hold a read while it does other work, and on a busy Mac this
/// can take most of a minute.
final class StalledReads: ContentHasher, @unchecked Sendable {
    // A lock that can also wait: `wait` gives the lock up until another thread
    // calls `broadcast`.
    private let condition = NSCondition()
    private let blocks: @Sendable (String) -> Bool
    private var started = 0
    private var ended = 0
    private var blocked: Set<Int> = []
    private var errors: [Int: any Error] = [:]
    private var mostBlocked = 0
    private var newReadsPass = false
    private var paths: [String] = []
    /// The test that made this, for an issue on a read's thread, which belongs to no test.
    private let test: TestInCharge
    /// Where the test made this. A read runs on a thread that belongs to no test.
    private let sourceLocation: SourceLocation

    /// `blocks` chooses by path which photo and fingerprint reads block.
    init(
        sourceLocation: SourceLocation = #_sourceLocation,
        blocks: @escaping @Sendable (String) -> Bool = { _ in true }
    ) {
        test = TestInCharge()
        self.sourceLocation = sourceLocation
        self.blocks = blocks
    }

    var startedCount: Int { condition.withLock { started } }
    var blockedCount: Int { condition.withLock { blocked.count } }
    /// The most reads that were blocked at the same time so far.
    var maxBlockedCount: Int { condition.withLock { mostBlocked } }
    var allEnded: Bool { condition.withLock { ended == started } }
    /// The files read so far.
    var readPaths: [String] { condition.withLock { paths } }

    func waitForRead(_ number: Int) async throws {
        try await waitUntil { self.startedCount >= number }
    }

    func waitForBlocked(_ count: Int) async throws {
        try await waitUntil { self.blockedCount == count }
    }

    /// Ends one blocked read, which then succeeds or throws `error`.
    func release(_ number: Int, throwing error: (any Error)? = nil) {
        condition.withLock {
            errors[number] = error
            blocked.remove(number)
            condition.broadcast()
        }
    }

    /// Ends the blocked read that started last.
    func releaseNewest() {
        if let newest = condition.withLock({ blocked.max() }) {
            release(newest)
        }
    }

    /// Stops blocking new reads. Those already blocked stay blocked.
    func letNewReadsPass() {
        condition.withLock { newReadsPass = true }
    }

    /// Ends every blocked read and stops blocking new ones.
    func open() {
        condition.withLock {
            newReadsPass = true
            blocked.removeAll()
            condition.broadcast()
        }
    }

    func block() throws {
        condition.lock()
        defer {
            ended += 1
            condition.unlock()
        }
        started += 1
        guard !newReadsPass else {
            return
        }
        let number = started
        blocked.insert(number)
        mostBlocked = max(mostBlocked, blocked.count)
        let end = hangDeadline()
        while blocked.contains(number), condition.wait(until: end) {}
        if blocked.remove(number) != nil {
            test.record("\(test.name): read \(number) was never released", sourceLocation: sourceLocation)
        }
        if let error = errors.removeValue(forKey: number) {
            throw error
        }
    }

    private func read(_ path: String) throws {
        condition.withLock { paths.append(path) }
        if blocks(path) {
            try block()
        }
    }

    /// Its reads of photos block. It can't read any video.
    var decoder: FakeDecoder {
        FakeDecoder(videoError: .unreadable, photo: { try self.photo(atPath: $0) })
    }

    /// The width depends on the name, so a test notices swapped results.
    private func photo(atPath path: String) throws -> PhotoMetadata {
        try read(path)
        if path.hasSuffix("broken.jpg") {
            throw ImageDecodingError.unreadable
        }
        let width = path.utf8.reduce(1) { $0 + Int($1) }
        return try PhotoMetadata(captureDate: 100, width: width, height: 50, orientation: .up)
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        try read(path)
        return try fingerprint("a")
    }
}

extension FakeMountResolver {
    /// Finds the volume at `/Volumes/Share`. While a stall is set, lookups block first.
    convenience init(stall: StalledReads?) {
        self.init(path: "/Volumes/Share")
        setStall(stall)
    }

    func setStall(_ stall: StalledReads?) {
        guard let stall else {
            return setBeforeLookup(nil)
        }
        setBeforeLookup { try? stall.block() }
    }
}

/// Lets a test decide when the time limit of the reads in progress passes.
final class ManualTimeLimit: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [@Sendable () -> Void] = []

    var waitingCount: Int { lock.withLock { waiting.count } }

    func schedule(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { waiting.append(action) }
    }

    /// Ends the time limit of every read that has started or is waiting. Reads
    /// that start later get a new one.
    func pass() {
        let actions = lock.withLock {
            defer { waiting.removeAll() }
            return waiting
        }
        for action in actions {
            action()
        }
    }
}

struct WaitTimedOut: Error, CustomStringConvertible {
    let file: String
    let line: Int

    init(file: String = #fileID, line: Int = #line) {
        self.file = file
        self.line = line
    }

    var description: String { "Gave up waiting at \(file):\(line)" }
}

/// Returns once `condition` is true, and throws if that takes far too long.
func waitUntil(
    file: String = #fileID,
    line: Int = #line,
    _ condition: @escaping @Sendable () -> Bool
) async throws {
    let deadline = ContinuousClock.now + hangLimit
    while !condition() {
        guard ContinuousClock.now < deadline else {
            throw WaitTimedOut(file: file, line: line)
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

import Foundation
import Testing
import TestSupport

/// Counts the threads of Swift's shared pool that tests hold up at the same time.
///
/// That pool has only about one thread per CPU core, and Swift never adds one for a
/// thread that is blocked. If tests blocked all of them, no task could go on, not even
/// the one that would let a thread go. `scripts/run-tests.sh` keeps the number low by
/// running only a few tests at once. This is the safety net: whoever would take the last
/// free thread doesn't wait, and the run fails with a message that says why.
///
/// `AppTestGate` and the fakes that hold up their thread use it. A new test needs nothing
/// but such a gate. A semaphore of its own wouldn't be counted.
///
/// `@unchecked Sendable` tells the compiler that `lock` protects `blocked`.
final class BlockedPoolThreads: @unchecked Sendable {
    static let shared = BlockedPoolThreads(limit: ProcessInfo.processInfo.activeProcessorCount - 1)

    /// How many a single test may hold up: all that GitHub's Mac can spare. It has three cores and
    /// runs one test at a time. The limit is the same on every Mac, so that a test which needs
    /// more doesn't fail only there (`ReadGate.pass(insteadOf:)`).
    static let limitPerTest = 2

    private let limit: Int
    private let lock = NSLock()
    /// The test of each blocked thread.
    private var holders: [TestInCharge] = []

    init(limit: Int) {
        self.limit = limit
    }

    /// Runs `wait`, which blocks the current thread, unless that is the pool's last free
    /// one or the test holds up too many. Other threads don't count, such as those of
    /// `NASReader`.
    func hold(for test: TestInCharge, _ wait: () throws -> Void) rethrows {
        guard Self.isOnPoolThread else {
            return try wait()
        }
        let problem: Comment? = lock.withLock {
            if holders.count(where: { $0.id == test.id }) >= Self.limitPerTest {
                return """
                    \(test.name) would hold up more than \(Self.limitPerTest) threads of Swift's shared \
                    pool. GitHub's Mac has no more to spare. Let one go on first, as \
                    `ReadGate.pass(insteadOf:)` does.
                    """
            }
            if holders.count >= limit {
                return """
                    \(test.name) would hold up the last free thread of Swift's shared pool. Others are \
                    held up by \(holders.map(\.name).joined(separator: ", ")). Run the tests with \
                    `just test`, which runs only a few at once. A test that has ended must let its \
                    threads go, also when it fails.
                    """
            }
            holders.append(test)
            return nil
        }
        if let problem {
            return test.record(problem)
        }
        defer {
            lock.withLock {
                if let index = holders.firstIndex(where: { $0 === test }) { holders.remove(at: index) }
            }
        }
        try wait()
    }

    /// Dispatch runs Swift's shared pool as a queue with this name. Nothing public tells
    /// the pool's threads apart; if the name changes, `theLastFreeThreadIsNotHeldUp` fails.
    private static var isOnPoolThread: Bool {
        String(cString: __dispatch_queue_get_label(nil)).hasSuffix(".cooperative")
    }
}

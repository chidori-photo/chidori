import Foundation
import Testing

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
    /// At least three, because a few tests hold up that many by themselves. GitHub's Mac has
    /// only three cores, but runs one test at a time.
    static let shared = BlockedPoolThreads(limit: max(3, ProcessInfo.processInfo.activeProcessorCount - 1))

    private let limit: Int
    private let lock = NSLock()
    private var blocked = 0

    init(limit: Int) {
        self.limit = limit
    }

    /// Runs `wait`, which blocks the current thread, unless that is the pool's last free
    /// one. Other threads don't count, such as those of `NASReader`.
    func hold(for testName: String, _ wait: () throws -> Void) rethrows {
        guard Self.isOnPoolThread else {
            return try wait()
        }
        let mayWait = lock.withLock {
            guard blocked < limit else { return false }
            blocked += 1
            return true
        }
        guard mayWait else {
            Issue.record("""
                \(testName) would hold up the last free thread of Swift's shared pool, where tests \
                already hold up \(limit). Run the tests with `just test`, which runs only a few at \
                once, or let this test hold up fewer threads.
                """)
            return
        }
        defer { lock.withLock { blocked -= 1 } }
        try wait()
    }

    /// Dispatch runs Swift's shared pool as a queue with this name. Nothing public tells
    /// the pool's threads apart; if the name changes, `theLastFreeThreadIsNotHeldUp` fails.
    private static var isOnPoolThread: Bool {
        String(cString: __dispatch_queue_get_label(nil)).hasSuffix(".cooperative")
    }
}

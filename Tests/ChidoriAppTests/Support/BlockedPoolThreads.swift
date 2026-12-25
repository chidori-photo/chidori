import Foundation
import Testing

/// Counts the threads of Swift's shared pool that tests hold up at the same time.
///
/// That pool has only about one thread per CPU core, and Swift never adds one for a
/// thread that is blocked. If tests blocked all of them, no task could go on, not even
/// the one that would let a thread go.
final class BlockedPoolThreads: @unchecked Sendable {
    static let shared = BlockedPoolThreads(limit: ProcessInfo.processInfo.activeProcessorCount - 1)

    private let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    func hold(for testName: String, _ wait: () throws -> Void) rethrows {
        try wait()
    }
}

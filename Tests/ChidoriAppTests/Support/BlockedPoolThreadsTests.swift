import Foundation
import Testing
import TestSupport

/// Each of these holds up a thread of Swift's shared pool, and there are twice as many of
/// them as threads. If all ran at once, none would find a thread to go on.
@MainActor
@Test(arguments: 1...2 * ProcessInfo.processInfo.activeProcessorCount)
func manyTestsCanHoldUpAThreadEach(number: Int) async {
    let gate = AppTestGate()
    let entered = OpenCounter()
    let read = Task.detached {
        entered.increment()
        gate.blockUntilOpen()
    }
    await waitUntil { entered.value == 1 }
    gate.open()
    await read.value
}

/// `@concurrent` runs this on a thread of the shared pool.
@concurrent
@Test func theLastFreeThreadIsNotHeldUp() async {
    let threads = BlockedPoolThreads(limit: 1)
    var waits: [String] = []
    threads.hold(for: TestInCharge()) {
        waits.append("one")
        withKnownIssue {
            threads.hold(for: TestInCharge()) { waits.append("two") }
        } matching: { issue in
            // Also the one that holds up the others.
            issue.comments.contains { $0.rawValue.contains("held up by theLastFreeThreadIsNotHeldUp()") }
        }
    }
    #expect(waits == ["one"])
    threads.hold(for: TestInCharge()) { waits.append("three") }
    #expect(waits == ["one", "three"], "a thread that went on counts no more")
}

/// On a Mac with many cores, only this tells that a test would fail on GitHub's.
@concurrent
@Test func aTestHoldsUpNoMoreThreadsThanGitHubsMacCanSpare() async {
    let threads = BlockedPoolThreads(limit: 100)
    var waits: [String] = []
    threads.hold(for: TestInCharge()) {
        threads.hold(for: TestInCharge()) {
            waits.append("two")
            withKnownIssue {
                threads.hold(for: TestInCharge()) { waits.append("three") }
            } matching: { issue in
                issue.comments.contains { $0.rawValue.contains("more than 2 threads") }
            }
        }
    }
    #expect(waits == ["two"])
}

/// Otherwise this would wait until the gate gives up, because nothing opens it. The issue
/// belongs to this test although the thread doesn't, or it wouldn't be a known one.
@Test func aGateDoesNotHoldUpTheLastFreeThread() async {
    await withKnownIssue {
        let gate = AppTestGate(threads: BlockedPoolThreads(limit: 0))
        await Task.detached { gate.blockUntilOpen() }.value
        // Nothing waits at an open one, so it is no reason for a report.
        gate.open()
        await Task.detached { gate.blockUntilOpen() }.value
    } matching: { issue in
        issue.comments.contains { $0.rawValue.contains("last free thread") }
    }
}

/// The reads of `NASReader`, for example, have threads of their own.
@MainActor
@Test func threadsOutsideThePoolMayAlwaysBeHeldUp() {
    var hasWaited = false
    BlockedPoolThreads(limit: 0).hold(for: TestInCharge()) { hasWaited = true }
    #expect(hasWaited)
}

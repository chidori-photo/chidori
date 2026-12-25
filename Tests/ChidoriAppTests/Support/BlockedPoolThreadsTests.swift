import Foundation
import Testing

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
    threads.hold(for: "one") {
        waits.append("one")
        withKnownIssue {
            threads.hold(for: "two") { waits.append("two") }
        } matching: { issue in
            issue.comments.contains { $0.rawValue.contains("two") }
        }
    }
    #expect(waits == ["one"])
    threads.hold(for: "three") { waits.append("three") }
    #expect(waits == ["one", "three"], "a thread that went on counts no more")
}

/// Otherwise this would wait until the gate gives up, because nothing opens it.
@concurrent
@Test func aGateDoesNotHoldUpTheLastFreeThread() async {
    let gate = AppTestGate(threads: BlockedPoolThreads(limit: 0))
    withKnownIssue {
        gate.blockUntilOpen()
    } matching: { issue in
        issue.comments.contains { $0.rawValue.contains("last free thread") }
    }

    // Nothing waits at an open one, so it is no reason for a report.
    gate.open()
    gate.blockUntilOpen()
}

/// The reads of `NASReader`, for example, have threads of their own.
@MainActor
@Test func threadsOutsideThePoolMayAlwaysBeHeldUp() {
    var hasWaited = false
    BlockedPoolThreads(limit: 0).hold(for: "one") { hasWaited = true }
    #expect(hasWaited)
}

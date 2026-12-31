import Foundation
import Testing

/// The test that made this, for what happens later on a thread that belongs to no test.
///
/// Swift Testing finds the test of an issue through a value of the current task. Threads that
/// the app starts don't have it, and an issue there counts for a test "«unknown»". A task gets
/// the values of the one that starts it. So this starts one, which waits for issues.
public final class TestInCharge: Sendable {
    public let name: String
    /// Differs between the cases of a test with arguments, which can run side by side.
    public let id: String
    private let issues: AsyncStream<@Sendable () -> Void>.Continuation

    public init() {
        name = Test.current?.name ?? "a test"
        id = "\(Test.current.map { "\($0.id)" } ?? "") \(Test.Case.current.map { String(reflecting: $0) } ?? "")"
        let (reports, issues) = AsyncStream<@Sendable () -> Void>.makeStream()
        self.issues = issues
        Task(executorPreference: OwnThread.shared) {
            for await report in reports { report() }
        }
    }

    deinit { issues.finish() }

    /// Returns once it is recorded, so that the test can't end before.
    public func record(_ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        let isRecorded = DispatchSemaphore(value: 0)
        issues.yield {
            Issue.record(comment, sourceLocation: sourceLocation)
            isRecorded.signal()
        }
        isRecorded.wait()
    }
}

/// Runs tasks outside of Swift's shared pool, whose threads may all be busy or blocked.
private final class OwnThread: TaskExecutor {
    static let shared = OwnThread()
    private let queue = DispatchQueue(label: "chidori.tests.issues")

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}

import Foundation

/// Why `NASReader` gave up on a read.
public enum NASReadError: Error, Equatable, Sendable {
    /// The read took longer than the time limit, or no thread became free for
    /// it in that time.
    case timedOut
}

/// Runs calls that can block on a stalled NAS, so that nothing else has to
/// wait for them (decision 0016).
///
/// Nothing can end a blocked system call. So each read gets a thread of its
/// own, and the caller stops waiting for it when the time limit passes or the
/// calling task is canceled. The read is then *stuck*: it keeps its thread
/// until macOS ends the call, and its late result is dropped.
///
/// The threads don't come from Swift's shared pool. That has only about one
/// thread per CPU core, so a few blocked reads would stop all background work.
/// Dispatch queues don't help either, because blocked work on them also uses up
/// a limited number of shared threads.
///
/// - `maxReads` limits the reads in progress. Others wait for their turn.
/// - `maxThreads` limits reads in progress and stuck reads together, so pausing
///   and resuming during a stall can't pile up threads. Once it is reached, new
///   reads wait for a stuck one to end, but no longer than the time limit.
///
/// Each kind of work can have its own instance, so that one can't take the
/// other's turns.
///
/// `@unchecked Sendable` tells the compiler that `lock` protects all mutable
/// state here and in `PendingRead`.
public final class NASReader: @unchecked Sendable {
    /// 16 at once were fastest (docs/benchmarks/index-reads.md).
    public let maxReads: Int
    private let maxThreads: Int
    private let qualityOfService: QualityOfService
    private let afterTimeLimit: @Sendable (@escaping @Sendable () -> Void) -> Void

    private let lock = NSLock()
    private var waiting: [PendingRead] = []
    private var running = 0
    private var stuck = 0

    /// - Parameter qualityOfService: How important the work is to macOS.
    ///   `.utility` lets everything the user waits for go first.
    public convenience init(
        maxReads: Int = 16,
        maxThreads: Int = 64,
        qualityOfService: QualityOfService = .userInitiated,
        timeLimit: DispatchTimeInterval = .seconds(60),
        makesWayFor userWaits: UserWaits? = nil
    ) {
        let timer = DispatchQueue(label: "chidori.nas-reader.time-limit", qos: .userInitiated)
        self.init(
            maxReads: maxReads, maxThreads: maxThreads, qualityOfService: qualityOfService
        ) { action in
            timer.asyncAfter(deadline: .now() + timeLimit, execute: action)
        }
    }

    /// Internal test hook: `afterTimeLimit` runs a closure once the time limit
    /// has passed.
    init(
        maxReads: Int,
        maxThreads: Int,
        qualityOfService: QualityOfService = .userInitiated,
        makesWayFor userWaits: UserWaits? = nil,
        afterTimeLimit: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        self.maxReads = max(1, maxReads)
        self.maxThreads = max(1, maxThreads)
        self.qualityOfService = qualityOfService
        self.afterTimeLimit = afterTimeLimit
    }

    /// Reads in progress that a caller still waits for.
    var runningCount: Int { lock.withLock { running } }
    var stuckCount: Int { lock.withLock { stuck } }
    var waitingCount: Int { lock.withLock { waiting.count } }

    /// Runs blocking `work` on a thread of its own and waits for its result.
    ///
    /// Throws what `work` throws, `NASReadError.timedOut` when the time limit
    /// passes, or `CancellationError` as soon as the calling task is canceled.
    public func read<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let read = TypedRead(work)
        return try await withTaskCancellationHandler {
            // A continuation is the suspended caller. It must be resumed
            // exactly once; `PendingRead.state` makes sure of that.
            try await withCheckedThrowingContinuation { continuation in
                submit(read, for: continuation)
            }
        } onCancel: {
            // Can run at any time and on any thread, even before `submit`.
            giveUp(on: read, error: CancellationError())
        }
    }

    private func submit<Value>(
        _ read: TypedRead<Value>,
        for continuation: CheckedContinuation<Value, any Error>
    ) {
        let isCanceled = lock.withLock {
            guard read.state == .waiting else {
                return true
            }
            read.continuation = continuation
            waiting.append(read)
            return false
        }
        guard !isCanceled else {
            continuation.resume(throwing: CancellationError())
            return
        }
        startWaitingReads()
        if lock.withLock({ read.state == .waiting }) {
            limitTime(of: read, in: .waiting)
        }
    }

    private func startWaitingReads() {
        let started = lock.withLock {
            let free = max(0, min(maxReads - running, maxThreads - running - stuck))
            let next = Array(waiting.prefix(free))
            waiting.removeFirst(next.count)
            running += next.count
            for read in next {
                read.state = .running
            }
            return next
        }
        for read in started {
            limitTime(of: read, in: .running)
            // Starting a thread takes far less time than one trip to the NAS,
            // so there is no need to keep idle threads for the next read.
            let thread = Thread { [self] in
                read.run { finish(read) }
            }
            thread.name = "chidori.nas-reader"
            thread.qualityOfService = qualityOfService
            thread.start()
        }
    }

    /// Gives up on a read if it is still in `state` when the time limit passes.
    /// `weak` keeps the timer from holding on to finished reads and results.
    private func limitTime(of read: PendingRead, in state: PendingRead.State) {
        afterTimeLimit { [weak self, weak read] in
            if let self, let read {
                giveUp(on: read, in: state, error: NASReadError.timedOut)
            }
        }
    }

    /// Ends the caller's wait. A read that is already running becomes stuck.
    private func giveUp(
        on read: PendingRead,
        in expected: PendingRead.State? = nil,
        error: any Error
    ) {
        let resume: (() -> Void)? = lock.withLock {
            guard expected == nil || read.state == expected else {
                return nil
            }
            switch read.state {
            case .waiting:
                waiting.removeAll { $0 === read }
                read.state = .ended
            case .running:
                running -= 1
                stuck += 1
                read.state = .stuck
            case .stuck, .ended:
                return nil
            }
            return read.takeCaller(failingWith: error)
        }
        startWaitingReads()
        resume?()
    }

    /// Frees the thread's place before the caller goes on, so that the caller's
    /// next read finds it.
    private func finish(_ read: PendingRead) {
        let resume = lock.withLock {
            if read.state == .running {
                running -= 1
            } else {
                stuck -= 1
            }
            read.state = .ended
            return read.takeCaller(failingWith: nil)
        }
        startWaitingReads()
        resume?()
    }
}

/// One read and its suspended caller. `NASReader.lock` protects all of it,
/// except for `run`, which only the read's own thread calls.
///
/// This base class lets reads with different result types wait in one array.
private class PendingRead: @unchecked Sendable {
    enum State {
        case waiting
        case running
        case stuck
        case ended
    }

    var state = State.waiting

    func run(then done: () -> Void) {}

    /// Forgets the caller and returns a closure that resumes it with `error`
    /// or, without one, with the read's own result. Nil if there is no caller,
    /// because it was already resumed or hasn't been suspended yet.
    func takeCaller(failingWith error: (any Error)?) -> (() -> Void)? { nil }
}

private final class TypedRead<Value: Sendable>: PendingRead, @unchecked Sendable {
    var continuation: CheckedContinuation<Value, any Error>?
    private let work: @Sendable () throws -> Value
    private var result: Result<Value, any Error>?

    init(_ work: @escaping @Sendable () throws -> Value) {
        self.work = work
    }

    override func run(then done: () -> Void) {
        result = Result { try work() }
        done()
    }

    override func takeCaller(failingWith error: (any Error)?) -> (() -> Void)? {
        guard let continuation, let result = error.map({ .failure($0) }) ?? result else {
            return nil
        }
        self.continuation = nil
        return { continuation.resume(with: result) }
    }
}

import Foundation

/// Why `NASReader` gave up on a read.
public enum NASReadError: Error, Equatable, Sendable {
    /// The read took longer than the time limit, or no thread became free for
    /// it in that time.
    case timedOut
}

/// What the reads of a `NASReader` wait for.
public enum NASWait: Equatable, Sendable {
    /// For thumbnails in view or a large photo, which come first.
    case thumbnails
    /// The NAS hasn't answered for a while.
    case answer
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
/// A reader for work in the background can make way for what the user waits for. No new read
/// starts then, and those in progress just end. But a read makes way for only two seconds
/// (`UserWaits`). Then it goes ahead, as long as it is the only one of its reader. So the work
/// always gets on, however long the user scrolls and whatever is stuck.
///
/// Work with many reads one after another would still take two seconds longer for each of them.
/// With `readsPerTurn`, only the first read of a turn makes way. Once that has started, however
/// long it had to wait, those after it go ahead at once. So only the number of reads decides how
/// much longer the work can take, not what the user does.
///
/// `@unchecked Sendable` tells the compiler that `lock` protects all mutable
/// state here and in `PendingRead`.
public final class NASReader: @unchecked Sendable {
    /// 16 at once were fastest (docs/benchmarks/index-reads.md).
    public let maxReads: Int
    private let maxThreads: Int
    private let qualityOfService: QualityOfService
    private let afterTimeLimit: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let userWaits: UserWaits?
    private let readsPerTurn: Int

    private let lock = NSLock()
    private var waiting: [PendingRead] = []
    private var running = 0
    private var stuck = 0
    /// How many reads may still start without making way, because one before them did.
    private var readsLeftInTurn = 0
    /// How many reads have started so far.
    private var startCount = 0
    /// When a read last started or the NAS last answered one.
    private var lastProgressAt = ContinuousClock.now
    /// Without an answer for this long, the reads count as waiting for the NAS. Most take a few
    /// milliseconds.
    private static let usualAnswer = Duration.seconds(5)

    /// - Parameters:
    ///   - qualityOfService: How important the work is to macOS. `.utility` is for what may take
    ///     several times as long, such as copying the catalog on the Mac. Calls to the NAS are
    ///     slowed down most (docs/benchmarks/fingerprint-reads.md).
    ///   - userWaits: What to make way for, if this is work in the background.
    ///   - readsPerTurn: How many reads start for each one that made way, itself included.
    public convenience init(
        maxReads: Int = 16,
        maxThreads: Int = 64,
        qualityOfService: QualityOfService = .userInitiated,
        timeLimit: DispatchTimeInterval = .seconds(60),
        makesWayFor userWaits: UserWaits? = nil,
        readsPerTurn: Int = 1
    ) {
        let timer = DispatchQueue(label: "chidori.nas-reader.time-limit", qos: .userInitiated)
        self.init(
            maxReads: maxReads, maxThreads: maxThreads, qualityOfService: qualityOfService,
            makesWayFor: userWaits, readsPerTurn: readsPerTurn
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
        readsPerTurn: Int = 1,
        afterTimeLimit: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void
    ) {
        self.maxReads = max(1, maxReads)
        self.maxThreads = max(1, maxThreads)
        self.qualityOfService = qualityOfService
        self.afterTimeLimit = afterTimeLimit
        self.userWaits = userWaits
        self.readsPerTurn = max(1, readsPerTurn)
        userWaits?.whenOver { [weak self] in self?.startWaitingReads() }
    }

    /// Reads in progress that a caller still waits for.
    var runningCount: Int { lock.withLock { running } }
    /// Reads that nobody waits for anymore, but that still have a thread.
    var stuckCount: Int { lock.withLock { stuck } }
    var waitingCount: Int { lock.withLock { waiting.count } }

    /// What the reads here wait for, or nil if they get on or there are none.
    func wait(at now: ContinuousClock.Instant = .now) -> NASWait? {
        lock.withLock {
            if !waiting.isEmpty, isMakingWay { return .thumbnails }
            let hasReads = running > 0 || !waiting.isEmpty
            return hasReads && now - lastProgressAt > Self.usualAnswer ? .answer : nil
        }
    }

    /// How many files a check for changes may read at once. Ask again before each read.
    ///
    /// 8 at once were fastest for fingerprints (docs/benchmarks/fingerprint-reads.md). While the
    /// user waits for something, it is one. Otherwise 8 would line up, make way for two seconds
    /// together, and then go ahead one right after the other.
    var maxReadsOfACheck: Int { isMakingWay ? 1 : min(8, maxReads) }
    /// The same for asking folders for their modification times. More than 16 at once are hardly faster
    /// (docs/benchmarks/folder-times.md).
    var maxFolderTimesOfACheck: Int { isMakingWay ? 1 : maxReads }

    /// Runs blocking `work` on a thread of its own and waits for its result.
    ///
    /// Throws what `work` throws, `NASReadError.timedOut` when the time limit
    /// passes, or `CancellationError` as soon as the calling task is canceled.
    ///
    /// - Parameter wantedSince: Asked whenever a place is free: since when the user has been
    ///   waiting for this, or nil if nobody does yet. The one wanted for longest starts first,
    ///   and those that nobody waits for start last, in the order they came.
    public func read<Value: Sendable>(
        wantedSince: @escaping @Sendable () -> ContinuousClock.Instant? = { nil },
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        let read = TypedRead(wantedSince: wantedSince, work)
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
        lock.withLock {
            if read.state == .waiting {
                limitWait(of: read)
            }
        }
    }

    private func startWaitingReads() {
        let (started, makingWay) = lock.withLock {
            var started: [PendingRead] = []
            while let next = indexOfNextRead() {
                let read = waiting.remove(at: next)
                read.state = .running
                running += 1
                startCount += 1
                if readsLeftInTurn > 0 {
                    readsLeftInTurn -= 1
                } else if read.hasToMakeWay {
                    readsLeftInTurn = readsPerTurn - 1
                }
                lastProgressAt = .now
                limitTime(of: read)
                started.append(read)
            }
            var makingWay: [PendingRead] = []
            if isMakingWay {
                makingWay = waiting.filter { !$0.hasToMakeWay }
                for read in makingWay {
                    read.hasToMakeWay = true
                }
            }
            return (started, makingWay)
        }
        for read in makingWay {
            userWaits?.afterLongestDelay { [weak self, weak read] in
                if let self, let read {
                    lock.withLock { read.hasMadeWay = true }
                    startWaitingReads()
                }
            }
        }
        for read in started {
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

    /// Whether the user waits for something that comes before the reads here.
    private var isMakingWay: Bool { userWaits?.isWaiting ?? false }

    /// Which of `waiting` may start now, or nil if none may. The caller holds the lock.
    private func indexOfNextRead() -> Int? {
        guard !waiting.isEmpty, running < maxReads, running + stuck < maxThreads else {
            return nil
        }
        if isMakingWay {
            guard running == 0 else {
                return nil
            }
            if readsLeftInTurn == 0 {
                return waiting.firstIndex { $0.hasMadeWay }
            }
        }
        var next = 0
        var longest: ContinuousClock.Instant?
        for (index, read) in waiting.enumerated() {
            if let since = read.wantedSince(), longest.map({ since < $0 }) ?? true {
                (next, longest) = (index, since)
            }
        }
        return next
    }

    /// Gives up on a read if no other could start either for as long as the time limit, because
    /// stuck ones have all threads. In a line that moves, and while it makes way, a read just
    /// waits. That says nothing about the NAS.
    ///
    /// The caller holds the lock, here and in `limitTime`. So the limits pass in the order in
    /// which they began: a stuck read makes room before those behind it would give up.
    private func limitWait(of read: PendingRead) {
        let before = startCount
        afterTimeLimit { [weak self, weak read] in
            guard let self, let read else {
                return
            }
            let mayStillStart = lock.withLock {
                guard read.state == .waiting,
                      startCount != before || isMakingWay && running + stuck < maxThreads else {
                    return false
                }
                limitWait(of: read)
                return true
            }
            if !mayStillStart {
                giveUp(on: read, in: .waiting, error: NASReadError.timedOut)
            }
        }
    }

    /// Gives up on a read if it is still running when the time limit passes.
    /// `weak` keeps the timer from holding on to finished reads and results.
    private func limitTime(of read: PendingRead) {
        afterTimeLimit { [weak self, weak read] in
            if let self, let read {
                giveUp(on: read, in: .running, error: NASReadError.timedOut)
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
            lastProgressAt = .now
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
    /// Whether it had to make way before it could start, and whether it did so for long enough.
    var hasToMakeWay = false
    var hasMadeWay = false
    let wantedSince: @Sendable () -> ContinuousClock.Instant?

    init(wantedSince: @escaping @Sendable () -> ContinuousClock.Instant?) {
        self.wantedSince = wantedSince
    }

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

    init(
        wantedSince: @escaping @Sendable () -> ContinuousClock.Instant?,
        _ work: @escaping @Sendable () throws -> Value
    ) {
        self.work = work
        super.init(wantedSince: wantedSince)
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

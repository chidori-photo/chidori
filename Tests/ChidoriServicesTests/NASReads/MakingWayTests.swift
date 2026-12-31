// Covers indexing that makes way for what the user waits for in
// features/indexing/making-way.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// A reader for work in the background, whose times pass when the test says so.
private struct Background {
    let longestDelay = ManualTimeLimit()
    let timeLimit = ManualTimeLimit()
    let gracePeriod = ManualTimeLimit()
    let userWaits: UserWaits
    let reader: NASReader

    init(maxReads: Int = 16, maxThreads: Int = 64, readsPerTurn: Int = 1, hasGracePeriod: Bool = false) {
        let userWaits = UserWaits { [longestDelay] in
            longestDelay.schedule($0)
        } afterGracePeriod: { [gracePeriod] in
            hasGracePeriod ? gracePeriod.schedule($0) : $0()
        }
        self.userWaits = userWaits
        reader = NASReader(
            maxReads: maxReads, maxThreads: maxThreads, makesWayFor: userWaits, readsPerTurn: readsPerTurn
        ) { [timeLimit] in timeLimit.schedule($0) }
    }

    func startWaiting() -> UserWaits.Wait {
        let wait = userWaits.makeWait()
        wait.set(isWaiting: true)
        return wait
    }
}

@Suite(.timeLimit(.minutes(1)))
struct MakingWayTests {
    private let stall = StalledReads()

    private func startReads(_ count: Int, on background: Background) -> [Task<Void, any Error>] {
        (0..<count).map { _ in
            Task { [stall] in try await background.reader.read { try stall.block() } }
        }
    }

    @Test func theDetailsLearnWhatReadsWaitFor() async throws {
        defer { stall.open() }
        let background = Background(maxReads: 1)
        #expect(background.reader.wait(at: .now + .seconds(60)) == nil, "nothing is read")
        let running = startReads(1, on: background)
        try await stall.waitForBlocked(1)
        #expect(background.reader.wait() == nil, "every read takes a moment")
        #expect(background.reader.wait(at: .now + .seconds(6)) == .answer)

        let wait = background.startWaiting()
        let held = startReads(1, on: background)
        try await waitUntil { background.longestDelay.waitingCount == 1 }
        #expect(background.reader.wait() == .thumbnails)
        wait.set(isWaiting: false)
        stall.open()
        for task in running + held { try await task.value }
        #expect(background.reader.wait(at: .now + .seconds(60)) == nil)
    }

    @Test func noReadStartsWhileTheUserWaitsAndAllGoOnAfterwards() async throws {
        defer { stall.open() }
        let background = Background(maxReads: 2)
        let running = startReads(1, on: background)
        try await stall.waitForBlocked(1)
        let first = background.startWaiting()
        let second = background.startWaiting()
        let waitedAtStart = Mutex<[Bool]>([])
        let held = (0..<3).map { _ in
            Task {
                try await background.reader.read { [userWaits = background.userWaits] in
                    waitedAtStart.withLock { $0.append(userWaits.isWaiting) }
                }
            }
        }
        // The one in progress just ends.
        try await waitUntil { background.longestDelay.waitingCount == 3 }
        stall.open()
        for task in running { try await task.value }
        first.set(isWaiting: false)
        #expect(background.reader.waitingCount == 3, "something else is still awaited")

        second.set(isWaiting: false)
        for task in held { try await task.value }
        #expect(waitedAtStart.withLock { $0 } == [false, false, false])
    }

    /// Scrolling on gives up the old thumbnails a moment before the new ones are asked for.
    @Test func noReadStartsBetweenTwoWaitsInARow() async throws {
        let background = Background(hasGracePeriod: true)
        stall.open()
        let old = background.startWaiting()
        let held = startReads(2, on: background)
        try await waitUntil { background.longestDelay.waitingCount == 2 }
        old.set(isWaiting: false)
        // Nor one that comes just then.
        let late = startReads(1, on: background)
        try await waitUntil { background.longestDelay.waitingCount == 3 }
        #expect(background.userWaits.isWaiting)

        let new = background.startWaiting()
        background.gracePeriod.pass()
        #expect(background.userWaits.isWaiting)
        #expect(background.reader.waitingCount == 3)
        #expect(stall.startedCount == 0)
        new.set(isWaiting: false)
        #expect(background.reader.waitingCount == 3)
        background.gracePeriod.pass()
        for task in held + late { try await task.value }
        #expect(!background.userWaits.isWaiting)
    }

    /// While the user scrolls past many windows, the moment after one of them can end in that
    /// after the next.
    @Test func eachWaitHasAGracePeriodOfItsOwn() {
        let ends = Mutex<[@Sendable () -> Void]>([])
        let userWaits = UserWaits { _ in } afterGracePeriod: { end in ends.withLock { $0.append(end) } }
        for _ in 1...2 {
            let wait = userWaits.makeWait()
            wait.set(isWaiting: true)
            wait.set(isWaiting: false)
        }
        let actions = ends.withLock { $0 }
        #expect(actions.count == 2)
        actions.first?()
        #expect(userWaits.isWaiting)
        actions.last?()
        #expect(!userWaits.isWaiting)
    }

    @Test func aGracePeriodTakesAsLongAsItWasSetTo() async throws {
        for (gracePeriod, ends) in [(DispatchTimeInterval.never, false), (.nanoseconds(1), true)] {
            let userWaits = UserWaits(longestDelay: .milliseconds(1), gracePeriod: gracePeriod)
            let wait = userWaits.makeWait()
            wait.set(isWaiting: true)
            wait.set(isWaiting: false)
            // On the same queue, so a grace period without any length is over before.
            await withCheckedContinuation { later in userWaits.afterLongestDelay { later.resume() } }
            if ends {
                try await waitUntil { !userWaits.isWaiting }
            } else {
                #expect(userWaits.isWaiting)
            }
        }
    }

    /// The share that is left to the background, however long the user waits.
    @Test func whoMadeWayForLongEnoughGoesAheadOneAtATime() async throws {
        defer { stall.open() }
        let background = Background()
        let wait = background.startWaiting()
        let tasks = startReads(4, on: background)
        try await waitUntil { background.longestDelay.waitingCount == 4 }
        #expect(stall.startedCount == 0)
        background.longestDelay.pass()
        for number in 1...4 {
            try await stall.waitForRead(number)
            #expect(background.reader.waitingCount == 4 - number)
            stall.release(number)
        }
        for task in tasks { try await task.value }
        #expect(stall.maxBlockedCount == 1)

        // The next one has to make way again.
        let next = startReads(1, on: background)
        try await waitUntil { background.longestDelay.waitingCount == 1 }
        #expect(stall.startedCount == 4)
        wait.set(isWaiting: false)
        try await stall.waitForRead(5)
        stall.open()
        for task in next { try await task.value }
    }

    /// So work that reads one after another makes way for a part of its reads only, also if the
    /// user waits again and again.
    @Test func afterOneThatMadeWayTheRestOfItsTurnGoesOnWithout() async throws {
        defer { stall.open() }
        let background = Background(readsPerTurn: 3)
        let first = background.startWaiting()
        let job = Task { [stall] in
            for _ in 1...7 { try await background.reader.read { try stall.block() } }
        }
        try await waitUntil { background.longestDelay.waitingCount == 1 }
        #expect(stall.startedCount == 0)

        // Less than two seconds count as well.
        first.set(isWaiting: false)
        try await stall.waitForRead(1)
        let second = background.startWaiting()
        for number in 1...2 {
            stall.release(number)
            try await stall.waitForRead(number + 1)
        }
        stall.release(3)
        try await waitUntil { background.longestDelay.waitingCount == 2 }
        #expect(stall.startedCount == 3)

        background.longestDelay.pass()
        for number in 4...5 {
            try await stall.waitForRead(number)
            stall.release(number)
        }
        try await stall.waitForRead(6)
        stall.release(6)
        try await waitUntil { background.longestDelay.waitingCount == 1 }
        #expect(stall.startedCount == 6)
        stall.open()
        second.set(isWaiting: false)
        try await job.value
        #expect(stall.maxBlockedCount == 1)
    }

    @Test func makingWayDoesNotCountAgainstTheTimeLimit() async throws {
        defer { stall.open() }
        let background = Background()
        let wait = background.startWaiting()
        let tasks = startReads(2, on: background)
        try await waitUntil { background.timeLimit.waitingCount == 2 }
        for _ in 1...3 { background.timeLimit.pass() }
        #expect(background.reader.waitingCount == 2)

        // Nor does waiting for the one that goes ahead, even if that is stuck itself.
        background.longestDelay.pass()
        try await stall.waitForBlocked(1)
        background.timeLimit.pass()
        try await stall.waitForBlocked(2)
        #expect(background.reader.runningCount == 1)
        stall.open()
        wait.set(isWaiting: false)
        let results = await [tasks[0].result, tasks[1].result]
        #expect(results.count { (try? $0.get()) != nil } == 1, "only the stuck one passed its limit")
    }

    /// Then making way isn't what holds it up, and the NAS doesn't answer.
    @Test func aReadGivesUpIfStuckOnesHaveAllThreadsEvenWhileTheUserWaits() async throws {
        defer { stall.open() }
        let background = Background(maxThreads: 1)
        let stuck = startReads(1, on: background)
        try await stall.waitForBlocked(1)
        background.timeLimit.pass()
        await #expect(throws: NASReadError.timedOut) { try await stuck[0].value }

        let wait = background.startWaiting()
        let next = startReads(1, on: background)
        try await waitUntil { background.timeLimit.waitingCount == 1 }
        background.timeLimit.pass()
        #expect(background.reader.waitingCount == 0)
        // So that it ends here in any case.
        stall.open()
        wait.set(isWaiting: false)
        await #expect(throws: NASReadError.timedOut) { try await next[0].value }
    }

    @Test func pausingEndsAReadThatMakesWayAtOnce() async throws {
        let background = Background()
        let wait = background.startWaiting()
        let tasks = startReads(2, on: background)
        try await waitUntil { background.longestDelay.waitingCount == 2 }
        tasks[0].cancel()
        await #expect(throws: CancellationError.self) { try await tasks[0].value }
        #expect(background.reader.waitingCount == 1)
        stall.open()
        wait.set(isWaiting: false)
        try await tasks[1].value
        #expect(stall.startedCount == 1)
    }

    /// Of many reads, most wait longer than one may take. That isn't an outage.
    @Test func aLineThatMovesDoesNotPassTheTimeLimit() async throws {
        defer { stall.open() }
        let background = Background(maxReads: 1, maxThreads: 4)
        let tasks = startReads(3, on: background)
        try await stall.waitForBlocked(1)
        try await waitUntil { background.reader.waitingCount == 2 }
        for number in 1...3 {
            try await stall.waitForBlocked(number)
            background.timeLimit.pass()
        }
        for task in tasks {
            await #expect(throws: NASReadError.timedOut) { try await task.value }
        }
        #expect(stall.startedCount == 3, "each had its own turn")
    }

    /// Requests come into view, are canceled and get stuck, reads of the job get stuck, and the
    /// user pauses, all in a random order. One thing is awaited all the time.
    @Test(arguments: 1...20)
    func indexingAlwaysEnds(seed: UInt64) async throws {
        defer { stall.open() }
        var random = SplitMix64(seed: seed)
        let background = Background(
            maxReads: 4, maxThreads: 16, readsPerTurn: seed.isMultiple(of: 2) ? 3 : 1)
        let forGood = background.startWaiting()
        let stuck = Set((0..<8).map { _ in Int.random(in: 0..<60, using: &random) })
        let started = Mutex<Set<Int>>([])
        let ended = Mutex<Set<Int>>([])

        /// Reads what is left, four at a time, as an index job does.
        func startJob() -> Task<Void, Never> {
            Task { [stall] in
                await withTaskGroup(of: Void.self) { group in
                    let left = (0..<60).filter { number in !ended.withLock { $0.contains(number) } }
                    for worker in 0..<4 {
                        group.addTask {
                            for number in left where number % 4 == worker {
                                do {
                                    try await background.reader.read {
                                        let isFirst = started.withLock { $0.insert(number).inserted }
                                        if isFirst, stuck.contains(number) { try stall.block() }
                                    }
                                } catch NASReadError.timedOut {
                                    let hasStarted = started.withLock { $0.contains(number) }
                                    #expect(hasStarted, "\(number) gave up while it made way")
                                } catch {
                                    return
                                }
                                ended.withLock { _ = $0.insert(number) }
                            }
                        }
                    }
                }
            }
        }

        var job = startJob()
        var waits: [UserWaits.Wait] = []
        let deadline = ContinuousClock.now + hangLimit
        while ended.withLock({ $0.count }) < 60 {
            switch Int.random(in: 0..<8, using: &random) {
            case 0, 1: waits.append(background.startWaiting())
            case 2, 3: waits.popLast()?.set(isWaiting: false)
            case 4: waits.randomElement(using: &random)?.set(isWaiting: Bool.random(using: &random))
            case 5: background.longestDelay.pass()
            case 6:
                // Not while a thread starts, or its read would give up before it ran.
                let reader = background.reader
                let running = reader.runningCount
                if running > 0, stall.blockedCount == reader.stuckCount + running {
                    background.timeLimit.pass()
                }
            default:
                if Int.random(in: 0..<10, using: &random) == 0 {
                    job.cancel()
                    await job.value
                    job = startJob()
                }
            }
            await Task.yield()
            guard ContinuousClock.now < deadline else {
                let count = ended.withLock { $0.count }
                Issue.record("only \(count) of 60 reads ended")
                break
            }
        }
        job.cancel()
        await job.value
        #expect(background.userWaits.isWaiting)
        forGood.set(isWaiting: false)
    }
}

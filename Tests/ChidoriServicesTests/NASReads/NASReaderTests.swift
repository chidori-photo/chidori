// Covers the limits on blocked reads in features/indexing/nas-outages.feature.
import Foundation
import Testing
@testable import ChidoriServices

@Suite(.timeLimit(.minutes(1)))
struct NASReaderTests {
    private let stall = StalledReads()
    private let timeLimit = ManualTimeLimit()

    private func makeReader(maxReads: Int, maxThreads: Int) -> NASReader {
        NASReader(
            maxReads: maxReads,
            maxThreads: maxThreads,
            afterTimeLimit: { [timeLimit] in timeLimit.schedule($0) }
        )
    }

    private func startReads(_ count: Int, on reader: NASReader) -> [Task<Int, any Error>] {
        (1...count).map { number in
            Task { [stall] in
                try await reader.read {
                    try stall.block()
                    return number
                }
            }
        }
    }

    /// Swift's shared pool has about one thread per CPU core, so this many
    /// blocked reads would stop all other background work.
    @Test func blockedReadsLeaveTheMainActorAndBackgroundTasksWorking() async throws {
        defer { stall.open() }
        let count = ProcessInfo.processInfo.activeProcessorCount * 2
        let reads = startReads(count, on: makeReader(maxReads: count, maxThreads: count))
        try await stall.waitForBlocked(count)

        await MainActor.run {}
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<count {
                group.addTask { await Task.yield() }
            }
        }
        #expect(stall.blockedCount == count)

        stall.open()
        for (index, read) in reads.enumerated() {
            #expect(try await read.value == index + 1)
        }
    }

    @Test func nextReadStartsAsSoonAsOneEnds() async throws {
        defer { stall.open() }
        let reads = startReads(4, on: makeReader(maxReads: 2, maxThreads: 8))
        try await stall.waitForBlocked(2)
        stall.release(1)
        try await stall.waitForRead(3)
        stall.open()
        for read in reads {
            _ = try await read.value
        }
        #expect(stall.maxBlockedCount == 2)
    }

    @Test func readThatPassesItsLimitMakesRoomForTheNext() async throws {
        defer { stall.open() }
        let reader = makeReader(maxReads: 1, maxThreads: 2)
        let slow = Task { [stall] in try await reader.read { try stall.block() } }
        try await stall.waitForBlocked(1)
        timeLimit.pass()
        await #expect(throws: NASReadError.timedOut) { try await slow.value }

        #expect(try await reader.read { 7 } == 7)
        #expect(stall.blockedCount == 1)
    }

    @Test func cancelingReturnsWhileTheReadIsStillBlocked() async throws {
        defer { stall.open() }
        let reader = makeReader(maxReads: 1, maxThreads: 2)
        let read = Task { [stall] in try await reader.read { try stall.block() } }
        try await stall.waitForBlocked(1)
        read.cancel()
        await #expect(throws: CancellationError.self) { try await read.value }
        #expect(stall.blockedCount == 1)
    }

    @Test func stuckReadsNeverExceedTheirLimit() async throws {
        defer { stall.open() }
        let reader = makeReader(maxReads: 2, maxThreads: 3)
        for round in 1...3 {
            let reads = startReads(2, on: reader)
            try await stall.waitForBlocked(min(round * 2, 3))
            for read in reads {
                read.cancel()
                await #expect(throws: CancellationError.self) { try await read.value }
            }
        }
        #expect(stall.maxBlockedCount == 3)

        // A read that finds no free thread gives up after its time limit too.
        let waiting = Task { try await reader.read { 7 } }
        let giveUp = Task { [timeLimit] in
            while !Task.isCancelled {
                timeLimit.pass()
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        await #expect(throws: NASReadError.timedOut) { try await waiting.value }
        giveUp.cancel()

        // Threads that come back can be used again.
        stall.open()
        #expect(try await reader.read { 7 } == 7)
    }

    @Test func waitingReadIsNotStartedOnceItIsCanceled() async throws {
        defer { stall.open() }
        let reader = makeReader(maxReads: 1, maxThreads: 1)
        let first = Task { [stall] in try await reader.read { try stall.block() } }
        try await stall.waitForBlocked(1)
        let second = Task { [stall] in try await reader.read { try stall.block() } }
        try await waitUntil { reader.waitingCount == 1 }
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }

        stall.open()
        try await first.value
        #expect(try await reader.read { 7 } == 7)
        #expect(stall.startedCount == 1)
    }
}

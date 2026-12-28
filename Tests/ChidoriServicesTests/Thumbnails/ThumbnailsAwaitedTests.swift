// Covers what counts as waiting for a thumbnail in features/indexing/making-way.feature, and
// what comes first after a jump in features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

@Suite(.timeLimit(.minutes(1)))
struct ThumbnailsAwaitedTests {
    private let gate = StalledReads()
    private let timeLimit = ManualTimeLimit()
    private let userWaits = UserWaits { _ in }

    private func makeService(
        maxReads: Int = 8, maxThreads: Int = 16, failing: Bool = false
    ) throws -> (ThumbnailService, TestGenerator) {
        let generator = TestGenerator { [gate] _, _ in
            try gate.block()
            if failing { throw ImageDecodingError.unreadable }
            return jpeg(tag: 1)
        }
        let service = ThumbnailService(
            generator: generator, fileStore: TestFileStore(), cacheIndex: TestCacheIndex(),
            clock: FakeClock(), budget: try budget(high: 1_000_000, low: 500_000),
            reader: NASReader(maxReads: maxReads, maxThreads: maxThreads) { [timeLimit] in
                timeLimit.schedule($0)
            },
            userWaits: userWaits)
        return (service, generator)
    }

    private func load(
        _ number: Int64, _ priority: CurrentThumbnailPriority, from service: ThumbnailService
    ) async throws -> Task<ThumbnailResult, any Error> {
        let item = try request(itemID: number, path: "\(number).jpg")
        let count = await service.waitingRequestCount
        let task = Task { try await service.requestThumbnail(for: item, priority: priority) }
        try await waitUntil { await service.waitingRequestCount == count + 1 }
        return task
    }

    @Test func onlyWhatIsInViewIsAwaited() async throws {
        defer { gate.open() }
        let (service, _) = try makeService()
        let priority = CurrentThumbnailPriority(.prefetch)
        let task = try await load(1, priority, from: service)
        try await gate.waitForBlocked(1)
        #expect(!userWaits.isWaiting)
        // It scrolls into view, out of it and back.
        for isInView in [true, false, true] {
            priority.value = isInView ? .visible : .prefetch
            #expect(userWaits.isWaiting == isInView)
        }
        gate.open()
        _ = try await task.value
        #expect(!userWaits.isWaiting)
        // It is there, so nobody waits for it anymore.
        priority.value = .prefetch
        priority.value = .visible
        #expect(!userWaits.isWaiting)
    }

    enum End: CaseIterable {
        case failure, cancellation, timeLimit
    }

    @Test(arguments: End.allCases)
    func nothingIsAwaitedOnceAThumbnailWontCome(end: End) async throws {
        defer { gate.open() }
        let (service, _) = try makeService(failing: end == .failure)
        let task = try await load(1, CurrentThumbnailPriority(.visible), from: service)
        try await gate.waitForBlocked(1)
        #expect(userWaits.isWaiting)
        switch end {
        case .failure: gate.open()
        case .cancellation: task.cancel()
        case .timeLimit: timeLimit.pass()
        }
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(!userWaits.isWaiting)
    }

    /// The other view only loads it ahead, and its request goes on.
    @Test func whoLeavesNoLongerWaitsAlthoughAnotherViewDoes() async throws {
        defer { gate.open() }
        let (service, _) = try makeService()
        let ahead = try await load(1, CurrentThumbnailPriority(.prefetch), from: service)
        let inView = try await load(1, CurrentThumbnailPriority(.visible), from: service)
        #expect(userWaits.isWaiting)
        inView.cancel()
        try await waitUntil { userWaits.isWaiting == false }
        gate.open()
        _ = try await ahead.value
        await #expect(throws: CancellationError.self) { try await inView.value }
    }

    /// The numbers of the photos in the order in which they were read.
    private func order(of generator: TestGenerator) -> [String] {
        generator.calls().map { String($0.split(separator: "/").last?.dropLast(4) ?? "") }
    }

    /// Reads photo 1, while 2 and 3 wait for their turn, and returns the order of all three.
    ///
    /// - Parameter change: What happens before 1 is there.
    private func orderOfThree(
        after change: (CurrentThumbnailPriority, ThumbnailService) async throws -> Task<ThumbnailResult, any Error>?
    ) async throws -> [String] {
        defer { gate.open() }
        let (service, generator) = try makeService(maxReads: 1, maxThreads: 1)
        var tasks = [try await load(1, CurrentThumbnailPriority(.visible), from: service)]
        try await gate.waitForBlocked(1)
        let second = CurrentThumbnailPriority(.visible)
        tasks.append(try await load(2, second, from: service))
        tasks.append(try await load(3, CurrentThumbnailPriority(.visible), from: service))
        try await waitUntil { await service.queuedJobCount == 2 }
        if let another = try await change(second, service) { tasks.append(another) }
        for number in 1...3 {
            try await gate.waitForRead(number)
            gate.release(number)
        }
        for task in tasks { _ = try await task.value }
        return order(of: generator)
    }

    /// The filmstrip asks for it too, for example. Then its priority is set again, to the same.
    @Test func aPhotoThatIsAskedForAgainKeepsItsPlace() async throws {
        let order = try await orderOfThree { second, _ in
            second.value = .visible
            return nil
        }
        #expect(order == ["1", "2", "3"])
    }

    /// A photo that was loaded ahead and comes into view gets a second request. What counts is
    /// since when it has been in view, and not when that request came.
    @Test func aSecondRequestForAPhotoKeepsItsPlace() async throws {
        let order = try await orderOfThree { _, service in
            try await load(2, CurrentThumbnailPriority(.visible), from: service)
        }
        #expect(order == ["1", "2", "3"])
    }

    /// All 16 threads still read what was scrolled past. What was loaded ahead since had taken
    /// all places, although none of it could start.
    @Test func afterAJumpWhatIsInViewComesFirstInTheOrderSeen() async throws {
        defer { gate.open() }
        let (service, generator) = try makeService(maxReads: 8, maxThreads: 16)
        for screen: Int64 in 0..<2 {
            var past: [Task<ThumbnailResult, any Error>] = []
            for number in 1...Int64(8) {
                past.append(try await load(screen * 8 + number, CurrentThumbnailPriority(.visible), from: service))
            }
            try await gate.waitForBlocked(Int(screen + 1) * 8)
            for task in past { task.cancel() }
            for task in past { _ = await task.result }
        }
        let late = CurrentThumbnailPriority(.prefetch)
        var tasks = [try await load(100, late, from: service)]
        for number in Int64(101)...110 {
            tasks.append(try await load(number, CurrentThumbnailPriority(.prefetch), from: service))
        }
        for number in Int64(201)...204 {
            tasks.append(try await load(number, CurrentThumbnailPriority(.visible), from: service))
        }
        let queued = tasks.count
        try await waitUntil { await service.queuedJobCount == queued }
        late.value = .visible
        #expect(generator.calls().count == 16)

        // One old read after another ends.
        for number in 1...5 {
            gate.release(number)
            try await gate.waitForRead(16 + number)
        }
        #expect(order(of: generator).dropFirst(16) == ["201", "202", "203", "204", "100"])
        gate.open()
        for task in tasks { _ = try await task.value }
    }
}

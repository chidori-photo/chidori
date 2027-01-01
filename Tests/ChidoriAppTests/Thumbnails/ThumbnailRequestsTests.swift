// Covers who gets a thumbnail and how urgently in
// features/thumbnails/thumbnail-app-integration.feature, without an app model.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let grid = UUID()
private let filmstrip = UUID()

/// A task that waits until it is canceled, or for longer than any test.
private func waitingTask() -> Task<Void, Never> {
    Task { try? await Task.sleep(for: .seconds(3_600)) }
}

private func sentRequest() throws -> ThumbnailRequest {
    try ThumbnailRequest(
        itemID: 1, kind: .photo, absolutePath: "/Volumes/Test/a.jpg", mountPath: "/Volumes/Test", volumeID: 1,
        relativePath: RelativePath("a.jpg"), fileSize: 1, modifiedAt: 1, editVersion: 0)
}

/// A class, because `#expect` can't call a function that changes a struct.
final class ThumbnailRequestsTests {
    private var requests = ThumbnailRequests()

    private func ask(_ priority: ThumbnailPriority, _ owner: UUID, for itemID: Int64 = 1) -> Int? {
        requests.ask(for: itemID, priority: priority, owner: owner)
    }

    private func cancel(_ priority: ThumbnailPriority, _ owner: UUID) -> Bool {
        requests.cancel(1, priority: priority, owner: owner)
    }

    private func send(_ generation: Int) throws -> ThumbnailPriority? {
        requests.send(try sentRequest(), for: 1, generation: generation)?.value
    }

    private func beginDecoding(_ generation: Int) -> CurrentThumbnailPriority? {
        requests.beginDecoding(1, generation: generation)
    }

    /// Asks, and starts a task if one is needed.
    private func start(_ priority: ThumbnailPriority, _ owner: UUID) throws -> (Int, Task<Void, Never>) {
        let generation = try #require(ask(priority, owner))
        let task = waitingTask()
        requests.setTask(task, for: 1)
        return (generation, task)
    }

    @Test func viewsShareOneTaskUntilTheLastOneLeaves() throws {
        let (generation, task) = try start(.visible, grid)
        #expect(ask(.visible, filmstrip) == nil)
        #expect(ask(.prefetch, filmstrip) == nil)
        #expect(requests.priorities(for: filmstrip) == [1: .visible], "asking to load it ahead doesn't lower it")

        #expect(!cancel(.visible, grid))
        #expect(!task.isCancelled)
        #expect(requests.isCurrent(generation, for: 1))
        #expect(requests.priority(of: 1, for: grid) == nil)

        #expect(cancel(.visible, filmstrip))
        #expect(task.isCancelled)
        #expect(!requests.isCurrent(generation, for: 1))
        #expect(requests.running.isEmpty)
        #expect(!cancel(.visible, filmstrip), "nothing is left to cancel")
    }

    @Test func aPhotoThatScrollsIntoViewGetsANewTask() throws {
        let (old, retired) = try start(.prefetch, grid)
        #expect(ask(.prefetch, filmstrip) == nil)
        let (new, task) = try start(.visible, filmstrip)
        #expect(new > old)
        #expect(!requests.isCurrent(old, for: 1))
        #expect(try send(old) == nil)
        #expect(beginDecoding(old) == nil)
        // The new task first has to join the job that this one started.
        #expect(!retired.isCancelled)
        #expect(try send(new) == .visible)

        requests.finish(1)
        #expect(retired.isCancelled)
        #expect(!task.isCancelled, "it is the one that says so")
        #expect(requests.running.isEmpty)
    }

    /// The task runs as urgently as when it started, so it is enough when the photo comes back.
    @Test func aTaskForAPhotoInViewIsEnoughWhenThePhotoComesBack() throws {
        let (generation, _) = try start(.visible, grid)
        #expect(ask(.prefetch, filmstrip) == nil)
        #expect(!cancel(.visible, grid))
        #expect(try send(generation) == .prefetch, "how urgent it is now")
        #expect(ask(.visible, grid) == nil)
        requests.cancelAll()
    }

    /// So that indexing makes way exactly while the photo is in view.
    @Test func whileItIsMadeItsUrgencyFollowsTheViews() throws {
        let (generation, _) = try start(.visible, grid)
        #expect(ask(.prefetch, filmstrip) == nil)
        let priority = try #require(requests.send(try sentRequest(), for: 1, generation: generation))
        #expect(priority.value == .visible)
        #expect(!cancel(.visible, grid))
        #expect(priority.value == .prefetch)
        #expect(ask(.visible, grid) == nil)
        #expect(priority.value == .visible)
        requests.cancelAll()
    }

    @Test func loadingAheadNoLongerEndsNothingInView() throws {
        let (_, task) = try start(.visible, grid)
        #expect(!cancel(.prefetch, grid))
        #expect(!task.isCancelled)
        #expect(requests.priority(of: 1, for: grid) == .visible)
        requests.cancelAll()
    }

    @Test func whoLeavesEndsOnlyTheTasksThatWereSuperseded() throws {
        let (_, retired) = try start(.prefetch, grid)
        let (_, task) = try start(.visible, filmstrip)
        #expect(!cancel(.prefetch, grid))
        #expect(retired.isCancelled)
        #expect(!task.isCancelled)
        requests.cancelAll()
    }

    /// Another task would load it again and decode it twice.
    @Test func whileItIsDecodedOnlyTheUrgencyChanges() throws {
        let (generation, _) = try start(.prefetch, grid)
        let priority = try #require(beginDecoding(generation))
        #expect(priority.value == .prefetch)
        #expect(ask(.visible, filmstrip) == nil)
        #expect(priority.value == .visible)
        #expect(!cancel(.visible, filmstrip))
        #expect(priority.value == .prefetch)
        requests.cancelAll()
    }

    @Test(arguments: [false, true])
    func cancelingEndsEveryTaskAndIgnoresTheirResults(all: Bool) throws {
        let (_, retired) = try start(.prefetch, grid)
        let (generation, task) = try start(.visible, grid)
        if all { requests.cancelAll() } else { requests.cancel(1) }
        #expect(retired.isCancelled)
        #expect(task.isCancelled)
        #expect(beginDecoding(generation) == nil)

        // The number isn't used again, so the late result doesn't count for the next request.
        let (next, _) = try start(.visible, grid)
        #expect(next > generation)
        #expect(!requests.isCurrent(generation, for: 1))
        requests.cancelAll()
    }

    @Test func eachPhotoHasARequestOfItsOwn() {
        #expect(ask(.visible, grid) != nil)
        #expect(ask(.prefetch, grid, for: 2) != nil)
        #expect(ask(.prefetch, filmstrip, for: 3) != nil)
        #expect(requests.priorities(for: grid) == [1: .visible, 2: .prefetch])
        #expect(cancel(.visible, grid))
        #expect(requests.priorities(for: grid) == [2: .prefetch])
        #expect(Set(requests.running.keys) == [2, 3])
    }
}

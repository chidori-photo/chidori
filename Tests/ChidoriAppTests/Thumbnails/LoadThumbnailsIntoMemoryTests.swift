// Covers loading, canceling and failing in
// features/thumbnails/thumbnail-app-integration.feature, without an app model.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Stands in for the cache, the thumbnail service and the decoder. It can hold them up at one
/// step, and doesn't notice when a task is canceled, so that its answer comes too late.
@MainActor
private final class PretendSource {
    enum Step: CaseIterable { case cached, load, decode }

    /// Where tasks wait until `letGo`.
    var held: Step?
    var isInCache = true
    /// What loading throws.
    var error: (any Error)?
    private(set) var calls: [Step] = []
    private(set) var locatedCount = 0
    private(set) var priorities: [ThumbnailPriority] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var waitingCount: Int { waiting.count }

    private func pass(_ step: Step) async {
        calls.append(step)
        if step == held {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    func letGo() {
        held = nil
        waiting.forEach { $0.resume() }
        waiting = []
    }

    private func result(isCached: Bool) throws -> ThumbnailResult {
        let key = try ThumbnailKey.make(
            spec: .current, volumeID: 1, path: RelativePath("a.jpg"), fileSize: 1, modifiedAt: 1, editVersion: 0)
        return ThumbnailResult(data: Data(), key: key, cacheHit: isCached)
    }

    private func locate(_ item: MediaItem) throws -> ThumbnailRequest {
        locatedCount += 1
        return try ThumbnailRequest(
            itemID: item.id, kind: item.kind, absolutePath: "/Volumes/Test/a.jpg", mountPath: "/Volumes/Test",
            volumeID: item.volumeID, relativePath: item.path, fileSize: item.fileSize, modifiedAt: item.modifiedAt, editVersion: 0)
    }

    var source: ThumbnailSource {
        ThumbnailSource(
            cached: { _ in
                await self.pass(.cached)
                return self.isInCache ? try self.result(isCached: true) : nil
            },
            makeRequest: { try await self.locate($0) },
            load: { _, priority in
                self.priorities.append(priority.value)
                await self.pass(.load)
                if let error = self.error { throw error }
                return try self.result(isCached: false)
            },
            decode: { _, _, _ in
                await self.pass(.decode)
                let size = try #require(PixelSize(width: 1, height: 1))
                return try #require(LargePhoto(size: size, fullSize: size, pixels: Data(count: 4)))
            })
    }
}

@MainActor
struct LoadThumbnailsIntoMemoryTests {
    private let pretend = PretendSource()
    private let thumbnails = ThumbnailsInMemory(byteLimit: 1_000, countLimit: 100)
    private let ended = Ended()

    /// What the owner of the thumbnails was told: nil for one that loaded.
    @MainActor
    private final class Ended {
        var errors: [(any Error)?] = []
    }

    init() {
        thumbnails.source = pretend.source
        thumbnails.onEnd = { [ended] _, error in ended.errors.append(error) }
    }

    private var isLoaded: Bool {
        if case .loaded? = thumbnails[1] { true } else { false }
    }

    @Test func aCachedThumbnailNeedsNothingFromTheNAS() async throws {
        let photo = try cellItem()
        thumbnails.request(photo)
        #expect(thumbnails[1] == .loading)
        await waitUntil { isLoaded }
        #expect(pretend.calls == [.cached, .decode])
        #expect(pretend.locatedCount == 0)
        #expect(thumbnails.requests.running.isEmpty)
        #expect(ended.errors.count == 1 && ended.errors[0] == nil)

        thumbnails.request(photo)
        #expect(thumbnails.requests.lastGeneration == 1, "it is there already")
    }

    @Test func aThumbnailThatIsNotCachedIsMade() async throws {
        pretend.isInCache = false
        thumbnails.request(try cellItem(), priority: .prefetch)
        await waitUntil { isLoaded }
        #expect(pretend.calls == [.cached, .load, .decode])
        #expect(pretend.locatedCount == 1)
        #expect(pretend.priorities == [.prefetch])
    }

    @Test func nothingAsksTheNASForAMissingPhoto() async throws {
        pretend.isInCache = false
        thumbnails.request(try cellItem(isMissing: true))
        await waitUntil { thumbnails[1] == .unavailable }
        #expect(pretend.locatedCount == 0)
        #expect(thumbnails.failures[1] as? LargePhotoError == .missing)
    }

    @Test func anUnsupportedFileNeverHasOne() throws {
        thumbnails.request(try cellItem(kind: .unsupported))
        #expect(thumbnails[1] == .unavailable)
        #expect(thumbnails.requests.lastGeneration == 0)
    }

    @Test func nothingLoadsWithoutACatalog() throws {
        thumbnails.source = nil
        thumbnails.request(try cellItem())
        #expect(thumbnails.states.isEmpty)
        #expect(thumbnails.requests.running.isEmpty)
    }

    @Test(arguments: PretendSource.Step.allCases, [false, true])
    private func whatComesAfterCancelingIsIgnored(step: PretendSource.Step, all: Bool) async throws {
        pretend.held = step
        pretend.isInCache = step != .load
        thumbnails.request(try cellItem())
        await waitUntil { pretend.waitingCount == 1 }
        if all { thumbnails.removeAll() } else { thumbnails.cancelRequest(for: 1) }
        #expect(thumbnails.states.isEmpty)
        let before = pretend.calls
        pretend.letGo()
        await waitUntilMainThreadIsIdle()
        #expect(thumbnails.states.isEmpty)
        #expect(thumbnails.byteCount == 0)
        #expect(pretend.calls == before, "no further step")
        #expect(ended.errors.isEmpty)
    }

    /// The file changed while its thumbnail was loading, and the view asks again.
    @Test func aThumbnailOfAnOlderFileDoesNotReplaceTheNewOne() async throws {
        pretend.held = .decode
        thumbnails.request(try cellItem())
        await waitUntil { pretend.waitingCount == 1 }
        thumbnails.remove(1)
        thumbnails.request(try cellItem())
        await waitUntil { pretend.waitingCount == 2 }
        pretend.letGo()
        await waitUntil { isLoaded }
        await waitUntilMainThreadIsIdle()
        #expect(ended.errors.count == 1, "only the second one counts")
        #expect(thumbnails.byteCount == 4)
    }

    @Test func aPhotoThatScrollsIntoViewIsAskedForAgainButDecodedOnce() async throws {
        pretend.isInCache = false
        pretend.held = .load
        let photo = try cellItem()
        thumbnails.request(photo, priority: .prefetch)
        await waitUntil { pretend.waitingCount == 1 }
        thumbnails.request(photo, priority: .visible)
        await waitUntil { pretend.waitingCount == 2 }
        #expect(pretend.priorities == [.prefetch, .visible])
        pretend.letGo()
        await waitUntil { isLoaded }
        await waitUntilMainThreadIsIdle()
        #expect(pretend.calls.count { $0 == .decode } == 1)
        #expect(ended.errors.count == 1)
    }

    @Test func oneThatFailedIsAskedForAgainOnlyOnceItsFailureIsForgotten() async throws {
        pretend.isInCache = false
        pretend.error = ThumbnailServiceError.volumeUnavailable
        let photo = try cellItem()
        thumbnails.request(photo)
        await waitUntil { thumbnails[1] == .unavailable }
        #expect(thumbnails.failures[1] as? ThumbnailServiceError == .volumeUnavailable)
        #expect(ended.errors.first as? ThumbnailServiceError == .volumeUnavailable)
        #expect(thumbnails.requests.running.isEmpty)

        pretend.error = nil
        thumbnails.request(photo)
        #expect(thumbnails[1] == .unavailable)
        thumbnails.forgetFailures()
        thumbnails.request(photo)
        await waitUntil { isLoaded }
        #expect(thumbnails.failures.isEmpty)
    }

    /// The service can cancel a job too. That says nothing about the photo.
    @Test func aJobThatWasCanceledIsNoFailure() async throws {
        pretend.isInCache = false
        pretend.error = CancellationError()
        thumbnails.request(try cellItem())
        await waitUntil { thumbnails[1] == nil }
        #expect(thumbnails.requests.running.isEmpty)
        #expect(thumbnails.failures.isEmpty)
        #expect(ended.errors.isEmpty)
    }
}

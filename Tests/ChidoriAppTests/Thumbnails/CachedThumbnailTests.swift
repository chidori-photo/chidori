// Covers "Photos I have seen before don't need the NAS" and "A photo I haven't seen before
// waits for the NAS" in features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Why chidori can't find out where the volume is mounted.
enum MountProblem: CaseIterable {
    case stoppedAnswering
    case noAnswerSinceLaunch
    case notMounted
}

/// Finds the volume until it is told to have a problem, and counts how often it is asked.
private final class TroubledMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = AppTestGate()
    private var problem: MountProblem?
    private var lookups = 0

    var lookupCount: Int { lock.withLock { lookups } }

    func start(_ problem: MountProblem) {
        lock.withLock { self.problem = problem }
    }

    /// Ends the lookups that wait, and lets new ones find the volume.
    func answer() {
        lock.withLock { problem = nil }
        gate.open()
    }

    func mountPath(for volume: Volume) -> String? {
        let problem = lock.withLock {
            lookups += 1
            return self.problem
        }
        switch problem {
        case nil: break
        case .stoppedAnswering, .noAnswerSinceLaunch: gate.blockUntilOpen()
        case .notMounted: return nil
        }
        return "/Volumes/Test"
    }
}

@MainActor
@Test(arguments: MountProblem.allCases)
func aCachedThumbnailAppearsWithoutAskingForTheMountPath(problem: MountProblem) async throws {
    let resolver = TroubledMountResolver()
    let generator = FakeThumbnailGenerator()
    let folder = try await LargeFolder(
        names: ["a.jpg"], thumbnailGenerator: generator, thumbnailMountResolver: resolver)
    defer { folder.remove() }
    defer { resolver.answer() }
    let item = try #require(folder.item(named: "a.jpg"))
    // Fills the cache without the folder's own builder, which would remember the mount path.
    let earlier = ThumbnailRequestBuilder(
        store: folder.environment.catalogStore, mountResolver: FakeMountResolver(path: "/Volumes/Test"))
    _ = try await folder.environment.thumbnailService.requestThumbnail(
        for: earlier.makeRequest(for: item))
    if problem != .noAnswerSinceLaunch {
        _ = try await folder.environment.thumbnailRequestBuilder.makeRequest(for: item)
    }
    resolver.start(problem)
    let lookupsBefore = resolver.lookupCount

    folder.model.requestThumbnail(for: item)
    // A lookup is already the mistake, so there is no need to wait for what comes of it.
    await waitUntil {
        folder.model.thumbnailStates[item.id] != .loading || resolver.lookupCount > lookupsBefore
    }
    #expect(resolver.lookupCount == lookupsBefore)
    #expect(folder.thumbnail(of: item.id) == FakeThumbnailDecoder.pixels(of: generator.thumbnailJPEGTestData))
    #expect(generator.callCount == 1)
}

@MainActor
@Test func aThumbnailThatHasToBeMadeWaitsForTheMountPath() async throws {
    let resolver = TroubledMountResolver()
    let generator = FakeThumbnailGenerator()
    let folder = try await LargeFolder(
        names: ["a.jpg", "b.jpg"], thumbnailGenerator: generator, thumbnailMountResolver: resolver)
    defer { folder.remove() }
    defer { resolver.answer() }
    let gone = try #require(folder.item(named: "a.jpg"))
    let inView = try #require(folder.item(named: "b.jpg"))
    resolver.start(.noAnswerSinceLaunch)

    folder.model.requestThumbnail(for: gone)
    await waitUntil { resolver.lookupCount == 1 }
    folder.model.requestThumbnail(for: inView)
    folder.model.cancelThumbnailRequest(for: gone.id)
    #expect(folder.model.thumbnailStates[gone.id] == nil)
    #expect(folder.model.thumbnailStates[inView.id] == .loading)
    #expect(generator.callCount == 0)

    resolver.answer()
    await waitUntil { folder.thumbnail(of: inView.id) != nil }
    await waitUntilMainThreadIsIdle()
    #expect(generator.requestedPaths == ["/Volumes/Test/Library/Photos/b.jpg"])
    #expect(folder.model.thumbnailStates[gone.id] == nil)
}

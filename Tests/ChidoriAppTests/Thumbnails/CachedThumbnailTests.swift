// Covers "Photos I have seen before don't need the NAS" and "A photo I haven't seen before
// waits for the NAS" in features/thumbnails/thumbnail-service.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Why chidori can't find out where the volume is mounted.
enum MountProblem: CaseIterable {
    case stoppedAnswering
    case noAnswerSinceLaunch
    case notMounted
}

/// A volume that is found until it is told to have a problem.
private struct TroubledMount {
    let resolver = FakeMountResolver(path: "/Volumes/Test")
    private let gate = AppTestGate()

    func start(_ problem: MountProblem) {
        switch problem {
        case .stoppedAnswering, .noAnswerSinceLaunch:
            resolver.setBeforeLookup { [gate] in gate.blockUntilOpen() }
        case .notMounted: resolver.setPath(nil)
        }
    }

    /// Ends the lookups that wait, and lets new ones find the volume.
    func answer() {
        resolver.setBeforeLookup(nil)
        resolver.setPath("/Volumes/Test")
        gate.open()
    }
}

@MainActor
@Test(arguments: MountProblem.allCases)
func aCachedThumbnailAppearsWithoutAskingForTheMountPath(problem: MountProblem) async throws {
    let mount = TroubledMount()
    let generator = FakeThumbnailGenerator()
    let folder = try await LargeFolder(
        names: ["a.jpg"], thumbnailGenerator: generator, thumbnailMountResolver: mount.resolver)
    defer { folder.remove() }
    defer { mount.answer() }
    let item = try #require(folder.item(named: "a.jpg"))
    // Fills the cache without the folder's own builder, which would remember the mount path.
    let earlier = ThumbnailRequestBuilder(
        store: folder.environment.catalogStore, mountResolver: FakeMountResolver(path: "/Volumes/Test"))
    _ = try await folder.environment.thumbnailService.requestThumbnail(
        for: earlier.makeRequest(for: item))
    if problem != .noAnswerSinceLaunch {
        _ = try await folder.environment.thumbnailRequestBuilder.makeRequest(for: item)
    }
    mount.start(problem)
    let lookupsBefore = mount.resolver.lookups.count

    folder.model.requestThumbnail(for: item)
    // A lookup is already the mistake, so there is no need to wait for what comes of it.
    await waitUntil {
        folder.model.thumbnails[item.id] != .loading || mount.resolver.lookups.count > lookupsBefore
    }
    #expect(mount.resolver.lookups.count == lookupsBefore)
    #expect(folder.thumbnail(of: item.id) == FakeThumbnailDecoder.pixels(of: generator.thumbnailJPEGTestData))
    #expect(generator.callCount == 1)
}

@MainActor
@Test func aThumbnailThatHasToBeMadeWaitsForTheMountPath() async throws {
    let mount = TroubledMount()
    let generator = FakeThumbnailGenerator()
    let folder = try await LargeFolder(
        names: ["a.jpg", "b.jpg"], thumbnailGenerator: generator, thumbnailMountResolver: mount.resolver)
    defer { folder.remove() }
    defer { mount.answer() }
    let gone = try #require(folder.item(named: "a.jpg"))
    let inView = try #require(folder.item(named: "b.jpg"))
    mount.start(.noAnswerSinceLaunch)

    folder.model.requestThumbnail(for: gone)
    await waitUntil { mount.resolver.lookups.count == 1 }
    folder.model.requestThumbnail(for: inView)
    folder.model.thumbnails.cancelRequest(for: gone.id)
    #expect(folder.model.thumbnails[gone.id] == nil)
    #expect(folder.model.thumbnails[inView.id] == .loading)
    #expect(generator.callCount == 0)

    mount.answer()
    await waitUntil { folder.thumbnail(of: inView.id) != nil }
    await waitUntilMainThreadIsIdle()
    #expect(generator.requestedPaths == ["/Volumes/Test/Library/Photos/b.jpg"])
    #expect(folder.model.thumbnails[gone.id] == nil)
}

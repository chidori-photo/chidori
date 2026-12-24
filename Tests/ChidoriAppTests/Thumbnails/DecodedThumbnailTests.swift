// Covers the scenarios about decoded thumbnails in features/browsing/large-folders.feature
// and "A damaged thumbnail is made again" in features/thumbnails/thumbnail-service.feature.
#if DEBUG
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// Complete by its first and last bytes, which is all that the cache looks at, but with no
/// picture in it.
private let damagedJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0xFF, 0xD9])

/// Makes real thumbnails until it is told to make damaged ones.
private final class RealThumbnailGenerator: ThumbnailGenerator, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var isBroken = false
    private let jpeg = PreviewFixtures.thumbnailData(seed: 1)

    var callCount: Int { lock.withLock { calls } }

    func makeDamagedOnes() {
        lock.withLock { isBroken = true }
    }

    func thumbnailJPEG(
        atPath path: String, kind: MediaKind, spec: ThumbnailSpec, cancellation: ReadCancellation
    ) throws -> Data {
        lock.withLock {
            calls += 1
            return isBroken ? damagedJPEG : jpeg
        }
    }
}

@MainActor
private func isLoaded(_ id: Int64, in model: AppModel) -> Bool {
    if case .loaded? = model.thumbnailStates[id] { true } else { false }
}

@MainActor
@Suite(.timeLimit(.minutes(10)))
struct DecodedThumbnailTests {
    private let names = (10..<50).map { "\($0).jpg" }

    /// The photo in each cell in view.
    private func pictures(in grid: SmallGrid) throws -> [NSImage] {
        try grid.collectionView.indexPathsForVisibleItems().sorted().map { path in
            let cell = try #require(grid.collectionView.item(at: path) as? ThumbnailCollectionItem)
            let label = try #require(cell.view.accessibilityLabel())
            #expect(label.hasSuffix(", Photo"), "neither Loading nor Unavailable: \(label)")
            let view = cell.view.subviews.compactMap { $0 as? NSImageView }.first
            return try #require(view?.image)
        }
    }

    @Test func thumbnailsAreDecodedOnceAndNeverOnTheMainThread() async throws {
        let decoder = FakeThumbnailDecoder()
        let folder = try await LargeFolder(names: names, thumbnailDecoder: decoder)
        defer { folder.remove() }
        let grid = SmallGrid(model: folder.model)
        let filmstrip = SmallGrid(model: folder.model, layout: .filmstrip)
        defer {
            grid.coordinator.tearDown()
            filmstrip.coordinator.tearDown()
        }
        try await folder.scrollThroughFolder()
        for _ in 1...2 {
            grid.update()
            filmstrip.update()
            _ = try pictures(in: grid) + pictures(in: filmstrip)
            grid.scrollToEnd()
            _ = try pictures(in: grid)
            grid.scrollToStart()
        }
        #expect(decoder.callCount == names.count)
        #expect(decoder.mainThreadCallCount == 0)
    }

    @Test func theMemoryLimitCountsDecodedPictures() async throws {
        // Each has 320 by 240 pixels of 4 bytes, but its file is much smaller.
        let bytes = Int64(320 * 240 * 4)
        try #require(Int64(PreviewFixtures.thumbnailData(seed: 1).count) < bytes / 4)
        let folder = try await LargeFolder(
            names: ["a.jpg", "b.jpg", "c.jpg"], thumbnailGenerator: RealThumbnailGenerator(),
            thumbnailDecoder: PreviewFixtures.thumbnailDecoder, thumbnailByteLimit: 2 * bytes)
        defer { folder.remove() }
        folder.model.loadItemsIfNeeded(ids: try #require(folder.model.folderContents).snapshot.itemIDs)
        await waitUntil { folder.items.count == 3 }
        for item in folder.items {
            folder.model.requestThumbnail(for: item)
            await waitUntil { ![nil, .loading].contains(folder.model.thumbnailStates[item.id]) }
        }
        #expect(folder.items.map { isLoaded($0.id, in: folder.model) } == [false, true, true])
    }

    @Test func shortMemoryFreesThePicturesOutOfView() async throws {
        let pressure = FakeMemoryPressure()
        let folder = try await LargeFolder(names: names, memoryPressure: pressure)
        defer { folder.remove() }
        let grid = SmallGrid(model: folder.model)
        defer { grid.coordinator.tearDown() }
        try await folder.scrollThroughFolder()
        grid.update()
        let shown = Set(grid.shownItemIDs)
        try #require(!shown.isEmpty && shown.count < names.count)
        let before = try pictures(in: grid)

        pressure.occur()
        // It frees them in a task on the main thread.
        await waitUntilMainThreadIsIdle()
        #expect(Set(folder.items.map(\.id).filter { isLoaded($0, in: folder.model) }) == shown)
        grid.update()
        #expect(try zip(pictures(in: grid), before).allSatisfy { $0 === $1 }, "nothing in view changes")

        grid.scrollToEnd()
        await waitUntil {
            grid.update()
            return folder.showsDetailsAndThumbnails(of: grid.shownItemIDs)
        }
        _ = try pictures(in: grid)
    }

    /// Puts a damaged file in the place of a cached thumbnail and asks for it.
    @Test(arguments: [false, true])
    func aDamagedThumbnailIsMadeAgainOnce(isDamagedAgain: Bool) async throws {
        let generator = RealThumbnailGenerator()
        let folder = try await LargeFolder(
            names: ["a.jpg"], thumbnailGenerator: generator,
            thumbnailDecoder: PreviewFixtures.thumbnailDecoder)
        defer { folder.remove() }
        let item = try #require(folder.item(named: "a.jpg"))
        let request = try await folder.environment.thumbnailRequestBuilder.makeRequest(for: item)
        let key = try await folder.environment.thumbnailService.requestThumbnail(for: request).key
        let file = folder.directory.appendingPathComponent("Chidori/ThumbnailCache")
            .appendingPathComponent(key.relativePath)
        try #require(FileManager.default.fileExists(atPath: file.path))
        try damagedJPEG.write(to: file)
        if isDamagedAgain {
            generator.makeDamagedOnes()
        }

        let grid = SmallGrid(model: folder.model)
        defer { grid.coordinator.tearDown() }
        grid.update()
        await waitUntil { ![nil, .loading].contains(folder.model.thumbnailStates[item.id]) }
        grid.update()
        #expect(generator.callCount == 2)
        let cell = try #require(grid.collectionView.item(at: IndexPath(item: 0, section: 0)))
        #expect(cell.view.accessibilityLabel() == (isDamagedAgain ? "a.jpg, Photo, Unavailable" : "a.jpg, Photo"))
        let cached = try? Data(contentsOf: file)
        #expect(cached == (isDamagedAgain ? nil : PreviewFixtures.thumbnailData(seed: 1)))
    }
}
#endif

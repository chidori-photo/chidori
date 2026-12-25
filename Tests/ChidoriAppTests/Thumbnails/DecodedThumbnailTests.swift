// Covers the scenarios about decoded thumbnails in features/browsing/large-folders.feature
// and "A damaged thumbnail is made again" in features/thumbnails/thumbnail-service.feature.
#if DEBUG
import AppKit
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices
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

// One after another, because a held decoder blocks one of Swift's few shared threads.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(10)))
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

    /// Loads the thumbnails of three photos with a decoder that is held, and returns once the
    /// first is being decoded and the others wait, in this order.
    private func holdDecoding(
        _ gate: AppTestGate, _ priorities: [ThumbnailPriority]
    ) async throws -> (LargeFolder, FakeThumbnailDecoder) {
        let decoder = FakeThumbnailDecoder(gate: gate)
        let folder = try await LargeFolder(
            names: ["a.jpg", "b.jpg", "c.jpg"], thumbnailDecoder: decoder, maxDecodes: 1)
        folder.model.loadItemsIfNeeded(ids: try #require(folder.model.folderContents).snapshot.itemIDs)
        await waitUntil { folder.items.count == 3 }
        for (index, priority) in priorities.enumerated() {
            folder.model.requestThumbnail(for: folder.items[index], priority: priority)
            let end = SuspendingClock.now + hangLimit
            while await folder.environment.thumbnailDecoding.waitingCount < index || decoder.files.isEmpty,
                  SuspendingClock.now < end {
                await Task.yield()
            }
        }
        return (folder, decoder)
    }

    @Test func aPhotoInViewIsDecodedBeforeOneLoadedAhead() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let (folder, decoder) = try await holdDecoding(gate, [.visible, .prefetch, .visible])
        defer { folder.remove() }
        let ids = folder.items.map(\.id)
        #expect(ids.map { folder.model.thumbnailStates[$0] } == [.loading, .loading, .loading])
        gate.open()
        await waitUntil { folder.showsDetailsAndThumbnails(of: ids) }
        let decoded = decoder.files.map(FakeThumbnailDecoder.pixels)
        #expect(decoded == [ids[0], ids[2], ids[1]].map { folder.thumbnail(of: $0) })
    }

    @Test func aPhotoThatComesIntoViewWhileItWaitsIsDecodedNextAndOnlyOnce() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let (folder, decoder) = try await holdDecoding(gate, [.visible, .prefetch, .prefetch])
        defer { folder.remove() }
        let ids = folder.items.map(\.id)
        folder.model.requestThumbnail(for: folder.items[2], priority: .visible)
        gate.open()
        await waitUntil { folder.showsDetailsAndThumbnails(of: ids) }
        let decoded = decoder.files.map(FakeThumbnailDecoder.pixels)
        #expect(decoded == [ids[0], ids[2], ids[1]].map { folder.thumbnail(of: $0) })
    }

    @Test func aPhotoThatIsOnlyLoadedAheadByNowIsDecodedLast() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let (folder, decoder) = try await holdDecoding(gate, [.visible, .visible, .visible])
        defer { folder.remove() }
        let ids = folder.items.map(\.id)
        // It scrolls out of the grid, but the filmstrip still loads it ahead.
        folder.model.requestThumbnail(for: folder.items[1], priority: .prefetch, owner: UUID())
        folder.model.cancelThumbnailRequest(for: ids[1])
        gate.open()
        await waitUntil { folder.showsDetailsAndThumbnails(of: ids) }
        let decoded = decoder.files.map(FakeThumbnailDecoder.pixels)
        #expect(decoded == [ids[0], ids[2], ids[1]].map { folder.thumbnail(of: $0) })
    }

    @Test func aPhotoScrolledAwayIsNotDecodedAndAChangedOneNotShown() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let (folder, decoder) = try await holdDecoding(gate, [.visible, .visible, .visible])
        defer { folder.remove() }
        let (changed, gone, last) = (folder.items[0], folder.items[1], folder.items[2])
        // The first is being decoded, which can't be stopped.
        folder.model.invalidateThumbnail(for: changed.id)
        folder.model.cancelThumbnailRequest(for: gone.id)
        gate.open()
        await waitUntil { folder.thumbnail(of: last.id) != nil }
        #expect(decoder.callCount == 2)
        await waitUntilMainThreadIsIdle()
        #expect(folder.model.thumbnailStates[changed.id] == nil)
        #expect(folder.model.thumbnailStates[gone.id] == nil)
    }

    /// What the model noted about the first wait must not count for the second one.
    @Test(arguments: [false, true])
    func aPhotoThatComesBackIsLoadedAgain(afterAnotherFolder: Bool) async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        let (folder, _) = try await holdDecoding(gate, [.visible, .visible])
        defer { folder.remove() }
        let item = folder.items[1]
        if afterAnotherFolder {
            folder.model.clearThumbnailState()
        } else {
            folder.model.cancelThumbnailRequest(for: item.id)
        }
        folder.model.requestThumbnail(for: item)
        gate.open()
        await waitUntil { folder.thumbnail(of: item.id) != nil }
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

    /// AppKit keeps cells that are out of view to use them again. Their pictures would take
    /// memory that `AppModel` doesn't know about and can't free.
    @Test func onlyCellsInViewHoldPictures() async throws {
        let folder = try await LargeFolder(names: names)
        defer { folder.remove() }
        let grid = SmallGrid(model: folder.model)
        defer { grid.coordinator.tearDown() }
        try await folder.scrollThroughFolder()

        /// Looks right after the layout. Whatever is missing now would flash on the screen.
        func check(_ step: String) throws {
            grid.collectionView.layoutSubtreeIfNeeded()
            let inView = try grid.collectionView.indexPathsForVisibleItems().sorted().map { path in
                try #require(grid.collectionView.item(at: path)?.view)
            }
            try #require(!inView.isEmpty)
            let expected = grid.shownItemIDs.map { id in
                if case .loaded(let thumbnail)? = folder.model.thumbnailStates[id] { thumbnail.image } else { nil as NSImage? }
            }
            #expect(zip(inView, expected).allSatisfy { $1 != nil && picture(in: $0) === $1 }, "\(step)")
            let waiting = grid.collectionView.subviews.filter { cell in !inView.contains { $0 === cell } }
            #expect(waiting.allSatisfy { picture(in: $0) == nil }, "\(step)")
            cellsThatWaited += waiting.count
        }
        var cellsThatWaited = 0
        grid.update()
        try check("at first")
        for round in 1...2 {
            grid.scrollToEnd()
            try check("at the end, \(round)")
            grid.scrollToStart()
            try check("at the start, \(round)")
        }
        for width in [360.0, 200, 340, 700, 520, 400] {
            grid.window.setContentSize(NSSize(width: width, height: 300))
            try check("\(width) points wide")
        }
        // Some cells get the photo again that they had.
        grid.collectionView.reloadData()
        try check("after a refresh")
        #expect(cellsThatWaited > 0)

        // Neither a selection nor a label takes the picture away or replaces it.
        let first = IndexPath(item: 0, section: 0)
        let cell = try #require(grid.collectionView.item(at: first)?.view)
        let before = try #require(picture(in: cell))
        folder.model.selectItem(folder.items[0].id)
        grid.update()
        try check("selected")
        await folder.model.setSelectedItemLabel(.red)
        grid.update()
        try check("labeled")
        #expect(grid.collectionView.item(at: first)?.view === cell)
        #expect(cell.accessibilityLabel()?.contains("Red") == true)
        #expect(picture(in: cell) === before)
    }

    @Test func aCellThatGetsTheSamePhotoAgainIsNotEmpty() throws {
        let cell = ThumbnailCollectionItem()
        let item = try cellItem()
        let state = try loadedThumbnail(.landscape)
        for show in [
            { cell.configure(item: item, state: state) },
            { cell.configurePlaceholder(itemID: 1) },
            { cell.configureUnavailable(itemID: 1) },
        ] {
            show()
            let before = try #require(picture(in: cell.view))
            cell.releasePicture()
            #expect(picture(in: cell.view) == nil)
            show()
            #expect(picture(in: cell.view) === before)
        }
    }

    private func picture(in cell: NSView) -> NSImage? {
        cell.subviews.compactMap { $0 as? NSImageView }.first?.image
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

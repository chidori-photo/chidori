// Covers which thumbnails stay in memory in features/browsing/large-folders.feature, without
// an app model.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A thumbnail that takes 4 bytes for each pixel.
private func thumbnail(pixels: Int = 1) throws -> DecodedThumbnail {
    let size = try #require(PixelSize(width: pixels, height: 1))
    let photo = try #require(LargePhoto(
        size: size, fullSize: size, pixels: Data(count: pixels * LargePhoto.bytesPerPixel)))
    return try #require(DecodedThumbnail(photo))
}

@MainActor
private func sumOfBytes(_ thumbnails: ThumbnailsInMemory) -> Int64 {
    thumbnails.states.values.reduce(0) {
        if case .loaded(let thumbnail) = $1 { $0 + thumbnail.byteCount } else { $0 }
    }
}

@MainActor
struct ThumbnailsInMemoryTests {
    /// Many random steps, as from cells, requests and refreshes in any order.
    @Test func theBytesAreAlwaysTheSumOfTheLoadedOnes() throws {
        var random = SplitMix64(seed: 493)
        let thumbnails = ThumbnailsInMemory(byteLimit: 200, countLimit: 12)
        let pictures = try (1...9).map { try thumbnail(pixels: $0) }
        for step in 0..<3_000 {
            let id = Int64(random.next() % 40)
            switch random.next() % 12 {
            case 0: thumbnails[id] = nil
            case 1: thumbnails[id] = .loading
            case 2: thumbnails.noteFailure(LargePhotoError.missing, for: id)
            case 3: thumbnails.forgetFailure(of: id)
            case 4: thumbnails.noteShown(id)
            case 5 where step % 50 == 0: thumbnails.removeAll()
            case 5: thumbnails.forgetFailures()
            default: thumbnails.store(pictures[Int(random.next() % 9)], for: id)
            }
            let loaded = thumbnails.states.values.count { if case .loaded = $0 { true } else { false } }
            try #require(thumbnails.byteCount == sumOfBytes(thumbnails), "step \(step)")
            try #require(thumbnails.loadedCount == loaded, "step \(step)")
            try #require(thumbnails.byteCount <= 200 && loaded <= 12, "step \(step)")
            let failed = thumbnails.states.filter { $0.value == .unavailable }
            try #require(Set(thumbnails.failures.keys) == Set(failed.keys), "step \(step)")
        }
    }

    @Test func thoseNotShownForLongestGoFirst() throws {
        let thumbnails = ThumbnailsInMemory(byteLimit: 1_000, countLimit: 3)
        for id in 1...3 as ClosedRange<Int64> { thumbnails.store(try thumbnail(), for: id) }
        thumbnails.noteShown(1)
        thumbnails.store(try thumbnail(), for: 4)
        #expect(Set(thumbnails.states.keys) == [1, 3, 4])
        // One without a thumbnail doesn't take a place.
        thumbnails.noteShown(99)
        thumbnails.store(try thumbnail(), for: 5)
        #expect(Set(thumbnails.states.keys) == [1, 4, 5])
    }

    /// The memory counts and not only the number: one large thumbnail pushes out several.
    @Test func aLargeThumbnailPushesOutAsManyAsNeeded() throws {
        let thumbnails = ThumbnailsInMemory(byteLimit: 16, countLimit: 100)
        for id in 1...4 as ClosedRange<Int64> { thumbnails.store(try thumbnail(), for: id) }
        #expect(thumbnails.loadedCount == 4, "exactly the limit")
        thumbnails.store(try thumbnail(pixels: 2), for: 5)
        #expect(Set(thumbnails.states.keys) == [3, 4, 5])
        // Another one for the same photo counts instead of the old one.
        thumbnails.store(try thumbnail(pixels: 2), for: 5)
        #expect(Set(thumbnails.states.keys) == [3, 4, 5])
    }

    @Test func whatAViewShowsStaysEvenBeyondTheLimit() throws {
        let thumbnails = ThumbnailsInMemory(byteLimit: 1_000, countLimit: 2)
        thumbnails.visibleItemIDs = { [1, 2, 3] }
        for id in [1, 2, 3, 4] as [Int64] { thumbnails.store(try thumbnail(), for: id) }
        #expect(Set(thumbnails.states.keys) == [1, 2, 3])
        #expect(thumbnails.byteCount == 12)
    }

    @Test func thoseOutOfViewGoWhenMemoryIsShort() async throws {
        let thumbnails = ThumbnailsInMemory(byteLimit: 1_000, countLimit: 100)
        thumbnails.visibleItemIDs = { [2] }
        for id in [1, 2, 3] as [Int64] { thumbnails.store(try thumbnail(), for: id) }
        thumbnails[4] = .loading
        let pressure = FakeMemoryPressure()
        thumbnails.releaseHiddenWhenMemoryIsShort(pressure.observe)
        pressure.occur()
        await waitUntil { thumbnails.loadedCount == 1 }
        #expect(Set(thumbnails.states.keys) == [2, 4])
    }

    /// SwiftUI compares the count, and would build the grid again for nothing.
    @Test func onlyRealChangesCount() throws {
        let thumbnails = ThumbnailsInMemory(byteLimit: 1_000, countLimit: 100)
        thumbnails[1] = nil
        thumbnails.forgetFailure(of: 1)
        thumbnails.forgetFailures()
        thumbnails.noteShown(1)
        #expect(thumbnails.changeCount == 0)
        thumbnails.store(try thumbnail(), for: 1)
        #expect(thumbnails.changeCount == 1)
        thumbnails.noteShown(1)
        #expect(thumbnails.changeCount == 1)
    }

    @Test func onlyFailedOnesCanBeAskedForAgain() throws {
        let thumbnails = ThumbnailsInMemory(byteLimit: 1_000, countLimit: 100)
        thumbnails.store(try thumbnail(), for: 1)
        thumbnails[2] = .loading
        for id in [3, 4] as [Int64] { thumbnails.noteFailure(LargePhotoError.missing, for: id) }
        for id in 1...3 as ClosedRange<Int64> { thumbnails.forgetFailure(of: id) }
        #expect(Set(thumbnails.states.keys) == [1, 2, 4])
        thumbnails.forgetFailures()
        #expect(Set(thumbnails.states.keys) == [1, 2])
        #expect(thumbnails.failures.isEmpty)
    }
}

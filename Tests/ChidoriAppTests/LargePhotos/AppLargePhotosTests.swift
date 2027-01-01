// Covers features/browsing/large-photos.feature, and how the app connects Loupe view with
// indexing for features/indexing/making-way.feature.
import CoreGraphics
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriApp

/// Decodes everything to one gray pixel, and counts the files it reads. With a
/// gate, reads wait until the test opens it.
private final class PixelLoader: LargePhotoLoader, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    private var gate: AppTestGate?

    var readCount: Int { lock.withLock { count } }

    func block(with gate: AppTestGate) {
        lock.withLock { self.gate = gate }
    }

    func readFile(atPath path: String, isCanceled: () -> Bool) throws -> ReadPicture {
        let gate = lock.withLock {
            count += 1
            return self.gate
        }
        gate?.blockUntilOpen()
        return ReadPicture(data: Data([128, 128, 128, 255]), file: nil)
    }

    func decode(_ file: Data, at size: LargePhotoSize) throws(LargePhotoError) -> LargePhoto {
        guard let size = PixelSize(width: 1, height: 1),
              let photo = LargePhoto(size: size, fullSize: size, pixels: file) else {
            throw .damaged
        }
        return photo
    }
}

@MainActor
@Suite(.timeLimit(.minutes(4)))
struct AppLargePhotosTests {
    private let loader = PixelLoader()
    private let pressure = FakeMemoryPressure()
    private let box = PixelSize(width: 100, height: 100)!

    private func makeEnvironment(
        in directory: URL,
        userWaits: UserWaits = UserWaits(),
        indexingReader: NASReader? = NASReader(),
        folderTreeReader: NASReader = NASReader()
    ) throws -> AppEnvironment {
        let mountResolver = FakeMountResolver(path: "/Volumes/Test")
        // Only a photo whose file is the one of `makePhoto` is kept in memory.
        let files = (["a"] + (0..<10).map(String.init)).map {
            FileEntry(name: "\($0).jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
        }
        return try AppEnvironment.open(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: FakeFileSystem(["/Volumes/Test/Library": files]),
            mountResolver: mountResolver,
            connection: FakeVolumeConnection(mountResolver: mountResolver),
            userWaits: userWaits,
            indexingReader: indexingReader,
            folderTreeReader: folderTreeReader,
            thumbnailCacheDirectoryURL: directory.appendingPathComponent("Thumbnails"),
            largePhotoLoader: loader,
            observeMemoryPressure: pressure.observe
        )
    }

    private func makePhoto(
        _ name: String = "a.jpg",
        in environment: AppEnvironment
    ) throws -> MediaItem {
        if try environment.catalogStore.rootFolder() == nil {
            try addLibraryRoot(to: environment)
        }
        let root = try #require(try environment.catalogStore.rootFolder())
        return try MediaItem(
            id: 1,
            volumeID: root.volumeID,
            folderID: root.id,
            kind: .photo,
            path: RelativePath("Library/\(name)"),
            metadata: .photo(PhotoMetadata()),
            fileSize: 100,
            modifiedAt: 1_000,
            dateAdded: 1_000,
            contentFingerprint: nil
        )
    }

    @Test func largePhotosDontWaitForIndexingOrTheFolderTree() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = AppTestGate()
        defer { gate.open() }
        let indexing = NASReader(maxReads: 1, maxThreads: 1)
        let folderTree = NASReader(maxReads: 1, maxThreads: 1)
        let environment = try makeEnvironment(
            in: directory, indexingReader: indexing, folderTreeReader: folderTree
        )
        let photo = try makePhoto(in: environment)
        for reader in [indexing, folderTree] {
            Task { try? await reader.read { gate.blockUntilOpen() } }
            await waitUntil { reader.runningCount == 1 }
        }

        _ = try await environment.largePhotos.show(photo, fitting: box)
        #expect(loader.readCount == 1)
    }

    @Test func indexingMakesWayForThePhotoInLoupeView() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        let held = OpenCounter()
        let userWaits = UserWaits { _ in held.increment() }
        let environment = try makeEnvironment(in: directory, userWaits: userWaits, indexingReader: nil)
        let photo = try makePhoto(in: environment)
        let call = Task { try await environment.largePhotos.show(photo, fitting: box) }
        await waitUntil { loader.readCount == 1 }
        #expect(userWaits.isWaiting)

        let ended = OpenCounter()
        let check = Task {
            defer { ended.increment() }
            var rescan = ScheduledRescan()
            try await environment.indexer.rescanScheduledFolders(&rescan)
        }
        await waitUntil { held.value == 1 || ended.value == 1 }
        #expect(ended.value == 0)
        gate.open()
        _ = try await call.value
        _ = await check.result
        #expect(held.value == 1)
        #expect(!userWaits.isWaiting)
    }

    @Test func onlyAFewReadsWaitForAStalledNAS() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = AppTestGate()
        defer { gate.open() }
        loader.block(with: gate)
        let environment = try makeEnvironment(in: directory)
        let photos = environment.largePhotos
        var calls: [Task<LargePhoto, any Error>] = []
        for number in 0..<10 {
            let photo = try makePhoto("\(number).jpg", in: environment)
            calls.append(Task { try await photos.show(photo, fitting: box) })
            // The limit only ends a test that fails.
            let deadline = SuspendingClock.now + hangLimit
            while await photos.callCount == number, SuspendingClock.now < deadline {
                await pauseBetweenPolls()
            }
            let didStart = await photos.callCount > number
            #expect(didStart, "photo \(number) was never asked for")
            guard didStart else { return }
        }
        let last = calls.removeLast()
        for call in calls {
            await #expect(throws: CancellationError.self) { try await call.value }
        }
        gate.open()
        _ = try await last.value
        // The four threads, and the photo asked for last.
        #expect(loader.readCount <= 5)
    }

    @Test func memoryPressureFreesLargePhotos() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = try makeEnvironment(in: directory)
        let photo = try makePhoto(in: environment)
        for _ in 1...2 {
            _ = try await environment.largePhotos.show(photo, fitting: box)
        }
        #expect(loader.readCount == 1)

        pressure.occur()
        // The app frees them a moment later, so look until the photo is read again.
        let end = ContinuousClock.now + hangLimit
        while loader.readCount == 1, ContinuousClock.now < end {
            _ = try await environment.largePhotos.show(photo, fitting: box)
        }
        #expect(loader.readCount == 2)
    }

    /// macOS lets go of what the app does then only some time later. The catalog
    /// must not stay open until that happens.
    @Test func waitingForMemoryPressureDoesntKeepTheCatalogOpen() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var environment: AppEnvironment? = try makeEnvironment(in: directory)
        weak let photos = environment?.largePhotos
        #expect(photos != nil)
        environment = nil
        #expect(photos == nil)
        // Nothing is left to free, which must not matter.
        pressure.occur()
    }

    @Test func imageHasThePixelsOfThePhoto() throws {
        // Blue, green, red and alpha: a red pixel, then a half-transparent blue one.
        let pixels = Data([0, 0, 255, 255, 128, 0, 0, 128])
        let size = try #require(PixelSize(width: 2, height: 1))
        let photo = try #require(LargePhoto(size: size, fullSize: size, pixels: pixels))
        let image = try #require(photo.makeCGImage())
        #expect(image.colorSpace?.name == CGColorSpace.displayP3)

        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let context = try #require(CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 2, height: 1))
        let drawn = Data(bytes: try #require(context.data), count: 8)
        #expect(Array(drawn) == [255, 0, 0, 255, 0, 0, 128, 128])
        #expect(LargePhoto(size: size, fullSize: size, pixels: Data(count: 7)) == nil)
    }
}

// Covers features/browsing/large-photos.feature, Loupe view in
// features/indexing/making-way.feature, and features/labeling/photo-i-see.feature.
import Foundation
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices
@testable import ChidoriPersistence

// The time limit only ends a test that would otherwise wait forever.
@Suite(.timeLimit(.minutes(1)))
struct LargePhotosTests {
    /// Every photo has 40 x 30 pixels, so decoded at this size it takes 1,200 bytes.
    private static let box = PixelSize(width: 20, height: 15)!
    private static let photoBytes = 20 * 15 * 4

    private let catalog: TestCatalog
    private let mounts = FakeMountResolver(path: testMountPath)
    private let connection: FakeVolumeConnection
    private let loader = FakeLargePhotoLoader()
    private let stall = StalledReads()
    private let timeLimit = ManualTimeLimit()

    init() throws {
        catalog = try makeCatalog()
        connection = FakeVolumeConnection(mountResolver: mounts)
        // A file elsewhere, which the connection check can read.
        let other = try catalog.database.seedFolder(
            parentID: catalog.root.id, path: "Library/Other", indexState: .indexed
        )
        _ = try addItem("other.jpg", folderID: other.id, folder: "Library/Other")
    }

    private func makePhotos(
        memoryLimit: Int = 1 << 20, userWaits: UserWaits? = nil, fileSystem: (any FileSystem)? = nil,
        reader: NASReader? = nil
    ) -> LargePhotos {
        LargePhotos(
            store: catalog.database,
            connectionCheckCatalog: catalog.database,
            connection: connection,
            loader: loader,
            fileSystem: fileSystem,
            reader: reader ?? makeReader(maxThreads: 4),
            userWaits: userWaits,
            memoryLimit: memoryLimit,
            randomSeed: 7
        )
    }

    /// A reader whose time limit passes when the test says so.
    private func makeReader(maxThreads: Int) -> NASReader {
        NASReader(maxReads: 1, maxThreads: maxThreads) { [timeLimit] in timeLimit.schedule($0) }
    }

    /// Adds an item to the catalog, or changes it if there already is one.
    private func addItem(
        _ name: String,
        kind: MediaKind = .photo,
        folderID: Int64? = nil,
        folder: String = "Library",
        modifiedAt: Int64 = 1_000
    ) throws -> MediaItem {
        let folderID = folderID ?? catalog.root.id
        let metadata: TechnicalMetadata = switch kind {
        case .photo: .photo(try PhotoMetadata())
        case .video: .video(try VideoMetadata())
        case .unsupported: .unsupported
        }
        try catalog.database.upsertMediaItems([
            MediaItemDraft(
                volumeID: catalog.root.volumeID,
                folderID: folderID,
                kind: kind,
                path: try RelativePath("\(folder)/\(name)"),
                metadata: metadata,
                fileSize: 100,
                modifiedAt: modifiedAt,
                dateAdded: 1_000
            ),
        ])
        return try #require(
            try catalog.database.mediaItems(inFolder: folderID).first { $0.displayName == name }
        )
    }

    /// Adds photos called 0.jpg, 1.jpg and so on, with their files.
    private func addPhotos(_ count: Int) throws -> [MediaItem] {
        try (0..<count).map { number in
            loader.setFile(absolute("Library/\(number).jpg"), "40 30")
            return try addItem("\(number).jpg")
        }
    }

    /// Makes reads of these files block until the test lets them go on.
    private func blockReads(of names: Set<String>) {
        loader.setBeforeRead { [stall] name in
            if names.contains(name) {
                try stall.block()
            }
        }
    }

    private func waitUntilIdle(_ photos: LargePhotos) async throws {
        try await waitForState { await !photos.isLoading }
    }

    // MARK: - Twins

    /// Another photo with the same size and time can take the place of the first one, and
    /// then it is another item (issue #513).
    @Test func anotherItemInTheSamePlaceIsReadAgain() async throws {
        let old = try addPhotos(1)[0]
        let new = try MediaItem(
            id: old.id + 100, volumeID: old.volumeID, folderID: old.folderID, kind: old.kind, path: old.path,
            metadata: old.metadata, fileSize: old.fileSize, modifiedAt: old.modifiedAt,
            dateAdded: old.dateAdded, contentFingerprint: nil
        )
        let photos = makePhotos()
        for item in [old, old, new, new] { _ = try await photos.show(item, fitting: Self.box) }
        #expect(loader.reads == ["0.jpg", "0.jpg"])
        _ = try await photos.fullSize(of: old)
        _ = try await photos.fullSize(of: new)
        #expect(loader.reads.count == 4)
    }

    // MARK: - Replaced while loading

    /// Another photo with the same size and time takes a file's place, and a check notices that.
    private func replace(_ item: MediaItem, with content: String, in photos: LargePhotos) async {
        loader.setFile(absolute("Library/\(item.displayName)"), content)
        await photos.forget(item)
    }

    /// Makes decoding block until the test lets it go on: the old file is read by then.
    private func blockDecodes() {
        loader.setBeforeDecode { [stall] in try stall.block() }
    }

    /// Asks for a photo. The counter says whether that is done, so that a test that waits for a read
    /// that never comes goes on and fails.
    private func ask(
        _ item: MediaItem, of photos: LargePhotos
    ) -> (task: Task<LargePhoto, any Error>, done: TestCounter) {
        let done = TestCounter()
        let task = Task {
            defer { _ = done.increment() }
            return try await photos.show(item, fitting: Self.box)
        }
        return (task, done)
    }

    @Test func aPhotoWhoseFileWasReplacedWhileItWasLoadedIsLoadedOnceMore() async throws {
        defer { stall.open() }
        let item = try addPhotos(1)[0]
        blockDecodes()
        let photos = makePhotos()
        let asked = ask(item, of: photos)
        try await stall.waitForBlocked(1)

        await replace(item, with: "80 60", in: photos)
        stall.letNewReadsPass()
        stall.release(1)

        #expect(try await asked.task.value.fullSize == PixelSize(width: 80, height: 60))
        #expect(loader.reads == ["0.jpg", "0.jpg"])
        #expect(await photos.cachedBytes == 0, "a second reading is only shown")
        for _ in 1...2 {
            #expect(try await photos.show(item, fitting: Self.box).fullSize == PixelSize(width: 80, height: 60))
        }
        #expect(loader.reads.count == 3, "the reading after it is kept")
    }

    @Test func aPhotoLoadedAheadWhoseFileWasReplacedIsLoadedOnceMore() async throws {
        defer { stall.open() }
        let items = try addPhotos(2)
        blockDecodes()
        let photos = makePhotos()
        let first = Task { try await photos.show(items[0], fitting: Self.box, next: items[1]) }
        try await stall.waitForBlocked(1)
        stall.release(1)
        _ = try await first.value
        try await stall.waitForRead(2)

        await replace(items[1], with: "80 60", in: photos)
        stall.letNewReadsPass()
        stall.release(2)
        try await waitUntilIdle(photos)

        // Not kept, and so not there to be loaded ahead again and again either.
        #expect(loader.reads == ["0.jpg", "1.jpg", "1.jpg"])
        #expect(try await photos.show(items[1], fitting: Self.box).fullSize == PixelSize(width: 80, height: 60))
        #expect(loader.reads.count == 4)
    }

    /// It reads once, but nobody knows yet which item the file is now, so it isn't kept: it was asked
    /// for before the file was replaced.
    @Test func aPhotoReplacedWhileItsReadWaitsForItsTurnIsReadOnce() async throws {
        let mountLookup = StalledReads()
        defer {
            mountLookup.open()
            stall.open()
        }
        let item = try addPhotos(1)[0]
        let reader = makeReader(maxThreads: 4)
        let photos = makePhotos(reader: reader)
        connection.setBeforeMountLookup { try? mountLookup.block() }
        let asked = ask(item, of: photos)
        try await mountLookup.waitForBlocked(1)
        // Something else gets in line for the reader, ahead of the photo's own read.
        let other = Task { [stall] in try await reader.read { try stall.block() } }
        try await waitUntil { reader.waitingCount == 1 }
        mountLookup.open()
        try await stall.waitForBlocked(1)
        try await waitUntil { reader.waitingCount == 1 }

        await replace(item, with: "80 60", in: photos)
        stall.open()

        #expect(try await asked.task.value.fullSize == PixelSize(width: 80, height: 60))
        try await other.value
        #expect(loader.reads == ["0.jpg"])
        #expect(await photos.cachedBytes == 0)
        _ = try await photos.show(item, fitting: Self.box)
        #expect(loader.reads == ["0.jpg", "0.jpg"])
    }

    /// Twice is enough for one call, or files that change all the time would keep it going for ever.
    @Test func replacedAgainWhileItIsLoadedOnceMoreItIsShownButNotKept() async throws {
        defer { stall.open() }
        let item = try addPhotos(1)[0]
        blockDecodes()
        let photos = makePhotos()
        let asked = ask(item, of: photos)
        try await stall.waitForBlocked(1)
        await replace(item, with: "80 60", in: photos)
        stall.release(1)
        try await waitUntil { stall.startedCount == 2 || asked.done.value == 1 }

        await replace(item, with: "120 90", in: photos)
        stall.letNewReadsPass()
        stall.release(2)

        #expect(try await asked.task.value.fullSize == PixelSize(width: 80, height: 60))
        #expect(loader.reads.count == 2)
        #expect(await photos.cachedBytes == 0)
        #expect(try await photos.show(item, fitting: Self.box).fullSize == PixelSize(width: 120, height: 90))
        #expect(loader.reads.count == 3)
    }

    /// The second reading may only bring the photo before the third one, so a later call doesn't wait for it.
    @Test func aCallAfterYetAnotherReplacementDoesNotWaitForTheSecondReading() async throws {
        defer { stall.open() }
        let item = try addPhotos(1)[0]
        blockDecodes()
        let photos = makePhotos()
        let first = ask(item, of: photos)
        try await stall.waitForBlocked(1)
        await replace(item, with: "80 60", in: photos)
        stall.release(1)
        try await waitUntil { stall.startedCount == 2 || first.done.value == 1 }
        await replace(item, with: "120 90", in: photos)

        // The decoder of the second reading stays busy, and another one is free.
        stall.letNewReadsPass()
        let later = ask(item, of: photos)
        // By then it has joined the second reading, or started one of its own.
        try await waitUntil { await photos.callCount == 2 }
        stall.release(2)

        #expect(try await later.task.value.fullSize == PixelSize(width: 120, height: 90))
        await #expect(throws: CancellationError.self) { try await first.task.value }
    }


    /// A photo that shows another file is read again each time, so the earlier one is shown once it is back.
    @Test func aPhotoSaysWhetherItsFileIsTheOneInTheCatalogAndIsOnlyKeptThen() async throws {
        let items = try addPhotos(2)
        let files = TestFileSystem()
        let lookups = TestCounter()
        files.setBeforeEntry { _ in _ = lookups.increment() }
        func save(modifiedAt: Int64?) {
            files.set(absolute("Library"), items.map {
                FileEntry(name: $0.displayName, kind: .regularFile, fileSize: 100, modifiedAt: modifiedAt)
            })
        }
        let photos = makePhotos(fileSystem: files)
        var reads = 0
        for (modifiedAt, source) in [
            (9_000, .anotherFile(.init(size: 100, modifiedAt: 9_000))), (nil, .unclear),
        ] as [(Int64?, PictureSource)] {
            save(modifiedAt: modifiedAt)
            // The next one is loaded ahead, and isn't kept either.
            let photo = try await photos.show(items[0], fitting: Self.box, next: items[1])
            #expect(photo.source == source)
            try await waitUntilIdle(photos)
            // Another file is read twice (`PictureSource.reading`).
            reads += source == .unclear ? 2 : 4
            #expect(loader.reads.count == reads)
            #expect(await photos.cachedBytes == 0)
        }
        files.set(absolute("Library"), [])
        #expect(try await photos.show(items[0], fitting: Self.box).source == .anotherFile(nil))

        // Only whole seconds count.
        save(modifiedAt: 1_900)
        reads = loader.reads.count
        for _ in 1...2 {
            #expect(try await photos.show(items[0], fitting: Self.box).source == .knownFile)
        }
        #expect(loader.reads.count == reads + 1)
        #expect(lookups.value == loader.reads.count, "one for each time a photo is read")
    }

    /// The Mac still says the size and time of the photo that was in this place before.
    @Test func aLargePhotoOfAnotherFileIsNotTakenForTheKnownOneAlthoughTheMacStillSaysTheOldSize() async throws {
        let item = try addPhotos(1)[0]
        let nas = FakeNAS()
        nas.tellFolderTimes(by: FakeClock())
        nas.addFile("Library/0.jpg", size: 100, modified: 1_000)
        try nas.cacheLookup(of: "Library/0.jpg")
        nas.addFile("Library/0.jpg", size: 200, modified: 2_000)
        let photos = makePhotos(fileSystem: nas)

        let photo = try await photos.show(item, fitting: Self.box)

        #expect(photo.source == .anotherFile(.init(size: 200, modifiedAt: 2_000)))
        #expect(await photos.cachedBytes == 0)
    }

    /// The file that was open says which one the photo is of, so nobody looks it up.
    @Test func aPhotoThatComesWithItsFileIsNotLookedUp() async throws {
        let item = try addPhotos(1)[0]
        let files = TestFileSystem()
        files.setBeforeEntry { Issue.record("looked up \($0)") }
        let photos = makePhotos(fileSystem: files)
        let other = PictureSource.SeenFile(size: 200, modifiedAt: 1_000)
        loader.setSeenFile(other, of: absolute("Library/0.jpg"))
        #expect(try await photos.show(item, fitting: Self.box).source == .anotherFile(other))
        #expect(await photos.cachedBytes == 0)
        #expect(loader.reads.count == 1, "the photo is surely of this file, so it isn't read once more")

        // Only whole seconds count.
        loader.setSeenFile(.init(size: 100, modifiedAt: 1_900), of: absolute("Library/0.jpg"))
        for _ in 1...2 {
            #expect(try await photos.show(item, fitting: Self.box).source == .knownFile)
        }
        #expect(loader.reads.count == 2)
    }

    /// The files that are there one after the other, by their sizes. The catalog knows the one with 100 bytes.
    /// After the last one, nothing changes anymore.
    ///
    /// - Parameter saysItsFile: For each reading, whether the picture comes with its file. If it does, nobody
    ///   looks.
    @Test(arguments: [
        ([100], [], 100, .knownFile),
        ([200], [], 200, .anotherFile(.init(size: 200, modifiedAt: 1_000))),
        // Replaced once more, before its file was looked up and then after that.
        ([200, 300], [], 300, .anotherFile(.init(size: 300, modifiedAt: 1_000))),
        ([200, 200, 300], [], 200, .unclear),
        // The earlier one is back.
        ([200, 200, 100], [], 200, .unclear),
        // Whatever takes its place afterwards, a picture that comes with its file is of that one.
        ([100, 200], [true], 100, .knownFile),
        ([200, 100], [true], 200, .anotherFile(.init(size: 200, modifiedAt: 1_000))),
        ([200, 200, 100], [false, true], 200, .anotherFile(.init(size: 200, modifiedAt: 1_000))),
    ] as [([Int64], [Bool], Int64, PictureSource)])
    func aPictureIsOnlyTakenForAFileThatWasThereBeforeAndAfterIt(
        sizes: [Int64], saysItsFile: [Bool], seen: Int64, source: PictureSource
    ) {
        // Each reading and each lookup is a step.
        var step = 0
        var readCount = 0
        func file() -> PictureSource.SeenFile {
            .init(size: sizes[min(step, sizes.count - 1)], modifiedAt: 1_000)
        }
        let result = PictureSource.reading(.init(size: 100, modifiedAt: 1_000)) {
            let file = file()
            let saysFile = saysItsFile.indices.contains(readCount) && saysItsFile[readCount]
            // Replaced in the moment after it was read.
            step += 1
            readCount += 1
            return ReadPicture(data: Data("\(file.size)".utf8), file: saysFile ? file : nil)
        } lookUp: {
            #expect(readCount > 0)
            let file = file()
            return file.size == 100 ? .knownFile : .anotherFile(file)
        }
        #expect(result.picture == Data("\(seen)".utf8) && result.source == source)
    }

    // MARK: - Order

    @Test func photoAskedForIsLoadedBeforeItsNeighbors() async throws {
        defer { stall.open() }
        let items = try addPhotos(3)
        blockReads(of: ["1.jpg"])
        let photos = makePhotos()
        let asked = Task {
            try await photos.show(items[1], fitting: Self.box, next: items[2], previous: items[0])
        }
        try await stall.waitForBlocked(1)
        #expect(loader.reads == ["1.jpg"])

        stall.open()
        let photo = try await asked.value
        #expect(photo.size == Self.box)
        #expect(photo.fullSize == PixelSize(width: 40, height: 30))
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["1.jpg", "2.jpg", "0.jpg"])
        #expect(loader.decodes.allSatisfy { $0.size == .fit(Self.box) })
        #expect(loader.ranOnlyOnOwnThreads)
    }

    @Test func goingToTheNextPhotoReadsOnlyTheOneAfterIt() async throws {
        let items = try addPhotos(4)
        let photos = makePhotos()
        _ = try await photos.show(items[1], fitting: Self.box, next: items[2], previous: items[0])
        try await waitUntilIdle(photos)

        _ = try await photos.show(items[2], fitting: Self.box, next: items[3], previous: items[1])
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["1.jpg", "2.jpg", "0.jpg", "3.jpg"])
    }

    @Test func photoThatIsAlreadyBeingLoadedAheadIsntStartedAgain() async throws {
        defer { stall.open() }
        let items = try addPhotos(2)
        blockReads(of: ["1.jpg"])
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1])
        try await stall.waitForBlocked(1)

        let next = Task { try await photos.show(items[1], fitting: Self.box) }
        try await waitForState { await photos.callCount == 2 }
        stall.open()
        _ = try await next.value
        #expect(loader.reads == ["0.jpg", "1.jpg"])
    }

    @Test func onlyTheNewestCallForAPhotoReturnsIt() async throws {
        defer { stall.open() }
        let items = try addPhotos(1)
        blockReads(of: ["0.jpg"])
        let photos = makePhotos()
        let first = Task { try await photos.show(items[0], fitting: Self.box) }
        try await stall.waitForBlocked(1)
        let second = Task { try await photos.show(items[0], fitting: Self.box) }
        try await waitForState { await photos.callCount == 2 }
        stall.open()
        _ = try await second.value
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(loader.reads == ["0.jpg"])
    }

    // MARK: - What the user waits for

    @Test func onlyThePhotoAskedForIsAwaited() async throws {
        defer { stall.open() }
        let items = try addPhotos(3)
        blockReads(of: ["0.jpg", "1.jpg", "2.jpg"])
        let userWaits = UserWaits { _ in }
        let photos = makePhotos(userWaits: userWaits)
        let first = Task { try await photos.show(items[0], fitting: Self.box, next: items[1]) }
        try await stall.waitForBlocked(1)
        #expect(userWaits.isWaiting)
        stall.release(1)
        _ = try await first.value
        try await stall.waitForRead(2)
        #expect(!userWaits.isWaiting, "the next one is only loaded ahead")

        // Now the user goes to it, and then on before it is there.
        let second = Task { try await photos.show(items[1], fitting: Self.box) }
        try await waitForState { userWaits.isWaiting }
        let third = Task { try await photos.show(items[2], fitting: Self.box) }
        await #expect(throws: CancellationError.self) { try await second.value }
        try await stall.waitForRead(3)
        #expect(userWaits.isWaiting)
        third.cancel()
        await #expect(throws: CancellationError.self) { try await third.value }
        #expect(!userWaits.isWaiting)
    }

    /// The user goes back to the photo before, or on to a video, before the large photo is there. It
    /// goes on loading, because it is next to what is shown now, and so does the call for it.
    @Test(arguments: [MediaKind.photo, .video])
    func aPhotoThatIsNowOnlyLoadedAheadIsNoLongerAwaited(shown: MediaKind) async throws {
        defer { stall.open() }
        let items = try addPhotos(2)
        let video = try addItem("2.mov", kind: .video)
        blockReads(of: ["1.jpg"])
        let userWaits = UserWaits { _ in }
        let photos = makePhotos(userWaits: userWaits)
        _ = try await photos.show(items[0], fitting: Self.box)
        let call = Task { try await photos.show(items[1], fitting: Self.box) }
        try await stall.waitForBlocked(1)
        #expect(userWaits.isWaiting)

        if shown == .photo {
            _ = try await photos.show(items[0], fitting: Self.box, next: items[1])
        } else {
            await #expect(throws: LargePhotoError.showThumbnail) {
                try await photos.show(video, fitting: Self.box, previous: items[1])
            }
        }
        #expect(!userWaits.isWaiting)
        #expect(await photos.isLoading)
        // The view cancels it too, but that can come later.
        call.cancel()
        stall.open()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(!userWaits.isWaiting)
        #expect(loader.reads == ["0.jpg", "1.jpg"], "it went on loading")
    }

    /// The user goes from photo to photo, zooms, closes Loupe view and comes back, reads end or
    /// take too long, all in a random order. Once every call has ended, nothing may be left
    /// behind, or indexing would crawl until chidori is quit.
    @Test(arguments: 1...20)
    func nothingIsAwaitedOnceEveryCallHasEnded(seed: UInt64) async throws {
        defer { stall.open() }
        var random = SplitMix64(seed: seed)
        let items = try addPhotos(4) + [addItem("4.mov", kind: .video)]
        loader.setBeforeRead { [stall] _ in try stall.block() }
        let userWaits = UserWaits { _ in }
        // Room for one photo, so that others are loaded again.
        let photos = makePhotos(memoryLimit: Self.photoBytes, userWaits: userWaits)
        var calls: [Task<LargePhoto, any Error>] = []
        for _ in 1...60 {
            let shown = Int.random(in: 0..<items.count, using: &random)
            let (item, next) = (items[shown], items[(shown + 1) % items.count])
            switch Int.random(in: 0..<10, using: &random) {
            case 0..<4: calls.append(Task { try await photos.show(item, fitting: Self.box, next: next) })
            case 4: calls.append(Task { try await photos.fullSize(of: item) })
            case 5, 6: calls.randomElement(using: &random)?.cancel()
            case 7: await photos.freeMemory()
            case 8: stall.releaseNewest()
            default: timeLimit.pass()
            }
            await Task.yield()
        }
        stall.open()
        for call in calls { _ = await call.result }
        #expect(!userWaits.isWaiting)
    }

    @Test func aPhotoThatFailsIsNoLongerAwaited() async throws {
        defer { stall.open() }
        let items = try addPhotos(1)
        blockReads(of: ["0.jpg"])
        let userWaits = UserWaits { _ in }
        let photos = makePhotos(userWaits: userWaits)
        let call = Task { try await photos.show(items[0], fitting: Self.box) }
        try await stall.waitForBlocked(1)
        #expect(userWaits.isWaiting)
        timeLimit.pass()
        await #expect(throws: LargePhotoError.tooSlow) { try await call.value }
        #expect(!userWaits.isWaiting)
    }

    // MARK: - Dropping what isn't needed

    @Test func anotherPhotoDoesntWaitForTheOneAskedForBefore() async throws {
        defer { stall.open() }
        let items = try addPhotos(3)
        blockReads(of: ["0.jpg"])
        let photos = makePhotos()
        let first = Task { try await photos.show(items[0], fitting: Self.box, next: items[1]) }
        try await stall.waitForBlocked(1)

        _ = try await photos.show(items[2], fitting: Self.box)
        #expect(stall.blockedCount == 1)
        await #expect(throws: CancellationError.self) { try await first.value }
        // The neighbor of the first photo isn't needed anymore either.
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg", "2.jpg"])
    }

    @Test func photoAskedForDoesntWaitForOneLoadedAhead() async throws {
        defer { stall.open() }
        let items = try addPhotos(3)
        blockReads(of: ["1.jpg"])
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1])
        try await stall.waitForBlocked(1)

        // Even if it is a neighbor of the new photo too.
        _ = try await photos.show(items[2], fitting: Self.box, previous: items[1])
        #expect(stall.blockedCount >= 1)
        #expect(loader.reads.prefix(3) == ["0.jpg", "1.jpg", "2.jpg"])
    }

    @Test func droppedReadStopsAtItsNextPart() async throws {
        let items = try addPhotos(2)
        loader.setSlow("0.jpg")
        let photos = makePhotos()
        let first = Task { try await photos.show(items[0], fitting: Self.box) }
        try await waitForState { loader.reads == ["0.jpg"] }
        _ = try await photos.show(items[1], fitting: Self.box)
        try await waitForState { loader.canceledReads == ["0.jpg"] }
        await #expect(throws: CancellationError.self) { try await first.value }
    }

    @Test func holdingAnArrowKeyDoesntPileUpReads() async throws {
        defer { stall.open() }
        let items = try addPhotos(30)
        loader.setBeforeRead { [stall] _ in try stall.block() }
        let photos = makePhotos()
        var calls: [Task<LargePhoto, any Error>] = []
        for item in items {
            calls.append(Task { try await photos.show(item, fitting: Self.box) })
            let count = calls.count
            try await waitForState { await photos.callCount == count }
        }
        let last = calls.removeLast()
        for call in calls {
            await #expect(throws: CancellationError.self) { try await call.value }
        }
        #expect(stall.maxBlockedCount <= 4)

        stall.open()
        _ = try await last.value
        #expect(loader.reads.count <= 5)
        #expect(loader.reads.last == "29.jpg")
    }

    @Test func droppedPhotosArentDecodedAllAtOnce() async throws {
        defer { stall.open() }
        let items = try addPhotos(6)
        loader.setBeforeDecode { [stall] in try stall.block() }
        let photos = makePhotos()
        var calls: [Task<LargePhoto, any Error>] = []
        for (number, item) in items.enumerated() {
            calls.append(Task { try await photos.show(item, fitting: Self.box) })
            // Each file is read before the next photo is asked for.
            try await waitForState { loader.reads.count == number + 1 }
        }
        try await stall.waitForBlocked(2)
        stall.open()
        _ = try await calls.removeLast().value
        #expect(stall.maxBlockedCount == 2)
    }

    @Test func cancelingTheCallStopsEverything() async throws {
        defer { stall.open() }
        let items = try addPhotos(2)
        blockReads(of: ["0.jpg"])
        let photos = makePhotos()
        let call = Task { try await photos.show(items[0], fitting: Self.box, next: items[1]) }
        try await stall.waitForBlocked(1)
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(stall.blockedCount == 1)
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg"])
    }

    /// The view cancels the task for the old photo and starts one for the new, and
    /// the old one may arrive last.
    @Test func canceledCallDoesntReplaceTheNewest() async throws {
        defer { stall.open() }
        let items = try addPhotos(2)
        blockReads(of: ["1.jpg"])
        let photos = makePhotos()
        let newest = Task { try await photos.show(items[1], fitting: Self.box) }
        try await stall.waitForBlocked(1)
        let old = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await photos.show(items[0], fitting: Self.box)
        }
        await #expect(throws: CancellationError.self) { try await old.value }
        stall.open()
        _ = try await newest.value
        #expect(loader.reads == ["1.jpg"])
    }

    // MARK: - Other neighbors

    @Test func otherNeighborsWaitForThePhotoAskedFor() async throws {
        defer { stall.open() }
        let items = try addPhotos(5)
        blockReads(of: ["2.jpg"])
        let photos = makePhotos()
        let asked = Task {
            try await photos.show(items[2], fitting: Self.box, next: items[3], previous: items[1])
        }
        try await stall.waitForBlocked(1)
        await photos.loadAhead(next: items[4], previous: items[0], of: items[2], fitting: Self.box)
        stall.open()
        _ = try await asked.value
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["2.jpg", "4.jpg", "0.jpg"])
    }

    @Test func aNeighborThatIsNoLongerOneMakesWay() async throws {
        defer { stall.open() }
        let items = try addPhotos(4)
        blockReads(of: ["1.jpg"])
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1], previous: items[2])
        try await stall.waitForBlocked(1)
        // It still is one, so its read goes on.
        await photos.loadAhead(next: items[1], previous: items[3], of: items[0], fitting: Self.box)
        #expect(loader.reads == ["0.jpg", "1.jpg"])
        await photos.loadAhead(next: items[2], previous: items[3], of: items[0], fitting: Self.box)
        try await waitUntilIdle(photos)
        #expect(stall.blockedCount == 1)
        #expect(loader.reads == ["0.jpg", "1.jpg", "2.jpg", "3.jpg"])
    }

    @Test func aNeighborThatFailedIsntTriedAgainForTheOther() async throws {
        let items = try addPhotos(3)
        loader.failReading(absolute("Library/1.jpg"), .unreadable)
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1])
        try await waitUntilIdle(photos)
        await photos.loadAhead(next: items[1], previous: items[2], of: items[0], fitting: Self.box)
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg", "1.jpg", "2.jpg"])
    }

    /// The view asks for both in tasks of their own, so either can arrive last.
    @Test func neighborsOfAnotherPhotoAreIgnored() async throws {
        let items = try addPhotos(4)
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1])
        try await waitUntilIdle(photos)
        await photos.loadAhead(next: items[3], previous: nil, of: items[2], fitting: Self.box)
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await photos.loadAhead(next: items[3], previous: nil, of: items[0], fitting: Self.box)
        }
        await canceled.value
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg", "1.jpg"])
    }

    @Test func otherNeighborsArentLoadedWhileMemoryIsShort() async throws {
        let items = try addPhotos(3)
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1])
        try await waitUntilIdle(photos)
        await photos.freeMemory()
        await photos.loadAhead(next: items[2], previous: nil, of: items[0], fitting: Self.box)
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg", "1.jpg"])
    }

    // MARK: - Errors

    @Test(arguments: [LargePhotoError.missing, .unreadable], [true, false])
    func failedReadIsTheFilesFaultOnlyIfTheNASAnswers(
        error: LargePhotoError, answers: Bool
    ) async throws {
        let items = try addPhotos(2)
        loader.failReading(absolute("Library/0.jpg"), error)
        connection.setResult(answers ? .succeeded : .failed)
        let photos = makePhotos()
        await #expect(throws: answers ? error : .disconnected) {
            try await photos.show(items[0], fitting: Self.box)
        }
        #expect(connection.readPaths == [absolute("Library/Other/other.jpg")])
        // The next photo is tried all the same.
        _ = try await photos.show(items[1], fitting: Self.box)
    }

    /// Photos next to each other in the catalog are gone together after their folder was
    /// renamed. That isn't an outage, wherever the photo is that the user looks at.
    @Test(arguments: ["Trips/A", "Trips", "Else"], ["Library", "Library/Year"])
    func renamedFolderIsNotAnOutage(photoFolder: String, parent: String) async throws {
        var ids = ["Library": catalog.root.id]
        for path in [parent, "\(parent)/Else", "\(parent)/Trips", "\(parent)/Trips/A", "\(parent)/Trips/B"]
        where ids[path] == nil {
            let above = String(path[..<(try #require(path.lastIndex(of: "/")))])
            ids[path] = try catalog.database.seedFolder(
                parentID: ids[above], path: path, indexState: .indexed
            ).id
        }
        let folder = "\(parent)/\(photoFolder)"
        let photo = try addItem("photo.jpg", folderID: ids[folder], folder: folder)
        let renamed = try #require(ids["\(parent)/Trips/B"])
        // So many that random choices alone would hardly find other.jpg.
        try catalog.database.upsertMediaItems((1...500).map { number in
            try MediaItemDraft(
                volumeID: catalog.root.volumeID, folderID: renamed, kind: .photo,
                path: try RelativePath("\(parent)/Trips/B/\(number).jpg"), metadata: .photo(try PhotoMetadata()),
                fileSize: 100, modifiedAt: 1_000, dateAdded: 1_000
            )
        })
        connection.setResult(.gone)
        connection.setResult(.succeeded, atPath: absolute("Library/Other/other.jpg"))
        loader.failReading(absolute("\(folder)/photo.jpg"), .missing)

        await #expect(throws: LargePhotoError.missing) {
            try await makePhotos().show(photo, fitting: Self.box)
        }
    }

    @Test(arguments: [true, false])
    func slowPhotoGivesUpAtTheTimeLimit(answers: Bool) async throws {
        defer { stall.open() }
        let items = try addPhotos(3)
        blockReads(of: ["0.jpg"])
        connection.setResult(answers ? .succeeded : .failed)
        let photos = makePhotos()
        let slow = Task { try await photos.show(items[0], fitting: Self.box, next: items[1]) }
        try await stall.waitForBlocked(1)
        timeLimit.pass()
        await #expect(throws: answers ? LargePhotoError.tooSlow : .disconnected) {
            try await slow.value
        }
        // Loading ahead now would only block more threads.
        #expect(await !photos.isLoading)
        #expect(loader.reads == ["0.jpg"])
        _ = try await photos.show(items[2], fitting: Self.box)
        #expect(stall.blockedCount == 1)
    }

    @Test func photoThatTakesForeverToDecodeIsDamaged() async throws {
        defer { stall.open() }
        let items = try addPhotos(1)
        loader.setBeforeDecode { [stall] in try stall.block() }
        let photos = LargePhotos(
            store: catalog.database,
            connectionCheckCatalog: catalog.database,
            connection: connection,
            loader: loader,
            reader: makeReader(maxThreads: 4),
            decodingThreads: makeReader(maxThreads: 2),
            randomSeed: 7
        )
        let asked = Task { try await photos.show(items[0], fitting: Self.box) }
        try await stall.waitForBlocked(1)
        timeLimit.pass()
        await #expect(throws: LargePhotoError.damaged) { try await asked.value }
    }

    @Test func remountedVolumeCountsAsADisconnect() async throws {
        let items = try addPhotos(1)
        loader.setBeforeRead { [connection] _ in
            connection.remount()
            throw LargePhotoError.missing
        }
        await #expect(throws: LargePhotoError.disconnected) {
            try await makePhotos().show(items[0], fitting: Self.box)
        }
    }

    @Test func unmountedVolumeIsDisconnected() async throws {
        let items = try addPhotos(1)
        mounts.setPath(nil)
        await #expect(throws: LargePhotoError.disconnected) {
            try await makePhotos().show(items[0], fitting: Self.box)
        }
        #expect(loader.reads.isEmpty)
    }

    @Test(arguments: [
        ("", LargePhotoError.damaged),
        ("not a photo", .unsupported),
    ])
    func contentThatCantBeShownFailsWithoutAConnectionCheck(
        content: String, error: LargePhotoError
    ) async throws {
        let items = try addPhotos(2)
        loader.setFile(absolute("Library/0.jpg"), content)
        let photos = makePhotos()
        await #expect(throws: error) {
            try await photos.show(items[0], fitting: Self.box, next: items[1])
        }
        #expect(connection.readPaths.isEmpty)
        // Its neighbor is loaded ahead all the same.
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg", "1.jpg"])
    }

    @Test func itemsWithoutALargePhotoArentRead() async throws {
        let photo = try addPhotos(1)[0]
        let video = try addItem("clip.mov", kind: .video)
        let unsupported = try addItem("notes.xyz", kind: .unsupported)
        var missing = try addItem("gone.jpg")
        // Its thumbnail alone wouldn't say that it can't be played.
        var missingVideo = try addItem("gone.mov", kind: .video)
        try catalog.database.markMediaItemsMissing(ids: [missing.id, missingVideo.id])
        missingVideo = try #require(try catalog.database.mediaItems(ids: [missingVideo.id]).first)
        missing = try #require(try catalog.database.mediaItems(ids: [missing.id]).first)
        let photos = makePhotos()
        for (item, error) in [
            (video, LargePhotoError.showThumbnail), (unsupported, .unsupported), (missing, .missing),
            (missingVideo, .missing),
        ] {
            await #expect(throws: error) {
                try await photos.show(item, fitting: Self.box)
            }
            await #expect(throws: error) { try await photos.fullSize(of: item) }
        }
        _ = try await photos.show(photo, fitting: Self.box, next: video, previous: missing)
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg"])
    }

    // MARK: - Every pixel

    @Test func everyPixelIsLoadedOnlyOnRequest() async throws {
        let items = try addPhotos(3)
        let photos = makePhotos()
        _ = try await photos.show(items[1], fitting: Self.box, next: items[2], previous: items[0])
        try await waitUntilIdle(photos)
        #expect(!loader.decodes.contains { $0.size == .full })

        let full = try await photos.fullSize(of: items[1])
        #expect(full.isFullSize)
        #expect(full.size == PixelSize(width: 40, height: 30))
        // Zooming out and going on needs nothing new.
        _ = try await photos.show(items[1], fitting: Self.box, next: items[2], previous: items[0])
        _ = try await photos.show(items[2], fitting: Self.box, previous: items[1])
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["1.jpg", "2.jpg", "0.jpg", "1.jpg"])
        #expect(loader.decodes.count { $0.size == .full } == 1)
    }

    @Test func smallPhotoIsntLoadedAgainForEveryPixel() async throws {
        let items = try addPhotos(1)
        let photos = makePhotos()
        let large = try #require(PixelSize(width: 100, height: 100))
        _ = try await photos.show(items[0], fitting: large)
        #expect(try await photos.fullSize(of: items[0]).isFullSize)
        #expect(loader.reads == ["0.jpg"])
    }

    // MARK: - Memory

    @Test func photosStayUnderTheMemoryLimitAndTheOldestGoesFirst() async throws {
        let items = try addPhotos(8)
        let limit = Self.photoBytes * 4
        let photos = makePhotos(memoryLimit: limit)
        for number in 1...6 {
            _ = try await photos.show(
                items[number], fitting: Self.box, next: items[number + 1], previous: items[number - 1]
            )
            try await waitUntilIdle(photos)
            #expect(await photos.cachedBytes <= limit)
        }
        // Each was read once, going forward.
        #expect(loader.reads.sorted() == (0...7).map { "\($0).jpg" })

        // 7, 6 and 5 are the last photo and its neighbors, and 4 came before them.
        for number in [5, 6, 7, 4] {
            _ = try await photos.show(items[number], fitting: Self.box)
        }
        #expect(loader.reads.count == 8)
        _ = try await photos.show(items[3], fitting: Self.box)
        #expect(loader.reads.count == 9)
    }

    @Test func loadingAheadDoesntDisplaceThePhotoShown() async throws {
        let items = try addPhotos(3)
        let photos = makePhotos(memoryLimit: Self.photoBytes)
        for _ in 1...2 {
            _ = try await photos.show(items[1], fitting: Self.box, next: items[2], previous: items[0])
            try await waitUntilIdle(photos)
        }
        #expect(await photos.cachedBytes == Self.photoBytes)
        #expect(loader.reads.count { $0 == "1.jpg" } == 1)
    }

    @Test func photoLargerThanTheLimitIsShownButNotKept() async throws {
        let items = try addPhotos(1)
        let photos = makePhotos(memoryLimit: Self.photoBytes - 1)
        _ = try await photos.show(items[0], fitting: Self.box)
        #expect(await photos.cachedBytes == 0)
    }

    @Test func freeingMemoryAlsoStopsLoadingAhead() async throws {
        defer { stall.open() }
        let items = try addPhotos(3)
        blockReads(of: ["1.jpg"])
        let photos = makePhotos()
        _ = try await photos.show(items[0], fitting: Self.box, next: items[1], previous: items[2])
        try await stall.waitForBlocked(1)
        await photos.freeMemory()
        #expect(await photos.cachedBytes == 0)
        #expect(await !photos.isLoading)

        stall.open()
        _ = try await photos.show(items[0], fitting: Self.box)
        #expect(loader.reads == ["0.jpg", "1.jpg", "0.jpg"])
    }

    @Test func freeingMemoryLetsThePhotoAskedForArrive() async throws {
        defer { stall.open() }
        let items = try addPhotos(2)
        blockReads(of: ["0.jpg"])
        let photos = makePhotos()
        let asked = Task { try await photos.show(items[0], fitting: Self.box, next: items[1]) }
        try await stall.waitForBlocked(1)
        await photos.freeMemory()
        stall.open()
        _ = try await asked.value
        try await waitUntilIdle(photos)
        #expect(loader.reads == ["0.jpg"])
    }

    @Test func photoChangedOnTheNASIsLoadedAgain() async throws {
        let item = try addPhotos(1)[0]
        let photos = makePhotos()
        #expect(try await photos.show(item, fitting: Self.box).fullSize.width == 40)

        loader.setFile(absolute("Library/0.jpg"), "80 60")
        let changed = try addItem("0.jpg", modifiedAt: 2_000)
        #expect(changed.id == item.id)
        #expect(try await photos.show(changed, fitting: Self.box).fullSize.width == 80)
    }
}

/// Like the other `waitUntil` helpers, for conditions that need an actor.
private func waitForState(
    file: String = #fileID,
    line: Int = #line,
    _ condition: @Sendable () async -> Bool
) async throws {
    let deadline = ContinuousClock.now + hangLimit
    while await !condition() {
        guard ContinuousClock.now < deadline else {
            throw WaitTimedOut(file: file, line: line)
        }
        try await Task.sleep(for: .milliseconds(2))
    }
}

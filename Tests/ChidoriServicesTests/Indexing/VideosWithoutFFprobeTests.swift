// Covers checks without the tool for videos in features/app/scheduled-rescans.feature and
// features/indexing/folder-rescan.feature. `RunningChangeChecksTests` has how they end.
import Testing
import ChidoriDomain
@testable import ChidoriServices

/// What a check without ffprobe finds.
private enum VideoState: CaseIterable {
    case new, changed, unreadable
}

@Suite(.timeLimit(.minutes(1)))
struct VideosWithoutFFprobeTests {
    private let library: MoveLibrary
    private var nas: FakeNAS { library.nas }

    /// Every check comes to `Library/Videos` before `Library/Zoo`.
    init() throws {
        // The tests compare the order of the reads, and count how often ffprobe is started.
        library = try MoveLibrary(reader: NASReader(maxReads: 1))
        nas.addFolders("Library/Videos", "Library/Zoo")
        nas.addPhoto("Library/Zoo/1.jpg", "e")
        nas.addPhoto("Library/Zoo/2.jpg", "f")
        nas.setVideoError(nil)
    }

    /// Indexes and checks everything while ffprobe is there.
    private func prepare() async throws {
        try await library.indexEverything()
        try await library.rescanAll()
        _ = nas.takeVideoReads()
    }

    /// Checks all folders without ffprobe, and expects that this is said.
    private func checkWithoutFFprobe() async throws {
        nas.setVideoError(.toolUnavailable)
        await #expect(throws: IndexingError.imageDecoderUnavailable) {
            try await library.rescanAll()
        }
    }

    private func savedTime() throws -> Int64? {
        try library.catalog.database.lastScheduledRescanAt(volumeID: library.catalog.root.volumeID)
    }

    /// Also many videos start ffprobe only once, and none of them needs a connection check.
    @Test(arguments: VideoState.allCases)
    fileprivate func checkGoesOnWithAllOtherFolders(state: VideoState) async throws {
        let paths = (1...5).map { "Library/Videos/\($0).mov" }
        if state != .new {
            nas.setVideoError(state == .unreadable ? .unreadable : nil)
            for path in paths { nas.addPhoto(path, "a") }
        }
        try await prepare()
        if state != .unreadable {
            for path in paths { nas.addPhoto(path, "b") }
        }
        nas.remove("Library/Zoo/1.jpg")
        nas.addFile("Library/Zoo/3.mov", size: 7)
        library.clock.advance(by: 1_000)

        try await checkWithoutFFprobe()

        let reads = nas.takeVideoReads()
        #expect(reads.paths.count == 1)
        // They are for the photo that is gone, before and after looking for it.
        #expect(reads.connectionChecks == 2)
        #expect(try library.missingPaths() == ["Library/Zoo/1.jpg"])
        #expect(try library.folder("Library/Videos").indexState == .indexed)
        #expect(try library.folder("Library/Zoo").indexState == .indexed)
        #expect(try savedTime() == library.clock.nowMilliseconds())
        for path in paths + ["Library/Zoo/3.mov"] {
            let video = try library.item(path)
            #expect(video.kind == .unsupported)
            #expect(video.metadata == .unsupported)
            #expect(video.contentFingerprint != nil)
        }
    }

    @Test func nextCheckWithFFprobeReadsTheVideosOnce() async throws {
        let new = "Library/Videos/new.mov"
        let changed = "Library/Videos/changed.mov"
        nas.addPhoto(changed, "a")
        try await prepare()
        nas.addPhoto(changed, "b")
        nas.addPhoto(new, "c")
        try await checkWithoutFFprobe()
        // Still missing the next day, which is said again.
        try await checkWithoutFFprobe()
        _ = nas.takeVideoReads()

        nas.setVideoError(nil)
        try await library.rescanAll()
        #expect(nas.takeVideoReads().paths == [changed, new])
        #expect(try library.item(new).kind == .video)
        #expect(try library.item(changed).kind == .video)
        try await library.rescanAll()
        #expect(nas.takeVideoReads().paths.isEmpty)
    }

    /// Another program saved it again, with the same content but a new time.
    @Test func videoKeepsWhatIGaveIt() async throws {
        let path = "Library/Videos/clip.mov"
        nas.addFile(path, size: 55, modified: 1_000, content: "c")
        try await prepare()
        try await library.labelAndRead(path)
        try library.give("Rome", to: library.item(path))
        let before = try library.item(path)

        nas.addFile(path, size: 55, modified: 9_000, content: "c")
        try await checkWithoutFFprobe()
        let without = try library.item(path)
        #expect(without.id == before.id)
        #expect(without.modifiedAt == 9_000)
        // The old details with the new time would count as read.
        #expect(without.kind == .unsupported)
        #expect(without.metadata == .unsupported)

        nas.setVideoError(nil)
        try await library.rescanAll()
        let after = try library.item(path)
        #expect(after.metadata == before.metadata)
        for item in [without, after] {
            #expect(item.colorLabel == .red)
            #expect(item.contentFingerprint == before.contentFingerprint)
            #expect(try library.names(item) == ["Rome"])
        }
    }

    /// Nothing says that ffprobe is missing if no video has to be read.
    @Test func unchangedVideosAreNotTouched() async throws {
        nas.addPhoto("Library/Videos/clip.mov", "c")
        try await prepare()
        let before = try library.allItems()
        nas.setVideoError(.toolUnavailable)
        try await library.rescanAll()
        #expect(nas.takeVideoReads().paths.isEmpty)
        #expect(try library.allItems() == before)
    }

    @Test(arguments: [true, false])
    func videoThatComesBackUnchangedKeepsItsDetails(isLabeled: Bool) async throws {
        let path = "Library/Videos/clip.mov"
        nas.addPhoto(path, "c")
        try await prepare()
        if isLabeled { try await library.labelAndRead(path) }
        let before = try library.item(path)
        nas.move("Library/Videos", to: "Elsewhere")
        try await library.rescanAll()
        #expect(try library.item(path).isMissing)

        nas.move("Elsewhere", to: "Library/Videos")
        try await checkWithoutFFprobe()
        #expect(try library.item(path) == before)
    }

    /// Matching looks at the place that the video left, and finds another one there.
    @Test func labelFollowsAMovedVideo() async throws {
        let old = "Library/Videos/clip.mov"
        let new = "Library/Zoo/clip.mov"
        nas.addPhoto(old, "c")
        try await prepare()
        try await library.labelAndRead(old)
        let before = try library.item(old)
        nas.move(old, to: new)
        nas.addPhoto(old, "d")

        nas.setVideoError(.toolUnavailable)
        _ = try? await library.rescan("Library/Zoo", policy: .folderOpen)
        await #expect(throws: IndexingError.imageDecoderUnavailable) {
            try await library.indexer.fingerprintWhatIsLeft()
        }
        // The folder, and then matching where the video was before.
        #expect(nas.takeVideoReads().paths == [new, old])
        #expect(try library.item(new).id == before.id)
        #expect(try library.item(new).colorLabel == .red)
        #expect(try library.item(old).kind == .unsupported)
        #expect(try library.item(old).colorLabel == nil)
    }

    /// A listing can't tell these two apart, so a check reads both again.
    @Test func labelsFollowVideosThatSwapPlaces() async throws {
        let first = "Library/Videos/1.mov"
        let second = "Library/Videos/2.mov"
        nas.addFile(first, size: 55, content: "c")
        nas.addFile(second, size: 55, content: "d")
        try await prepare()
        try await library.labelAndRead(first, second)
        try library.label(second, .blue)
        nas.addFile(first, size: 55, content: "d")
        nas.addFile(second, size: 55, content: "c")

        try await checkWithoutFFprobe()
        #expect(nas.takeVideoReads().paths == [first])
        #expect(try library.item(first).colorLabel == .blue)
        #expect(try library.item(second).colorLabel == .red)
        nas.setVideoError(nil)
        try await library.rescanAll()
        #expect(try library.item(first).kind == .video)
        #expect(try library.item(second).kind == .video)
    }

    /// Whatever else keeps a video from being read says nothing about the next one.
    @Test(arguments: [ImageDecodingError.unreadable, .invalidMetadata, .timedOut])
    func otherFailuresAreTriedForEachVideo(error: ImageDecodingError) async throws {
        try await prepare()
        for name in ["1", "2"] { nas.addPhoto("Library/Videos/\(name).mov", "c") }
        nas.setVideoError(error)
        try await library.rescanAll()
        let reads = nas.takeVideoReads()
        #expect(reads.paths == ["Library/Videos/1.mov", "Library/Videos/2.mov"])
        #expect(reads.connectionChecks == 2)
        #expect(try library.item("Library/Videos/1.mov").kind == .unsupported)
    }

    @Test func openedFolderShowsItsVideosAndSaysOnceThatFFprobeIsMissing() async throws {
        let paths = (1...3).map { "Library/Videos/\($0).mov" }
        nas.addPhoto(paths[0], "a")
        nas.addPhoto("Library/Videos/gone.jpg", "1")
        try await prepare()
        nas.addPhoto(paths[0], "b")
        for path in paths.dropFirst() { nas.addPhoto(path, "c") }
        nas.addPhoto("Library/Videos/new.jpg", "2")
        nas.remove("Library/Videos/gone.jpg")

        nas.setVideoError(.toolUnavailable)
        await #expect(throws: IndexingError.imageDecoderUnavailable) {
            _ = try await library.rescan("Library/Videos", policy: .folderOpen)
        }
        #expect(nas.takeVideoReads().paths.count == 1)
        #expect(try library.folder("Library/Videos").indexState == .indexed)
        #expect(try library.presentPaths("Library/Videos") == ["1.mov", "2.mov", "3.mov", "new.jpg"])
        #expect(try paths.map { try library.item($0).kind } == [.unsupported, .unsupported, .unsupported])

        // Opening it again reads none of them, as for any file that couldn't be read.
        #expect(try await !library.rescan("Library/Videos", policy: .folderOpen).itemsChanged)
        #expect(nas.takeVideoReads().paths.isEmpty)
        nas.setVideoError(nil)
        try await library.rescanAll()
        #expect(nas.takeVideoReads().paths == paths)
    }
}

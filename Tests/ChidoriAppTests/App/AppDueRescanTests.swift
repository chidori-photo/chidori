// Covers when checks start by themselves in features/app/scheduled-rescans.feature.
// `ChangeChecksTests` has the rules for which one is due, and
// `RunningChangeChecksTests` those for running it.
import Foundation
import Observation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let minute: Int64 = 60 * 1_000
private let hour = 60 * minute
private let startTime: Int64 = 1_800_000_000_000

private final class DueClock: CatalogClock, @unchecked Sendable {
    private let lock = NSLock()
    private var now = startTime

    func advance(by milliseconds: Int64) {
        lock.withLock { now += milliseconds }
    }

    func nowMilliseconds() -> Int64 {
        lock.withLock { now }
    }
}

/// Makes fingerprints, or fails like a NAS that went away. It can hold a check
/// until the test lets it go on.
private final class DueHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private var names: [String] = []
    private var fails = false
    private var gate: AppTestGate?

    /// The names of the files it was asked for since the last call.
    func takeNames() -> [String] {
        lock.withLock {
            defer { names = [] }
            return names
        }
    }

    var isAsked: Bool { lock.withLock { !names.isEmpty } }

    func setFails(_ fails: Bool) {
        lock.withLock { self.fails = fails }
    }

    func hold() {
        lock.withLock { gate = AppTestGate() }
    }

    func release() {
        lock.withLock {
            gate?.open()
            gate = nil
        }
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let name = String(path.split(separator: "/").last ?? "")
        let (gate, fails) = lock.withLock {
            names.append(name)
            return (self.gate, self.fails)
        }
        gate?.blockUntilOpen()
        guard !fails else {
            throw ContentHashingError.unavailable
        }
        return try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    }
}

/// Reads photos, but finds no ffprobe for videos.
private final class DueDecoder: ImageDecoder, @unchecked Sendable {
    func photoMetadata(atPath path: String) throws -> PhotoMetadata {
        try PhotoMetadata(captureDate: 100, width: 10, height: 20, orientation: .up)
    }

    func videoMetadata(atPath path: String, cancellation: ReadCancellation) throws -> VideoMetadata {
        throw ImageDecodingError.toolUnavailable
    }
}

/// Stands for the time between two looks at whether a check is due. Each pause
/// lasts until the test ends it.
private final class DuePauses: @unchecked Sendable {
    private let lock = NSLock()
    private var started: [Duration] = []
    private var ended = 0

    var lengths: [Duration] { lock.withLock { started } }

    func endNext() {
        lock.withLock { ended += 1 }
    }

    func pause(_ length: Duration) async throws {
        let number = lock.withLock {
            started.append(length)
            return started.count
        }
        while lock.withLock({ ended }) < number {
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

/// chidori between opening and quitting it. A class, so that a test that fails
/// before quitting ends the loop as well.
@MainActor
private final class DueSession {
    let environment: AppEnvironment
    let model: AppModel
    let pauses = DuePauses()
    private let schedule: Task<Void, Never>

    init(environment: AppEnvironment, hashingLimit: Int = 50_000) async {
        self.environment = environment
        let model = AppModel(
            openEnvironment: { environment },
            folderPicker: FakeFolderPicker(),
            pollInterval: .milliseconds(5),
            rescanHashingLimit: hashingLimit,
            pauseBeforeDueCheck: { [pauses] in try await pauses.pause($0) },
            pauseBeforeContinuing: { try await Task.sleep(for: .milliseconds(5)) }
        )
        self.model = model
        await model.start()
        schedule = Task { await model.runScheduledRescans() }
    }

    /// Ends the pause, so that chidori looks whether a check is due, and waits until
    /// that one has ended.
    func look() async {
        let count = await startLook()
        await waitUntil { [pauses] in pauses.lengths.count > count }
        // A new folder may be indexed right after a check.
        await waitUntil { [model] in !model.isIndexing }
    }

    /// The same without waiting for the end.
    @discardableResult
    func startLook() async -> Int {
        await waitUntil { [pauses] in !pauses.lengths.isEmpty }
        let count = pauses.lengths.count
        pauses.endNext()
        return count
    }

    /// Starts a check that `hasher` holds. Fails if none starts.
    func lookAndHold(_ hasher: DueHasher) async throws {
        hasher.hold()
        let count = await startLook()
        await waitUntil { [pauses] in hasher.isAsked || pauses.lengths.count > count }
        try #require(hasher.isAsked)
    }

    deinit {
        schedule.cancel()
    }

    func quit() async {
        schedule.cancel()
        await schedule.value
    }
}

@MainActor
private struct DueLibrary {
    let directory: URL
    let clock = DueClock()
    let hasher = DueHasher()
    let fileSystem = FakeFileSystem([:])
    let mountResolver = MutableMountResolver("/Volumes/Test")

    /// Adds the library with one indexed photo, `Library/A/a.jpg`.
    init() async throws {
        directory = try makeTemporaryDirectory()
        let environment = try open()
        try addLibraryRoot(to: environment)
        try await index("A", ["a.jpg"], in: environment)
    }

    func open() throws -> AppEnvironment {
        try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            decoder: DueDecoder(),
            mountResolver: mountResolver,
            hasher: hasher,
            clock: clock
        )
    }

    func launch(hashingLimit: Int = 50_000) async throws -> DueSession {
        await DueSession(environment: try open(), hashingLimit: hashingLimit)
    }

    func setFiles(_ names: [String], in folder: String) {
        fileSystem.setListing(
            names.map { FileEntry(name: $0, kind: .regularFile, fileSize: 100, modifiedAt: 1_000) },
            at: "/Volumes/Test/Library/" + folder
        )
    }

    func index(_ folder: String, _ names: [String], in environment: AppEnvironment) async throws {
        setFiles(names, in: folder)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try environment.chooseIndexSubtrees.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/" + folder)),
        ])
        _ = try await environment.indexer.runNextJob()
    }

    /// Whether a check has read `A` since the last call.
    func wasChecked() -> Bool {
        defer { fileSystem.resetCalls() }
        return fileSystem.listedPaths.contains { $0.hasSuffix("/Library/A") }
    }

    func folder(_ name: String, in environment: AppEnvironment) throws -> Folder {
        try #require(try environment.catalogStore.folders().first { $0.displayName == name })
    }

    func savedTime(_ environment: AppEnvironment) throws -> Int64? {
        let root = try #require(try environment.catalogStore.rootFolder())
        return try environment.catalogStore.lastScheduledRescanAt(volumeID: root.volumeID)
    }

    /// Leaves the library as if a check had finished just now.
    func finishCheck() async throws {
        let environment = try open()
        var rescan = ScheduledRescan()
        try await environment.indexer.rescanScheduledFolders(&rescan)
        _ = hasher.takeNames()
        fileSystem.resetCalls()
    }

    func remove() {
        hasher.release()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckRunsEveryDayAlsoIfIQuitDaily() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()

    // Reopening chidori doesn't start one before the day is over.
    for hours in [Int64(1), 22] {
        library.clock.advance(by: hours * hour)
        let session = try await library.launch()
        await session.look()
        await session.look()
        #expect(!library.wasChecked())
        await session.quit()
    }

    // It came due while chidori was closed.
    library.clock.advance(by: 2 * hour)
    let session = try await library.launch()
    #expect(!library.wasChecked())
    await session.look()
    #expect(library.wasChecked())
    // The first photos come first, and nothing here takes hours to notice.
    let pauses = session.pauses.lengths
    #expect(try #require(pauses.first) >= .seconds(10))
    #expect(pauses.allSatisfy { $0 <= .seconds(5 * 60) })

    // The next one comes due while it is open.
    library.clock.advance(by: 24 * hour - 1)
    await session.look()
    #expect(!library.wasChecked())
    library.clock.advance(by: 1)
    await session.look()
    #expect(library.wasChecked())
    await session.look()
    #expect(!library.wasChecked())
    #expect(!library.fileSystem.listedOnMainThread)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func anotherMountPointStartsNoExtraCheck() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    library.mountResolver.setPath("/Volumes/Test-1")
    library.fileSystem.setListing(
        library.fileSystem.listing(at: "/Volumes/Test/Library/A"),
        at: "/Volumes/Test-1/Library/A"
    )
    library.clock.advance(by: 23 * hour)
    let session = try await library.launch()
    await session.look()
    #expect(!library.wasChecked())
    library.clock.advance(by: hour)
    await session.look()
    #expect(library.wasChecked())
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatIQuitDuringIsDueAgainAtTheNextLaunch() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let first = try await library.launch()
    try await first.lookAndHold(library.hasher)
    // It ends although the NAS doesn't answer.
    await first.quit()
    library.hasher.release()
    #expect(try library.savedTime(first.environment) == nil)
    _ = library.wasChecked()

    let second = try await library.launch()
    await second.look()
    #expect(library.wasChecked())
    #expect(try library.savedTime(second.environment) == startTime)
    await second.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aDueCheckWaitsForTheIndexJob() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    let writer = try #require(session.environment.catalogStore as? any CatalogWriter)
    let root = try #require(try session.environment.catalogStore.rootFolder())
    let new = try writer.upsertFolder(
        volumeID: root.volumeID, parentID: root.id,
        path: try RelativePath("Library/New"), foundBy: .other
    )
    library.setFiles(["new.jpg"], in: "New")
    let gate = AppTestGate()
    defer { gate.open() }
    library.fileSystem.setBeforeListing { if $0.hasSuffix("/New") { gate.blockUntilOpen() } }
    library.fileSystem.resetCalls()
    let indexing = Task { await model.indexFolders([new.id]) }
    await waitUntil { model.isIndexing }

    let looks = await session.startLook()
    await waitUntil { session.pauses.lengths.count > looks || model.isCheckingFolders }
    #expect(!model.isCheckingFolders)
    #expect(!library.wasChecked())
    #expect(library.hasher.takeNames().isEmpty)

    gate.open()
    await indexing.value
    await session.look()
    #expect(library.hasher.takeNames().sorted() == ["a.jpg", "new.jpg"])
    await session.quit()
}

/// Also if I started the first one myself.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func aCheckAtItsHashingLimitGoesOnUntilEveryPhotoHasAFingerprint(startedByMe: Bool) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.index("B", ["b1.jpg", "b2.jpg", "b3.jpg", "b4.jpg"], in: library.open())
    let session = try await library.launch(hashingLimit: 2)
    var counts: [Int] = []
    if startedByMe {
        #expect(await session.model.rescanIndexedFolders())
        counts.append(library.hasher.takeNames().count)
    }
    while counts.count < 4 {
        await session.look()
        counts.append(library.hasher.takeNames().count)
    }
    #expect(counts == [2, 2, 1, 0])
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aDueCheckRunsOnceTheNASIsBack() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    library.mountResolver.setPath(nil)
    let session = try await library.launch()
    library.fileSystem.resetCalls()
    await session.look()
    await session.look()
    #expect(!library.wasChecked())
    // The window says already that the volume is away.
    #expect(session.model.rescanError == nil)
    library.mountResolver.setPath("/Volumes/Test")
    await session.look()
    #expect(library.wasChecked())
    #expect(session.model.rescanError == nil)
    #expect(try library.savedTime(session.environment) == startTime)
    await session.quit()
}

/// Also if I started it myself, or if it went on after the hashing limit. The saved
/// time alone would let it wait for a day.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatLosesTheNASIsTriedAgainSoon() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    library.setFiles(["a.jpg", "a2.jpg"], in: "A")
    library.hasher.setFails(true)
    #expect(await !session.model.rescanIndexedFolders())
    #expect(session.model.rescanError == .volumeDisconnected)
    await session.look()
    #expect(library.hasher.takeNames() == ["a2.jpg", "a2.jpg"])
    #expect(session.model.rescanError == .volumeDisconnected)

    library.hasher.setFails(false)
    await session.look()
    #expect(library.hasher.takeNames() == ["a2.jpg"])
    #expect(session.model.rescanError == nil)
    _ = library.wasChecked()
    await session.look()
    #expect(!library.wasChecked())
    await session.quit()
}

/// Showing the same message every few minutes wouldn't help.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckWithoutFFprobeSaysSoOnceADay() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    library.setFiles(["a.jpg", "a.mov"], in: "A")
    let session = try await library.launch()
    library.fileSystem.resetCalls()
    await session.look()
    #expect(library.wasChecked())
    #expect(session.model.rescanError == .decoderUnavailable)
    await session.look()
    #expect(!library.wasChecked())
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(library.wasChecked())
    #expect(session.model.rescanError == .decoderUnavailable)

    // The message goes once a later check works.
    library.setFiles(["a.jpg"], in: "A")
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(session.model.rescanError == nil)
    await session.quit()
}

/// Everything is read again then. Here the folder that was being checked is out of date.
@MainActor
@Test(.timeLimit(.minutes(5)))
func theWindowShowsWhatACheckThatFailedChanged() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    await model.selectFolder(try library.folder("A", in: session.environment).id)
    #expect(model.folderContents?.folder.indexState == .indexed)
    library.hasher.setFails(true)
    #expect(await !model.rescanIndexedFolders())
    #expect(model.rescanError == .volumeDisconnected)
    #expect(model.folderContents?.folder.indexState == .stale)
    await session.quit()
}

/// The folder is up to date then, also if I opened it.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func theWindowShowsNewVideosWithoutFFprobe(byOpeningTheFolder: Bool) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    let folderID = try library.folder("A", in: session.environment).id
    if !byOpeningTheFolder { await model.selectFolder(folderID) }
    library.setFiles(["a.jpg", "a.mov"], in: "A")
    if byOpeningTheFolder {
        await model.selectFolder(folderID)
    } else {
        #expect(await model.rescanIndexedFolders())
    }
    #expect(model.rescanError == .decoderUnavailable)
    #expect(model.folderContents?.folder.indexState == .indexed)
    let items = try session.environment.catalogStore.mediaItems(inFolder: folderID)
    #expect(items.map(\.kind) == [.photo, .unsupported])
    #expect(model.folderContents?.snapshot.itemIDs.count == 2)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func lookingWhetherACheckIsDueNeverBlocksTheWindow() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    var environment = try library.open()
    let probe = BrowserReadProbe(base: environment.catalogStore)
    environment.catalogStore = probe
    let session = await DueSession(environment: environment)
    await session.look()
    #expect(probe.dueReadsOnMainThread == [false, false])
    #expect(probe.dueReadPriorities == [.utility, .utility])
    #expect(probe.newPhotoReads == 1)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func theMessageAboutAnOutageStaysUntilIDismissItAndIsNotRepeated() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    library.hasher.setFails(true)
    await session.look()
    #expect(model.rescanError == .volumeDisconnected)

    // It stays when the window refreshes. Checks that fail in the same way don't
    // touch it, because VoiceOver reads it again whenever it is set.
    let changes = OpenCounter()
    withObservationTracking {
        _ = model.rescanError
    } onChange: {
        changes.increment()
    }
    await model.refreshLibrary()
    for _ in 1...3 {
        _ = library.hasher.takeNames()
        await session.look()
        #expect(!library.hasher.takeNames().isEmpty)
    }
    #expect(model.rescanError == .volumeDisconnected)
    #expect(changes.value == 0)
    // Nor do those that notice the same outage in another way.
    library.mountResolver.setPath(nil)
    await session.look()
    #expect(model.rescanError == .volumeDisconnected)
    library.mountResolver.setPath("/Volumes/Test")
    await model.refreshLibrary()

    model.dismissRescanError()
    #expect(model.rescanError == nil)
    await session.look()
    await session.look()
    #expect(model.rescanError == nil)

    // I asked for this one, so it answers.
    #expect(await !model.rescanIndexedFolders())
    #expect(model.rescanError == .volumeDisconnected)
    model.dismissRescanError()

    // The next outage is a new one.
    library.hasher.setFails(false)
    await session.look()
    #expect(model.rescanError == nil)
    library.setFiles(["a.jpg", "a2.jpg"], in: "A")
    library.hasher.setFails(true)
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(model.rescanError == .volumeDisconnected)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aFinishedIndexJobRemovesTheMessageOfACheckThatLostTheNAS() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    library.hasher.setFails(true)
    await session.look()
    #expect(model.rescanError == .volumeDisconnected)
    let a = try library.folder("A", in: session.environment)
    let writer = try #require(session.environment.catalogStore as? any CatalogWriter)
    let other = try writer.upsertFolder(
        volumeID: a.volumeID, parentID: a.parentID,
        path: try RelativePath("Library/Other"), foundBy: .other
    )
    library.setFiles(["other.jpg"], in: "Other")
    await model.indexFolders([other.id])
    #expect(try library.folder("Other", in: session.environment).indexState == .indexed)
    #expect(model.rescanError == nil)
    await session.quit()
}

/// Otherwise every failed check would leave a paused job and its message behind.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatLosesTheNASStartsNoIndexJobAfterIDismissedTheMessage() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    library.hasher.setFails(true)
    await session.look()
    model.dismissRescanError()
    // A chosen folder has a new one inside it.
    let writer = try #require(session.environment.catalogStore as? any CatalogWriter)
    let a = try library.folder("A", in: session.environment)
    _ = try writer.upsertFolder(
        volumeID: a.volumeID, parentID: a.id,
        path: try RelativePath("Library/A/Sub"), foundBy: .other
    )
    library.fileSystem.setListing([
        FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        FileEntry(name: "Sub", kind: .directory),
    ], at: "/Volumes/Test/Library/A")
    await session.look()
    #expect(model.rescanError == nil)
    #expect(try session.environment.catalogStore.activeIndexJob() == nil)
    #expect(try library.folder("Sub", in: session.environment).indexState == .notIndexed)

    library.hasher.setFails(false)
    await session.look()
    await waitUntil { (try? library.folder("Sub", in: session.environment).indexState) == .indexed }
    #expect(try library.folder("Sub", in: session.environment).indexState == .indexed)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func chidoriLooks30SecondsAfterTheLaunchAndThenEvery5Minutes() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    await session.look()
    #expect(library.wasChecked())
    await session.look()
    #expect(!library.wasChecked())
    #expect(session.pauses.lengths == [.seconds(30), .seconds(5 * 60), .seconds(5 * 60)])
    await session.quit()
}

/// For example because it has to be upgraded first.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCatalogThatOpensLateIsCheckedWithTheNextLook() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let environment = try library.open()
    library.fileSystem.resetCalls()
    let pauses = DuePauses()
    let model = AppModel(
        openEnvironment: { environment }, folderPicker: FakeFolderPicker(),
        pauseBeforeDueCheck: { try await pauses.pause($0) })
    let schedule = Task { await model.runScheduledRescans() }
    defer { schedule.cancel() }
    pauses.endNext()
    await waitUntil { pauses.lengths.count == 2 }
    #expect(pauses.lengths == [.seconds(30), .seconds(5 * 60)])

    await model.start()
    #expect(!library.wasChecked())
    pauses.endNext()
    await waitUntil { pauses.lengths.count == 3 }
    #expect(library.wasChecked())
    schedule.cancel()
    await schedule.value
}

/// It doesn't wait for that either, but starts with a later look.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func noDueCheckStartsWhileIOpenAFolderOrChooseSome(isChoosing: Bool) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    let folderID = try library.folder("A", in: session.environment).id
    let gate = AppTestGate()
    defer { gate.open() }
    let work: Task<Void, Never>
    if isChoosing {
        // While chidori looks for the root folder, before the picker opens.
        library.mountResolver.setBeforeLookup { gate.blockUntilOpen() }
        work = Task { await model.chooseFoldersToIndex() }
        await waitUntil { model.isChoosingIndexFolders }
    } else {
        library.fileSystem.setBeforeListing { if $0.hasSuffix("/A") { gate.blockUntilOpen() } }
        work = Task { await model.selectFolder(folderID) }
        await waitUntil { model.isRescanning }
    }

    let looks = await session.startLook()
    await waitUntil { session.pauses.lengths.count > looks || model.isCheckingFolders }
    #expect(!model.isCheckingFolders)

    library.mountResolver.setBeforeLookup(nil)
    gate.open()
    await work.value
    #expect(try library.savedTime(session.environment) == nil)
    await session.look()
    #expect(try library.savedTime(session.environment) == startTime)
    await session.quit()
}

/// macOS may not have reported either.
@MainActor
@Test(.timeLimit(.minutes(5)))
func theWindowLearnsFromADueCheckThatTheVolumeIsGoneOrBack() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    var environment = try library.open()
    environment.volumeMonitor = nil
    let session = await DueSession(environment: environment)
    let model = session.model
    library.mountResolver.setPath(nil)
    #expect(model.currentSnapshot?.volumeStatus?.availability == .available)
    await session.look()
    #expect(model.currentSnapshot?.volumeStatus?.availability == .unavailable)
    #expect(model.rescanError == .volumeUnavailable)

    library.mountResolver.setPath("/Volumes/Test")
    await session.look()
    #expect(model.currentSnapshot?.volumeStatus?.availability == .available)
    #expect(model.rescanError == nil)
    #expect(try library.savedTime(session.environment) == startTime)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aDueCheckThatIStopIndexesNoNewFolder() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    library.fileSystem.setListing([
        FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
        FileEntry(name: "Sub", kind: .directory),
    ], at: "/Volumes/Test/Library/A")
    try await session.lookAndHold(library.hasher)
    #expect(model.isScheduledRescanning)
    await model.changeChecks?.stop()
    library.hasher.release()
    await session.look()
    #expect(!model.isCheckingFolders)
    #expect(try library.folder("Sub", in: session.environment).indexState == .notIndexed)
    #expect(try session.environment.catalogStore.activeIndexJob() == nil)
    await session.quit()
}

/// Reading a large folder list can take longer than the first pause.
@MainActor
@Test(.timeLimit(.minutes(5)))
func noDueCheckStartsBeforeTheWindowShowsTheLibrary() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    var environment = try library.open()
    let probe = BrowserReadProbe(base: environment.catalogStore)
    environment.getLibraryFolders = GetLibraryFolders(store: probe)
    let gate = ReadGate()
    defer { gate.release() }
    probe.afterNextFolderListRead { gate.pass() }
    let opened = environment
    let pauses = DuePauses()
    let model = AppModel(
        openEnvironment: { opened }, folderPicker: FakeFolderPicker(),
        pauseBeforeDueCheck: { try await pauses.pause($0) })
    let launch = Task { await model.start() }
    await waitUntil { gate.didEnter }
    let schedule = Task { await model.runScheduledRescans() }
    defer { schedule.cancel() }
    pauses.endNext()
    await waitUntil { pauses.lengths.count == 2 || model.isCheckingFolders }
    #expect(!model.isCheckingFolders)
    #expect(try library.savedTime(opened) == nil)

    gate.release()
    await launch.value
    pauses.endNext()
    await waitUntil { pauses.lengths.count == 3 }
    #expect(try library.savedTime(opened) == startTime)
    schedule.cancel()
    await schedule.value
}

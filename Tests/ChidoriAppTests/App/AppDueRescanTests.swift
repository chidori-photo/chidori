// Covers when checks start by themselves in features/app/scheduled-rescans.feature.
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
    private var unreadable: Set<String> = []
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

    /// Files that can't be read although the NAS is there.
    func setUnreadable(_ names: Set<String>) {
        lock.withLock { unreadable = names }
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
        let (gate, fails, isUnreadable) = lock.withLock {
            names.append(name)
            return (self.gate, self.fails, unreadable.contains(name))
        }
        gate?.blockUntilOpen()
        guard !fails else {
            throw ContentHashingError.unavailable
        }
        guard !isUnreadable else {
            throw ContentHashingError.permissionDenied
        }
        return try ContentFingerprint(fileSize: 100, sha256: String(repeating: "a", count: 64))
    }
}

/// Reads videos only while ffprobe is there, so that a check can fail although
/// the NAS is fine.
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

    /// The folders that were listed since the last call, such as "New".
    func takeListedFolders() -> [String] {
        defer { fileSystem.resetCalls() }
        return fileSystem.listedPaths.map { String($0.split(separator: "/").last ?? "") }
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
@Test(.timeLimit(.minutes(5)), arguments: [nil, startTime - 30 * hour])
func aNewOrRestoredCatalogIsCheckedSoonButOnlyOnce(savedTime: Int64?) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    if let savedTime {
        let writer = try #require(session.environment.catalogStore as? any CatalogWriter)
        let root = try #require(try session.environment.catalogStore.rootFolder())
        try writer.recordScheduledRescan(volumeID: root.volumeID, at: savedTime)
    }
    library.fileSystem.resetCalls()
    await session.look()
    #expect(library.wasChecked())
    #expect(try library.savedTime(session.environment) == startTime)
    await session.look()
    #expect(!library.wasChecked())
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
    let quitting = Task { await first.quit() }
    await waitUntil { first.model.folderCheckTask?.isCancelled ?? true }
    library.hasher.release()
    await quitting.value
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
        path: try RelativePath("Library/New"), indexState: .notIndexed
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

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckAtItsHashingLimitGoesOnUntilEveryPhotoHasAFingerprint() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.index("B", ["b1.jpg", "b2.jpg", "b3.jpg", "b4.jpg"], in: library.open())
    let session = try await library.launch(hashingLimit: 2)
    var counts: [Int] = []
    for _ in 1...4 {
        await session.look()
        counts.append(library.hasher.takeNames().count)
    }
    #expect(counts == [2, 2, 1, 0])
    _ = library.wasChecked()
    await session.look()
    #expect(!library.wasChecked())
    await session.quit()
}

/// They come first in every pass, and would use up its limit.
@MainActor
@Test(.timeLimit(.minutes(5)))
func labeledPhotosThatCannotBeReadAreTriedOncePerCheck() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch(hashingLimit: 2)
    try await library.index("B", ["u1.jpg", "u2.jpg"], in: session.environment)
    let store = session.environment.catalogStore
    let labeled = try store.mediaItems(inFolder: library.folder("B", in: session.environment).id)
    _ = try #require(store as? any CatalogWriter).setMediaItemColorLabels(labeled, label: .red)
    library.hasher.setUnreadable(["u1.jpg", "u2.jpg"])
    library.setFiles(["a.jpg", "new.jpg"], in: "A")

    await session.look()
    #expect(library.hasher.takeNames() == ["u1.jpg", "u2.jpg"])
    await session.look()
    #expect(library.hasher.takeNames() == ["a.jpg", "new.jpg"])
    await session.look()
    #expect(library.hasher.takeNames().isEmpty)

    // The next day's check tries them again.
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(library.hasher.takeNames() == ["u1.jpg", "u2.jpg"])
    await session.look()
    #expect(library.hasher.takeNames().isEmpty)
    // Stop Checking ends a check too, so the one after it starts afresh. The new file
    // is left over when this one reaches its limit.
    library.setFiles(["a.jpg", "new.jpg", "newer.jpg"], in: "A")
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(library.hasher.takeNames() == ["u1.jpg", "u2.jpg"])
    session.model.lastRescanEnd = .givenUp(at: library.clock.nowMilliseconds())
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(library.hasher.takeNames() == ["u1.jpg", "u2.jpg"])
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func newlyIndexedPhotosGetFingerprintsSoon(reopening: Bool) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    var session = try await library.launch()
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"], in: session.environment)
    if reopening {
        await session.quit()
        session = try await library.launch()
    }
    await session.look()
    #expect(library.hasher.takeNames() == ["new.jpg"])
    _ = library.wasChecked()
    await session.look()
    #expect(!library.wasChecked())
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aClockThatWasSetBackStartsOneCheck() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    // A folder that can't be read keeps new photos, and a last check in the future.
    library.clock.advance(by: 1)
    try await library.index("Broken", ["b.jpg"], in: session.environment)
    library.fileSystem.setFailure(.permissionDenied, at: "/Volumes/Test/Library/Broken")
    _ = library.wasChecked()
    library.clock.advance(by: -1_000 * hour)
    await session.look()
    #expect(library.wasChecked())
    for _ in 1...2 {
        library.clock.advance(by: hour)
        await session.look()
        #expect(!library.wasChecked())
    }
    library.clock.advance(by: 22 * hour)
    await session.look()
    #expect(library.wasChecked())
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

@MainActor
@Test(.timeLimit(.minutes(5)))
func afterStopCheckingTheNextCheckStartsADayLater() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let session = try await library.launch()
    let model = session.model
    try await session.lookAndHold(library.hasher)
    let stopping = Task { await model.stopScheduledRescan() }
    await waitUntil { model.folderCheckTask?.isCancelled ?? true }
    library.hasher.release()
    await stopping.value
    #expect(try library.savedTime(session.environment) == nil)
    await waitUntil { session.pauses.lengths.count == 2 }
    _ = library.wasChecked()

    // Not even for new photos.
    library.clock.advance(by: 24 * hour - 1)
    try await library.index("New", ["new.jpg"], in: session.environment)
    await session.look()
    #expect(!library.wasChecked())
    library.clock.advance(by: 1)
    await session.look()
    #expect(library.wasChecked())
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aStoppedCheckIsDueAgainOnceIReopenChidori() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let first = try await library.launch()
    try await first.lookAndHold(library.hasher)
    let stopping = Task { await first.model.stopScheduledRescan() }
    await waitUntil { first.model.folderCheckTask?.isCancelled ?? true }
    library.hasher.release()
    await stopping.value
    await first.quit()
    _ = library.wasChecked()

    let second = try await library.launch()
    await second.look()
    #expect(library.wasChecked())
    await second.quit()
}

/// Without ffprobe, a check fails at the first new video. Showing the same message
/// every few minutes wouldn't help.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatFailsForAnotherReasonIsTriedAgainADayLater() async throws {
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
    #expect(probe.newPhotoReads == 1)
    await session.quit()
}

/// For example while the disk is full. That says nothing about the last check.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aSavedTimeThatCannotBeReadIsReadAgainLater() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    var environment = try library.open()
    let probe = BrowserReadProbe(base: environment.catalogStore)
    probe.setDueReadsFail(true)
    environment.catalogStore = probe
    let session = await DueSession(environment: environment)
    library.fileSystem.resetCalls()
    await session.look()
    #expect(!library.wasChecked())
    probe.setDueReadsFail(false)
    await session.look()
    #expect(library.wasChecked())
    await session.quit()
}

/// Nor does it count as the daily check, which comes a day after the last one.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aNewFolderLeadsToACheckOfThatFolderOnly() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    let environment = try library.open()
    for number in 1...20 {
        try await library.index("Old \(number)", ["old\(number).jpg"], in: environment)
    }
    try await library.finishCheck()
    let session = try await library.launch()
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"], in: session.environment)
    _ = library.takeListedFolders()

    await session.look()
    #expect(library.takeListedFolders() == ["New"])
    #expect(library.hasher.takeNames() == ["new.jpg"])
    #expect(try library.savedTime(session.environment) == startTime)
    await session.look()
    #expect(library.takeListedFolders().isEmpty)

    library.clock.advance(by: 23 * hour)
    await session.look()
    #expect(library.takeListedFolders().count >= 22)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aLabeledPhotoThatMovedIntoANewFolderIsRecognizedSoon() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    let store = session.environment.catalogStore
    let old = try library.folder("A", in: session.environment)
    let item = try #require(try store.mediaItems(inFolder: old.id).first)
    let writer = try #require(store as? any CatalogWriter)
    _ = try writer.setMediaItemColorLabels([item], label: .green)

    library.clock.advance(by: hour)
    library.setFiles([], in: "A")
    try await library.index("New", ["moved.jpg"], in: session.environment)
    // The NAS goes away before the photo's old place was looked up.
    library.fileSystem.setBeforeLookup { [mountResolver = library.mountResolver] in
        if $0.hasSuffix("/A/a.jpg") { mountResolver.setPath(nil) }
    }
    await session.look()
    let new = try library.folder("New", in: session.environment)
    #expect(try store.mediaItems(inFolder: new.id).map(\.id) != [item.id])

    library.fileSystem.setBeforeLookup { _ in }
    library.mountResolver.setPath("/Volumes/Test")
    _ = library.takeListedFolders()
    await session.look()
    let moved = try #require(try store.mediaItems(inFolder: new.id).first)
    #expect(moved.id == item.id)
    #expect(moved.colorLabel == .green)
    #expect(library.takeListedFolders().isEmpty)
    await session.quit()
}

/// Quitting every day makes no difference.
@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func aNewPhotoThatCannotBeReadIsTriedOnceAndThenOncePerDailyCheck(reopening: Bool) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    var session = try await library.launch()
    library.clock.advance(by: hour)
    library.hasher.setUnreadable(["bad.jpg"])
    try await library.index("New", ["bad.jpg"], in: session.environment)
    _ = library.takeListedFolders()

    var attempts = 0
    var dailyChecks = 0
    for _ in 1...(3 * 12) {
        await session.look()
        attempts += library.hasher.takeNames().filter { $0 == "bad.jpg" }.count
        dailyChecks += library.takeListedFolders().filter { $0 == "A" }.count
        library.clock.advance(by: 2 * hour)
        if reopening {
            await session.quit()
            session = try await library.launch()
        }
    }
    // The third day isn't over yet.
    #expect(dailyChecks == 2)
    #expect(attempts == 1 + dailyChecks)
    await session.quit()
}

/// Also if more photos than the limit can't be read, and come first each time.
@MainActor
@Test(.timeLimit(.minutes(5)))
func manyNewPhotosGetFingerprintsWithoutWaitingForTheNextDay() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch(hashingLimit: 2)
    library.clock.advance(by: hour)
    library.hasher.setUnreadable(["1.jpg", "2.jpg", "3.jpg"])
    let names = (1...7).map { "\($0).jpg" }
    try await library.index("New", names, in: session.environment)
    _ = library.takeListedFolders()

    var hashed: [[String]] = []
    for _ in 1...5 {
        await session.look()
        hashed.append(library.hasher.takeNames())
    }
    #expect(hashed == [["1.jpg", "2.jpg"], ["3.jpg", "4.jpg"], ["5.jpg", "6.jpg"], ["7.jpg"], []])
    #expect(library.takeListedFolders() == ["New", "New", "New", "New"])
    #expect(try library.savedTime(session.environment) == startTime)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aNewFolderThatCannotBeReadAnymoreWaitsForTheDailyCheck() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"], in: session.environment)
    library.fileSystem.setFailure(.permissionDenied, at: "/Volumes/Test/Library/New")
    _ = library.takeListedFolders()
    await session.look()
    #expect(library.takeListedFolders() == ["New"])
    #expect(try library.folder("New", in: session.environment).indexState == .stale)
    await session.look()
    #expect(library.takeListedFolders().isEmpty)

    library.fileSystem.setFailure(nil, at: "/Volumes/Test/Library/New")
    library.clock.advance(by: 23 * hour)
    await session.look()
    #expect(library.hasher.takeNames() == ["new.jpg"])
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckOfNewPhotosThatLosesTheNASGoesOnWithThem() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"], in: session.environment)
    library.hasher.setFails(true)
    await session.look()
    #expect(session.model.rescanError == .volumeDisconnected)
    _ = library.hasher.takeNames()
    _ = library.takeListedFolders()

    library.hasher.setFails(false)
    await session.look()
    #expect(library.takeListedFolders() == ["New"])
    #expect(library.hasher.takeNames() == ["new.jpg"])
    #expect(session.model.rescanError == nil)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func aCheckOfNewPhotosMakesWayAndGoesOn(forIndexJob: Bool) async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    let model = session.model
    library.clock.advance(by: hour)
    try await library.index("New", ["1.jpg", "2.jpg"], in: session.environment)
    await model.refreshLibrary()
    _ = library.takeListedFolders()
    try await session.lookAndHold(library.hasher)

    let old = try library.folder("A", in: session.environment)
    let writer = try #require(session.environment.catalogStore as? any CatalogWriter)
    let other = try writer.upsertFolder(
        volumeID: old.volumeID, parentID: old.parentID,
        path: try RelativePath("Library/Other"), indexState: .notIndexed
    )
    let work = Task {
        if forIndexJob {
            await model.indexFolders([other.id])
        } else {
            await model.selectFolder(old.id)
        }
    }
    await waitUntil { model.scheduledRescanTask?.isCancelled ?? true }
    #expect(model.isCheckingFolders)
    library.hasher.release()
    await work.value
    await waitUntil { !model.isCheckingFolders }
    // The file it was reading is read again, unless it was done in time.
    let hashed = library.hasher.takeNames()
    #expect(Set(hashed) == ["1.jpg", "2.jpg"])
    #expect(Set(library.takeListedFolders()) == ["New", forIndexJob ? "Other" : "A"])
    #expect(try library.savedTime(session.environment) == startTime)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func stopCheckingAlsoEndsACheckOfNewPhotosForADay() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    let model = session.model
    library.clock.advance(by: hour)
    try await library.index("New", ["1.jpg", "2.jpg"], in: session.environment)
    try await session.lookAndHold(library.hasher)
    let stopping = Task { await model.stopScheduledRescan() }
    await waitUntil { model.folderCheckTask?.isCancelled ?? true }
    library.hasher.release()
    await stopping.value
    await waitUntil { session.pauses.lengths.count == 2 }
    _ = library.takeListedFolders()

    library.clock.advance(by: 24 * hour - 1)
    await session.look()
    #expect(library.takeListedFolders().isEmpty)
    library.clock.advance(by: 1)
    await session.look()
    #expect(library.wasChecked())
    await session.quit()
}

/// A paused job reads every file of its folders again, so they are left to it.
@MainActor
@Test(.timeLimit(.minutes(5)))
func newPhotosThatWaitForAPausedJobStartNoCheck() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    try await library.finishCheck()
    let session = try await library.launch()
    library.clock.advance(by: hour)
    try await library.index("New", ["new.jpg"], in: session.environment)
    let writer = try #require(session.environment.catalogStore as? any CatalogWriter)
    _ = try writer.markFolderStale(folderID: library.folder("New", in: session.environment).id)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    _ = try session.environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/New")),
    ])
    _ = try writer.startNextIndexJob()
    _ = try writer.interruptActiveIndexJob()
    #expect(try library.folder("New", in: session.environment).indexState == .stale)
    let model = session.model
    let checks = OpenCounter()
    withObservationTracking {
        _ = model.isCheckingFolders
    } onChange: {
        checks.increment()
    }
    await session.look()
    #expect(checks.value == 0)
    #expect(library.hasher.takeNames().isEmpty)
    #expect(session.model.unfinishedRescan == nil)
    await session.quit()
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func theCatalogIsAskedForNewPhotosOnlyIfThatMatters() async throws {
    let library = try await DueLibrary()
    defer { library.remove() }
    var environment = try library.open()
    let probe = BrowserReadProbe(base: environment.catalogStore)
    environment.catalogStore = probe
    let session = await DueSession(environment: environment, hashingLimit: 1)
    try await library.index("B", ["b.jpg"], in: environment)
    // No saved time, a check that was cut short, and one that is a day old.
    await session.look()
    await session.look()
    library.clock.advance(by: 24 * hour)
    await session.look()
    #expect(probe.newPhotoReads == 0)
    session.model.lastRescanEnd = .givenUp(at: library.clock.nowMilliseconds())
    await session.look()
    #expect(probe.newPhotoReads == 0)
    session.model.lastRescanEnd = .finished
    await session.look()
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
    #expect(await !model.checkFolders(with: ScheduledRescan(hashingLimit: 50_000), isAutomatic: true))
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
        path: try RelativePath("Library/Other"), indexState: .notIndexed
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
        path: try RelativePath("Library/A/Sub"), indexState: .notIndexed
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

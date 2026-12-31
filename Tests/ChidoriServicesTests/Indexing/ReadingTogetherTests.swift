// Covers checks that read several photos at once in features/app/scheduled-rescans.feature and
// features/indexing/making-way.feature.
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriPersistence
@testable import ChidoriServices

/// Holds up the reading of each photo until the test releases that one, by its name.
private final class HeldPhotos: Sendable {
    private struct State {
        var gates: [String: TestGate] = [:]
        var started: [String] = []
        var reading: Set<String> = []
        var mostAtOnce = 0
        var isOpen = false
    }

    private let state = Mutex(State())
    /// The test that made this. The gates are made on NAS callbacks.
    private let test = TestInCharge()

    /// The photos whose reading began, in that order.
    var started: [String] { state.withLock { $0.started } }
    var reading: Set<String> { state.withLock { $0.reading } }
    var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }

    func hold(_ path: String) {
        let gate = state.withLock { state -> TestGate? in
            state.started.append(path)
            state.reading.insert(path)
            state.mostAtOnce = max(state.mostAtOnce, state.reading.count)
            guard !state.isOpen else { return nil }
            let gate = TestGate(test: test)
            state.gates[path] = gate
            return gate
        }
        gate?.wait()
        state.withLock { _ = $0.reading.remove(path) }
    }

    func release(_ paths: some Sequence<String>) {
        state.withLock { state in
            for path in paths { state.gates.removeValue(forKey: path)?.open() }
        }
    }

    /// Releases all, also those that come later.
    func open() {
        release(state.withLock { state in
            state.isOpen = true
            return Array(state.gates.keys)
        })
    }

    func waitForReading(_ count: Int) async throws {
        try await waitUntil { self.reading.count == count }
    }

    func waitForStarted(_ count: Int) async throws {
        try await waitUntil { self.started.count >= count }
    }
}

private let folder = "Library/Many"

/// What a check has many of to read. All are in `folder`.
private enum ManyPhotos: CaseIterable {
    case labeled, left, new, newAfterTheLimit, twinsInAFolder, twinsLeftByACheck, twinsOfAMissingPhoto

    static let count = 20

    /// A library with these photos, and what is known from the check before, if there was one.
    func makeLibrary(reader: NASReader) async throws -> (library: MoveLibrary, previous: ScheduledRescan?) {
        let library = try MoveLibrary(reader: reader)
        let nas = library.nas
        nas.addFolders(folder)
        let paths = (0..<Self.count).map { "\(folder)/\($0 + 10).jpg" }
        /// Different ones have different sizes and times, so they are no twins.
        func addPhotos() {
            for (number, path) in paths.enumerated() {
                nas.addFile(path, size: 1_000 + Int64(number), modified: 10_000 * Int64(number + 1))
            }
        }
        func addTwins() async throws {
            for (path, content) in zip(paths, "0123456789abcde01234") { nas.addTwin(path, content) }
            try await library.indexEverything()
            try await library.rescanAll()
        }
        switch self {
        case .labeled:
            addPhotos()
            try await library.indexEverything()
            for path in paths { try library.label(path) }
        case .left:
            addPhotos()
            try await library.indexEverything()
        case .new, .newAfterTheLimit:
            try await library.indexEverything()
            addPhotos()
        case .twinsInAFolder:
            try await addTwins()
            for path in paths { try library.label(path) }
        case .twinsLeftByACheck:
            try await addTwins()
            for path in paths { try library.label(path) }
            var check = ScheduledRescan(hashingLimit: 0)
            try await library.indexer.rescanScheduledFolders(&check)
            return (library, check)
        case .twinsOfAMissingPhoto:
            nas.addTwin("Library/Other/gone.jpg", "f")
            try await addTwins()
            try library.label("Library/Other/gone.jpg")
            nas.remove("Library/Other/gone.jpg")
        }
        return (library, nil)
    }

    /// The check that reads them.
    func check(after previous: ScheduledRescan?) -> ScheduledRescan {
        switch self {
        case .labeled, .left, .twinsLeftByACheck: ScheduledRescan(readingWhatIsLeftAfter: previous)
        case .new, .twinsInAFolder, .twinsOfAMissingPhoto: ScheduledRescan()
        case .newAfterTheLimit: ScheduledRescan(hashingLimit: 0)
        }
    }
}

@Test(.timeLimit(.minutes(1)), arguments: ManyPhotos.allCases)
private func aCheckReadsEightPhotosAtOnce(_ photos: ManyPhotos) async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let reader = NASReader()
    let (library, previous) = try await photos.makeLibrary(reader: reader)
    if photos == .newAfterTheLimit {
        // Then only their details are read.
        library.nas.setBeforeMetadata { held.hold($0) }
    } else {
        library.nas.setBeforeHash { if $0.hasPrefix(folder) { held.hold($0) } }
    }
    let check = Task {
        var rescan = photos.check(after: previous)
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    try await held.waitForReading(8)
    #expect(reader.runningCount == 8 && reader.waitingCount == 0)

    let one = try #require(held.reading.max())
    held.release([one])
    try await held.waitForStarted(9)
    try await held.waitForReading(8)
    held.open()
    try await check.value
    #expect(held.mostAtOnce == 8)
    #expect(held.started.count == ManyPhotos.count)
    #expect(Set(held.started).count == ManyPhotos.count, "each only once")
}

// MARK: - The same as one after the other

/// `count` indexed and labeled photos without a fingerprint, and their paths and IDs in the order
/// in which a check reads them.
private func makeLabeled(
    _ count: Int = ManyPhotos.count, reader: NASReader
) async throws -> (library: MoveLibrary, paths: [String], ids: [Int64]) {
    let library = try MoveLibrary(reader: reader)
    library.nas.addFolders(folder)
    for number in 0..<count {
        library.nas.addFile(
            "\(folder)/\(number + 1_000).jpg", size: 1_000 + Int64(number), modified: 10_000 * Int64(number + 1)
        )
    }
    try await library.indexEverything()
    let folderID = try library.folder(folder).id
    let catalog = library.catalog.database
    for item in try catalog.mediaItems(inFolder: folderID) {
        _ = try catalog.setMediaItemColorLabel(itemID: item.id, label: .red)
    }
    // Only the labeled ones are left to read.
    let known = try library.item("Library/Other/known.jpg")
    _ = try catalog.saveFingerprint(fingerprint("a", size: known.fileSize), of: known)
    let items = try catalog.mediaItems(ids: catalog.annotatedItemIDsWithoutFingerprint(inFolders: [folderID]))
    #expect(items.count == count)
    return (library, items.map(\.path.displayPath), items.map(\.id))
}

@Test(.timeLimit(.minutes(1)))
func fingerprintsAreSavedInTheirOrderWhicheverIsReadFirst() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let (library, paths, ids) = try await makeLabeled(reader: NASReader())
    library.nas.setBeforeHash { held.hold($0) }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    try await held.waitForReading(8)
    #expect(held.reading == Set(paths.prefix(8)))
    held.release(paths[1..<8])
    // The next ones start, but the first one is still missing.
    try await held.waitForStarted(15)
    #expect(library.catalog.writer.itemsWithSavedFingerprint.isEmpty)
    held.open()
    try await check.value
    #expect(library.catalog.writer.itemsWithSavedFingerprint == ids)
}

@Test(.timeLimit(.minutes(1)), arguments: [0, 1, 7, 8, 9, 15, 20, 21])
func aCheckThatReadsSeveralPhotosAtOnceKeepsItsLimit(limit: Int) async throws {
    let held = HeldPhotos()
    held.open()
    let (library, paths, ids) = try await makeLabeled(reader: NASReader())
    library.nas.setBeforeHash { held.hold($0) }
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil, hashingLimit: limit)
    try await library.indexer.rescanScheduledFolders(&rescan)
    let count = min(limit, paths.count)
    #expect(Set(held.started) == Set(paths.prefix(count)))
    #expect(held.started.count == count)
    #expect(rescan.hashAttempts == count)
    #expect(rescan.hasReachedLimit == (limit < paths.count))
    #expect(library.catalog.writer.itemsWithSavedFingerprint == Array(ids.prefix(count)))
}

/// A twin that turns out to be another photo is read once more. So near the limit, the next one
/// may only start once that is known.
@Test(.timeLimit(.minutes(1)), arguments: 1...12, [false, true])
func swappedTwinsAtTheLimitAreReadAsIfOneAfterTheOther(limit: Int, areLeft: Bool) async throws {
    func run(_ reader: NASReader) async throws -> (reads: [String], attempts: [Int], items: [MediaItem]) {
        let library = try MoveLibrary(reader: reader)
        library.nas.addFolders(folder)
        let paths = "0123456789".map { "\(folder)/\($0).jpg" }
        for (path, content) in zip(paths, "0123456789") { library.nas.addTwin(path, content) }
        try await library.indexEverything()
        try await library.rescanAll()
        for path in paths { try library.label(path) }
        // Every photo is in the place of the next one.
        for (path, content) in zip(paths, "9012345678") { library.nas.addTwin(path, content) }
        let held = HeldPhotos()
        held.open()
        library.nas.setBeforeHash { held.hold($0) }
        var check = ScheduledRescan(hashingLimit: areLeft ? 0 : limit)
        try await library.indexer.rescanScheduledFolders(&check)
        var left = ScheduledRescan(readingWhatIsLeftAfter: check, hashingLimit: limit)
        try await library.indexer.rescanScheduledFolders(&left)
        let items = try library.allItems().sorted { $0.id < $1.id }
        return (held.started.sorted(), [check.hashAttempts, left.hashAttempts], items)
    }
    let one = try await run(NASReader(maxReads: 1))
    let eight = try await run(NASReader())
    #expect(eight.attempts == one.attempts)
    #expect(eight.reads == one.reads)
    #expect(eight.items == one.items)
}

// MARK: - Ending early

@Test(.timeLimit(.minutes(1)))
func stoppingACheckEndsAllOfItsReadsAtOnce() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let reader = NASReader()
    let (library, paths, ids) = try await makeLabeled(reader: reader)
    library.nas.setBeforeHash { path in
        held.hold(path)
        if path == paths[1] { throw ContentHashingError.permissionDenied }
    }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil, hashingLimit: ManyPhotos.count)
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await held.waitForReading(8)
    // The fourth one ends before the third one.
    held.release([paths[0], paths[1], paths[3]])
    // Three others start only once all of these were looked at.
    try await held.waitForStarted(11)
    check.cancel()
    // Without releasing any other.
    var rescan = await check.value
    #expect(reader.runningCount == 0 && reader.waitingCount == 0)
    #expect(library.catalog.writer.itemsWithSavedFingerprint == [ids[0]])
    // Those that were cut off count, too.
    #expect(rescan.hashAttempts == 11)
    #expect(try library.allItems().filter { $0.isMissing || rescan.hasFailed($0) }.map(\.id) == [ids[1]])

    held.open()
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(rescan.hashAttempts == ManyPhotos.count && rescan.hasReachedLimit)
    #expect(library.catalog.writer.itemsWithSavedFingerprint == [ids[0]] + ids[2..<11])
    #expect(held.started.count { $0 == paths[1] } == 1)
}

private enum Outage: CaseIterable {
    /// macOS says so.
    case isUnavailable
    /// Each read fails in a way that could be the fault of its file.
    case failsEverything
    /// All reads pass the time limit.
    case answersNothing
}

@Test(.timeLimit(.minutes(1)), arguments: Outage.allCases)
private func anOutageDuringEightReadsBlamesNoPhoto(_ outage: Outage) async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let timeLimit = ManualTimeLimit()
    let (library, paths, ids) = try await makeLabeled(
        reader: NASReader(maxReads: 16, maxThreads: 64) { timeLimit.schedule($0) }
    )
    let nas = library.nas
    let isOver = Mutex(false)
    nas.setBeforeHash { path in
        held.hold(path)
        guard path != paths[0], !isOver.withLock({ $0 }) else { return }
        switch outage {
        case .isUnavailable: throw ContentHashingError.unavailable
        case .failsEverything: throw ContentHashingError.ioFailure(5)
        case .answersNothing: break
        }
    }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        let error = await #expect(throws: IndexingError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        guard case .volumeDisconnected? = error else {
            Issue.record("\(String(describing: error))")
            return rescan
        }
        return rescan
    }
    try await held.waitForReading(8)
    held.release([paths[0]])
    try await waitUntil { library.catalog.writer.itemsWithSavedFingerprint.count == 1 }
    try await held.waitForReading(8)
    nas.setConnected(false)
    switch outage {
    case .isUnavailable, .failsEverything: held.release(paths[1..<9])
    case .answersNothing: timeLimit.pass()
    }
    let rescan = await check.value
    #expect(library.catalog.writer.itemsWithSavedFingerprint == [ids[0]])
    #expect(try library.allItems().allSatisfy { !$0.isMissing && !rescan.hasFailed($0) })
    #expect(try library.folder(folder).indexState == .indexed)

    isOver.withLock { $0 = true }
    held.open()
    nas.setConnected(true)
    var next = ScheduledRescan(readingWhatIsLeftAfter: rescan)
    try await library.indexer.rescanScheduledFolders(&next)
    #expect(try library.allItems().allSatisfy { $0.contentFingerprint != nil })
}

/// The photos before the one that failed are still saved, but no others are read for nothing.
@Test(.timeLimit(.minutes(1)))
func noReadStartsAfterAnOutageWasNoticed() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let (library, paths, ids) = try await makeLabeled(reader: NASReader())
    library.nas.setBeforeHash { path in
        held.hold(path)
        if path == paths[7] { throw ContentHashingError.unavailable }
    }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        await #expect(throws: IndexingError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
    }
    try await held.waitForReading(8)
    held.release([paths[7]])
    try await waitUntil { !held.reading.contains(paths[7]) }
    for number in 0..<6 {
        held.release([paths[number]])
        try await waitUntil { library.catalog.writer.itemsWithSavedFingerprint.count == number + 1 }
    }
    held.release([paths[6]])
    await check.value
    // Without the failure, each of the first seven that ended would have let another one start. One
    // or two still may, if the failure arrives late.
    #expect(held.started.count < 12)
    #expect(library.catalog.writer.itemsWithSavedFingerprint == Array(ids.prefix(7)))
}

/// While the first lookup hangs, the others fail one after the other. If each let another one start,
/// that one would hang too, and leave one more thread behind.
@Test(.timeLimit(.minutes(1)))
func noLookupStartsWhileTheNASMayBeGone() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let reader = NASReader()
    let (library, previous) = try await ManyPhotos.twinsLeftByACheck.makeLibrary(reader: reader)
    let nas = library.nas
    let ids = try #require(previous?.twins?.toRead).sorted()
    let items = try library.allItems()
    let paths = try ids.map { id in try #require(items.first { $0.id == id }).path.displayPath }
    for path in paths { nas.failLookup(of: path, .ioFailure(5)) }
    nas.setBeforeLookup { held.hold($0) }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: previous)
        let error = await #expect(throws: IndexingError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        if case .volumeDisconnected? = error {} else { Issue.record("\(String(describing: error))") }
        return rescan
    }
    try await held.waitForReading(8)
    nas.setConnected(false)
    for path in paths[1..<8] {
        held.release([path])
        try await waitUntil { !held.reading.contains(path) }
    }
    held.release([paths[0]])
    let rescan = await check.value
    // Otherwise each of the seven would have let another one start. One or two still may, if the
    // first failure arrives late.
    #expect(held.started.count < 12)
    #expect(rescan.twins?.toRead == Set(ids))
}

/// Without an outage, the check goes on as soon as another file could be read.
@Test(.timeLimit(.minutes(1)))
func aLookupThatFailsAloneHoldsUpNoOtherForLong() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let (library, previous) = try await ManyPhotos.twinsLeftByACheck.makeLibrary(reader: NASReader())
    let nas = library.nas
    let ids = try #require(previous?.twins?.toRead).sorted()
    let items = try library.allItems()
    let paths = try ids.map { id in try #require(items.first { $0.id == id }).path.displayPath }
    nas.failLookup(of: paths[1], .ioFailure(5))
    nas.setBeforeLookup { held.hold($0) }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: previous)
        try await library.indexer.rescanScheduledFolders(&rescan)
        return rescan
    }
    try await held.waitForReading(8)
    held.release(paths[0...1])
    // The six others are still being looked up.
    try await held.waitForStarted(10)
    try await held.waitForReading(8)
    held.open()
    #expect(try await check.value.twins?.toRead.isEmpty == true)
    #expect(held.started.count == ManyPhotos.count)
}

/// Each read counts when it starts. Those that weren't used yet are lost if the check is stopped.
@Test(.timeLimit(.minutes(1)))
func readsRunOnlyAFewAheadOfOneThatTakesLong() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let reader = NASReader()
    let (library, paths, ids) = try await makeLabeled(150, reader: reader)
    let started = Mutex(0)
    library.nas.setBeforeHash { path in
        started.withLock { $0 += 1 }
        if path == paths[0] { held.hold(path) }
    }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        return rescan
    }
    try await waitUntil { started.withLock { $0 } >= 64 && reader.runningCount == 1 }
    check.cancel()
    var rescan = await check.value
    #expect(rescan.hashAttempts == 64)
    #expect(library.catalog.writer.itemsWithSavedFingerprint.isEmpty)

    held.open()
    try await library.indexer.rescanScheduledFolders(&rescan)
    #expect(library.catalog.writer.itemsWithSavedFingerprint == ids)
}

/// In a folder where little is new, the photos that need no read are no reason to wait.
@Test(.timeLimit(.minutes(1)))
func photosThatNeedNoReadDoNotCountAsReadsAhead() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let library = try MoveLibrary(reader: NASReader())
    library.nas.addFolders(folder)
    for number in 0..<200 {
        library.nas.addFile("\(folder)/\(number + 1_000).jpg", size: 1_000, modified: 10_000 * Int64(number + 1))
    }
    try await library.indexEverything()
    try await library.rescanAll()
    // Before the first one, and then before every 20th.
    for number in 0..<10 {
        library.nas.addFile("\(folder)/\(number * 20 + 999)a.jpg", size: 2_000 + Int64(number), modified: 5_000)
    }
    library.nas.setBeforeMetadata { held.hold($0) }
    let check = Task {
        var rescan = ScheduledRescan()
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    try await held.waitForReading(8)
    held.open()
    try await check.value
    #expect(held.started.count == 10)
}

/// Any other file may be gone, for example because its folder was moved. Three of those look like
/// an outage.
@Test func aTwinThatWasJustReadShowsThatTheNASAnswers() async throws {
    let (library, previous) = try await ManyPhotos.twinsLeftByACheck.makeLibrary(reader: NASReader())
    let ids = try #require(previous?.twins?.toRead).sorted()
    let items = try library.allItems()
    let paths = try ids.map { id in try #require(items.first { $0.id == id }).path.displayPath }
    library.nas.failLookup(of: paths[8], .ioFailure(5))
    let connection = FakeVolumeConnection(mountResolver: FakeMountResolver(path: testMountPath))
    connection.setResult(.gone)
    connection.setResult(.succeeded, atPath: absolute(paths[7]))
    let indexer = makeIndexer(
        catalog: library.catalog, fileSystem: library.nas, decoder: library.nas.decoder, connection: connection,
        contentHasher: library.nas, clock: library.clock, reader: NASReader()
    )
    var rescan = ScheduledRescan(readingWhatIsLeftAfter: previous)
    try await indexer.rescanScheduledFolders(&rescan)
    #expect(connection.readPaths.first == absolute(paths[7]))
    #expect(rescan.twins?.toRead.isEmpty == true)
}

/// A twin counts as read for this day once its turn is over.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func anOutageLeavesTheTwinsToTheNextCheck(failsAtTheLookup: Bool) async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let reader = NASReader()
    let (library, previous) = try await ManyPhotos.twinsLeftByACheck.makeLibrary(reader: reader)
    let nas = library.nas
    let ids = try #require(previous?.twins?.toRead).sorted()
    let failing = try #require(library.allItems().first { $0.id == ids[8] }).path.displayPath
    if failsAtTheLookup {
        nas.failLookup(of: failing, .ioFailure(5))
        nas.setBeforeLookup { if $0 == failing { held.hold($0) } }
    } else {
        nas.setBeforeHash { path in
            guard path == failing else { return }
            held.hold(path)
            throw ContentHashingError.ioFailure(5)
        }
    }
    let read = Mutex(0)
    nas.setAfterReading { _ in read.withLock { $0 += 1 } }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: previous)
        let error = await #expect(throws: IndexingError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        if case .volumeDisconnected? = error {} else { Issue.record("\(String(describing: error))") }
        return rescan
    }
    // All others are read, but only eight had their turn.
    try await waitUntil { read.withLock { $0 } == ids.count - 1 && reader.runningCount == 1 }
    nas.setConnected(false)
    held.open()
    let rescan = await check.value
    #expect(rescan.twins?.toRead == Set(ids[8...]))
}

/// Results that wait for an earlier one change nothing in the catalog, so writing wouldn't stop it.
/// It ends as one that was replaced, also if the NAS is gone by then.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aCheckThatWasReplacedStartsNoOtherRead(isDuringAnOutage: Bool) async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let (library, paths, _) = try await makeLabeled(reader: NASReader())
    library.nas.setBeforeHash { path in
        held.hold(path)
        if isDuringAnOutage { throw ContentHashingError.ioFailure(5) }
    }
    let hasEnded = Mutex(false)
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        await #expect(throws: CancellationError.self) {
            try await library.indexer.rescanScheduledFolders(&rescan)
        }
        hasEnded.withLock { $0 = true }
    }
    try await held.waitForReading(8)
    // It doesn't hash, so it isn't held up.
    _ = try await library.indexer.rescanFolder(library.folder(folder).id, policy: .folderOpen)
    if isDuringAnOutage { library.nas.setConnected(false) }
    held.release([paths[1]])
    try await waitUntil { hasEnded.withLock { $0 } || held.started.count > 8 }
    #expect(held.started.count == 8)
    held.open()
    await check.value
}

/// Those in progress are saved, and nothing else starts.
@Test(.timeLimit(.minutes(1)))
func readingEightPhotosAtOnceEndsWhenTheDailyCheckIsDue() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let (library, _, ids) = try await makeLabeled(reader: NASReader())
    library.nas.setBeforeHash { held.hold($0) }
    let end = library.clock.nowMilliseconds() + 1_000
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil, until: end)
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    try await held.waitForReading(8)
    library.clock.advance(by: 1_000)
    held.open()
    try await check.value
    #expect(held.started.count == 8)
    #expect(library.catalog.writer.itemsWithSavedFingerprint == Array(ids.prefix(8)))
}

@Test(.timeLimit(.minutes(1)))
func readingEightTwinsAtOnceEndsWhenTheDailyCheckIsDue() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let (library, previous) = try await ManyPhotos.twinsLeftByACheck.makeLibrary(reader: NASReader())
    library.nas.setBeforeHash { held.hold($0) }
    let end = library.clock.nowMilliseconds() + 1_000
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: previous, until: end)
        try await library.indexer.rescanScheduledFolders(&rescan)
        return rescan
    }
    try await held.waitForReading(8)
    library.clock.advance(by: 1_000)
    held.open()
    let rescan = try await check.value
    #expect(held.started.count == 8)
    #expect(rescan.twins?.toRead.count == ManyPhotos.count - 8)
}

// MARK: - Making way

/// While one photo takes long, up to 63 others can be read. Saving them together would hold up
/// everything else that waits for the indexer.
@Test(.timeLimit(.minutes(1)))
func manyPhotosThatWaitedForAnotherAreNotSavedInOneGo() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let test = TestInCharge()
    let count = 64
    let (library, paths, _) = try await makeLabeled(count, reader: NASReader())
    library.nas.setBeforeHash { if $0 == paths[0] { held.hold($0) } }
    let read = Mutex(0)
    library.nas.setAfterReading { _ in read.withLock { $0 += 1 } }
    let writer = library.catalog.writer
    let savedBefore = Mutex<Int?>(nil)
    let opened = Mutex<Task<Void, Never>?>(nil)
    writer.setAfterFingerprint {
        opened.withLock { opened in
            guard opened == nil else { return }
            let hasStarted = TestGate(test: test)
            opened = Task(priority: .high) {
                hasStarted.open()
                // Any other call to the indexer.
                await library.indexer.readFingerprints(ofItems: [])
                savedBefore.withLock { $0 = writer.itemsWithSavedFingerprint.count }
            }
            // It asks right after this, while the others are being saved.
            hasStarted.wait()
        }
    }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    try await waitUntil { read.withLock { $0 } == count - 1 }
    held.open()
    try await check.value
    await opened.withLock { $0 }?.value
    #expect(writer.itemsWithSavedFingerprint.count == count)
    // Some of the last ones may only arrive after that, which would let it in as well.
    #expect(try #require(savedBefore.withLock { $0 }) < count / 2)
}

/// The reads that wait must not go ahead one right after the other, once they have all made way
/// for long enough. Then thumbnails would share the connection with them all the time.
@Test(.timeLimit(.minutes(1)))
func aCheckReadsOnePhotoAtATimeWhileIWait() async throws {
    let held = HeldPhotos()
    defer { held.open() }
    let longestDelay = ManualTimeLimit()
    let userWaits = UserWaits { longestDelay.schedule($0) }
    let reader = NASReader(maxReads: 16, maxThreads: 64, makesWayFor: userWaits) { _ in }
    let (library, paths, _) = try await makeLabeled(reader: reader)
    library.nas.setBeforeHash { held.hold($0) }
    let check = Task {
        var rescan = ScheduledRescan(readingWhatIsLeftAfter: nil)
        try await library.indexer.rescanScheduledFolders(&rescan)
    }
    try await held.waitForReading(8)
    let wait = userWaits.makeWait()
    wait.set(isWaiting: true)
    // Those in progress just end.
    held.release(paths.prefix(8))
    for number in 9...11 {
        try await waitUntil { longestDelay.waitingCount == 1 }
        #expect(held.started.count == number - 1)
        #expect(reader.waitingCount == 1)
        longestDelay.pass()
        try await held.waitForStarted(number)
        #expect(reader.waitingCount == 0)
        held.release([paths[number - 1]])
    }
    try await waitUntil { longestDelay.waitingCount == 1 }
    wait.set(isWaiting: false)
    try await held.waitForStarted(12)
    held.release([paths[11]])
    try await held.waitForReading(8)
    held.open()
    try await check.value
    #expect(held.started.count == ManyPhotos.count)
}

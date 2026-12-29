// Covers that a check looks at every folder in features/app/scheduled-rescans.feature, and what a
// check that goes on does about twins in features/labeling/labels-and-moves.feature.
// `ChangeChecksTests` has the rules for which check is due.
import GRDB
import Testing
import ChidoriDomain
@testable import ChidoriPersistence
@testable import ChidoriServices

private let hour: Int64 = 60 * 60 * 1_000

/// What needs more fingerprints than one check may read.
private enum LimitUse: CaseIterable {
    case photosIndexedBefore, labeledPhotos, newFiles
}

/// The limit is only for fingerprints. A check that ended there had not looked at the last folder.
@Test(.timeLimit(.minutes(1)), arguments: LimitUse.allCases, [false, true])
private func aCheckAtItsHashingLimitStillLooksAtTheLastFolder(use: LimitUse, startedByMe: Bool) async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["b1.jpg", "b2.jpg", "b3.jpg"])
    try await library.index("Last", ["gone.jpg", "kept.jpg"])
    let database = library.catalog.database
    switch use {
    case .photosIndexedBefore:
        break
    case .labeledPhotos:
        let items = try database.mediaItems(inFolder: library.folder("B").id)
        _ = try database.setMediaItemColorLabels(items, label: .red)
    case .newFiles:
        for number in 1...3 { library.nas.addFile("Library/A/new\(number).jpg") }
    }
    library.nas.remove("Library/Last/gone.jpg")
    library.nas.addFile("Library/Last/new.jpg")

    let checks = library.open(hashingLimit: 2)
    _ = library.files.takeNames()
    if startedByMe {
        _ = await checks.runForUser()
    } else {
        try await library.runDueCheck(checks)
    }
    #expect(library.files.takeNames().count <= 2)
    let last = try database.mediaItems(inFolder: library.folder("Last").id)
    #expect(last.first { $0.displayName == "gone.jpg" }?.isMissing == true)
    #expect(last.contains { $0.displayName == "new.jpg" })
    if use == .newFiles {
        // Those without a fingerprint are in the catalog all the same.
        let names = try database.mediaItems(inFolder: library.folder("A").id).map(\.displayName)
        #expect(Set(names).isSuperset(of: ["new1.jpg", "new2.jpg", "new3.jpg"]))
    }
}

/// It takes hours in a large library, and nobody has chidori open for that long every day.
@Test(.timeLimit(.minutes(1)))
func aDailyCheckThatIQuitGoesOnWithTheOtherFolders() async throws {
    let library = try await CheckedLibrary()
    for name in ["B", "C"] { try await library.index(name, [name.lowercased() + ".jpg"]) }
    var checks = library.open()
    try await library.runAllDueChecks(checks)
    library.clock.advance(by: 24 * hour + 1)

    // It looks at `A`, and is in `B` when I quit.
    library.nas.addFile("Library/B/new.jpg")
    library.files.hold("new.jpg")
    let due = try #require(await checks.dueCheck())
    let running = Task { [checks] in await checks.run(due, isAutomatic: true) }
    try await library.files.waitUntilHeld()
    running.cancel()
    _ = await running.value
    library.files.release()

    library.clock.advance(by: 20 * hour)
    checks = library.open()
    #expect(try await library.runDueCheck(checks)?.folders == ["B", "C"])
    #expect(try library.savedTime == library.clock.nowMilliseconds())
    // The next one looks at all of them again.
    library.clock.advance(by: 24 * hour)
    let next = try await library.runDueCheck(checks)
    #expect(next?.folders.sorted() == ["A", "B", "C"])
}

/// Then it would never finish, and no fingerprints that are left would be read.
@Test(.timeLimit(.minutes(1)))
func aCheckIsFinishedOnceItHasLookedAtEveryFolderAlsoAfterWeeks() async throws {
    let library = try await CheckedLibrary()
    for name in ["B", "C"] { try await library.index(name, [name.lowercased() + ".jpg"]) }
    try await library.runAllDueChecks(library.open())
    library.clock.advance(by: 24 * hour + 1)
    try await library.index("Left", ["left.jpg"])
    library.clock.advance(by: 1)
    for name in ["B", "C"] {
        // It gets through one more folder until I quit.
        library.nas.addFile("Library/\(name)/new\(name).jpg")
        library.files.hold("new\(name).jpg")
        let checks = library.open()
        let due = try #require(await checks.dueCheck())
        let running = Task { await checks.run(due, isAutomatic: true) }
        try await library.files.waitUntilHeld()
        running.cancel()
        _ = await running.value
        library.files.release()
        library.clock.advance(by: 5 * 24 * hour)
    }
    let checks = library.open()
    #expect(try await library.runDueCheck(checks)?.folders == ["C"])
    #expect(try library.savedTime == library.clock.nowMilliseconds())
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: ["left.jpg"]))
    library.clock.advance(by: 24 * hour)
    #expect(try await library.runDueCheck(checks)?.folders.sorted() == ["A", "B", "C", "Left"])
}

/// Also one that I started, right after the daily one.
@Test(.timeLimit(.minutes(1)))
func aCheckThatLostTheVolumeGoesOnWithTheOtherFolders() async throws {
    let library = try await CheckedLibrary()
    for name in ["B", "C"] { try await library.index(name, [name.lowercased() + ".jpg"]) }
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    library.clock.advance(by: hour)
    library.nas.setAfterListing { [nas = library.nas, clock = library.clock] path in
        clock.advance(by: 1)
        if path == "Library/B" { nas.setConnected(false) }
    }
    library.nas.remove("Library/B/b.jpg")
    guard case .lostVolume = await checks.runForUser() else {
        Issue.record("The check didn't notice the outage")
        return
    }
    library.nas.setConnected(true)
    library.nas.setAfterListing(nil)
    #expect(try await library.runDueCheck(checks)?.folders == ["B", "C"])
}

/// Its label waits for that fingerprint, and the others can take weeks.
@Test(.timeLimit(.minutes(1)))
func aPhotoThatMayBeAMissingOneGetsItsFingerprintBeforeOthers() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open(hashingLimit: 1)
    try await library.runAllDueChecks(checks)
    let database = library.catalog.database
    let item = try #require(try database.mediaItems(inFolder: library.folder("A").id).first)
    #expect(item.contentFingerprint != nil)
    _ = try database.setMediaItemColorLabels([item], label: .green)

    library.clock.advance(by: hour)
    for number in 1...3 { library.nas.addFile("Library/New/\(number).jpg", size: 500 + Int64(number)) }
    // Its time differs, or it would be read at once, as a twin.
    library.nas.remove("Library/A/a.jpg")
    library.nas.addFile("Library/New/moved.jpg", modified: 9_000)
    try await library.index("New", [])
    // This one uses up the limit of the check that finds out what is missing.
    library.nas.addFile("Library/A/newer.jpg", size: 600)
    _ = await checks.runForUser()
    #expect(try database.mediaItems(ids: [item.id]).first?.isMissing == true)

    #expect(try await library.runDueCheck(checks)?.hashed == ["moved.jpg"])
    let moved = try #require(try database.mediaItems(ids: [item.id]).first)
    #expect(moved.displayName == "moved.jpg" && !moved.isMissing && moved.colorLabel == .green)
}

/// Opening a folder reads no fingerprints, so its new photos aren't new to the next check anymore,
/// and after quitting, nobody knows which ones they were. The check still recognizes the one that
/// is missing elsewhere, and leaves the others to later.
@Test(.timeLimit(.minutes(1)))
func aCheckRecognizesAMovedPhotoThatIHaveSeenBefore() async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", [])
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    let database = library.catalog.database
    let item = try #require(try database.mediaItems(inFolder: library.folder("A").id).first)
    library.nas.remove("Library/A/a.jpg")
    library.nas.addFile("Library/B/moved.jpg", modified: 9_000)
    library.nas.addFile("Library/B/other.jpg", size: 500)
    let indexerBeforeQuitting = makeIndexer(
        catalog: library.catalog, fileSystem: library.nas, decoder: library.nas.decoder, connection: library.nas,
        contentHasher: library.nas, clock: library.clock
    )
    _ = try await indexerBeforeQuitting.rescanFolder(library.folder("B").id, policy: .folderOpen)

    _ = library.files.takeNames()
    _ = await checks.runForUser()
    #expect(library.files.takeNames() == ["moved.jpg"])
    #expect(try database.mediaItems(ids: [item.id]).first?.displayName == "moved.jpg")
}

/// What is known about the folder `A` when the last check ended 30 hours ago.
private enum LastLook: CaseIterable {
    case sinceThen, before, withAClockThatWasWrong, butItIsStale
}

@Test(.timeLimit(.minutes(1)), arguments: LastLook.allCases)
private func aCheckLeavesOutOnlyFoldersThatWereListedSinceTheLastOne(look: LastLook) async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["b.jpg"])
    try await library.runAllDueChecks(library.open())
    library.clock.advance(by: 30 * hour)
    let now = library.clock.nowMilliseconds()
    let time = switch look {
    case .sinceThen, .butItIsStale: now - hour
    case .before: now - 31 * hour
    case .withAClockThatWasWrong: now + hour
    }
    let state = look == .butItIsStale ? "stale" : "indexed"
    try library.catalog.database.write { db in
        try db.execute(
            sql: "UPDATE folders SET last_checked_at = ?, index_state = ? WHERE display_name = 'A'", arguments: [time, state]
        )
    }
    let folders = try await library.runDueCheck(library.open())?.folders.sorted()
    #expect(folders == (look == .sinceThen ? ["B"] : ["A", "B"]))
}

/// The check had looked at `b` when it was interrupted, and nothing seemed to have changed there.
/// Then I opened `a`, and its labeled photo was gone. It is in the place of `b`.
@Test func aCheckThatGoesOnLooksAgainForAPhotoThatWentMissingMeanwhile() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    twins.rearrange("ab")
    let start = library.clock.nowMilliseconds()
    library.clock.advance(by: 1_000)
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET last_checked_at = ? WHERE display_name = 'b'", arguments: [start + 500])
    }
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    var check = ScheduledRescan(goingOnSince: start)
    try await library.indexer.rescanScheduledFolders(&check)
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.presentLabels("b") == [.red])
}

/// It knew that it had to read the twin in `b` again, and ended before that. The next part
/// left out `b` because of its time, and nobody looked for the photo of `a` anymore.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aCheckThatEndsEarlyOnceMoreStillReadsTheTwinOfAMissingPhoto(becauseOfAnOutage: Bool) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    twins.rearrange("ab")
    let start = library.clock.nowMilliseconds()
    library.clock.advance(by: 1_000)
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET last_checked_at = ? WHERE display_name = 'b'", arguments: [start + 500])
    }
    _ = try await library.rescan("Library/a", policy: .folderOpen)

    let gate = TestGate()
    library.nas.setAfterListing { _ in gate.wait() }
    let listed = library.nas.listings.count
    let part = Task {
        var check = ScheduledRescan(goingOnSince: start)
        await #expect(throws: (any Error).self) { try await library.indexer.rescanScheduledFolders(&check) }
        return check
    }
    try await waitUntil { library.nas.listings.count > listed }
    if becauseOfAnOutage { library.nas.setConnected(false) } else { part.cancel() }
    gate.open()
    var check = await part.value
    library.nas.setAfterListing(nil)
    library.nas.setConnected(true)
    if becauseOfAnOutage { check = ScheduledRescan(goingOnSince: start, with: check) }
    try await library.indexer.rescanScheduledFolders(&check)
    try twins.expectLabelsOnTheirPhotos("")
    #expect(try twins.presentLabels("b") == [.red])
}

/// A file that turns out to be another photo is read twice. Between the two, the check made way,
/// and took the twin for done.
@Test func aCheckThatMakesWayWhileItReadsATwinReadsItAgain() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    twins.rearrange("ab")
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    library.nas.setBeforeHash { [reads = twins.reads] path in
        reads.add(path)
        if reads.paths.count == 2 { throw CancellationError() }
    }
    var check = ScheduledRescan()
    await #expect(throws: CancellationError.self) { try await library.indexer.rescanScheduledFolders(&check) }
    #expect(twins.reads.paths == [twins.path("b"), twins.path("b")])
    library.nas.setBeforeHash(nil)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try twins.presentLabels("b") == [.red])
}

/// The check had read the twin in `b`, because the blue photo of `c` was missing. During the
/// outage, the red photo of `a` took its place.
@Test func aCheckThatGoesOnAfterAnOutageReadsATwinAgainForAnotherMissingPhoto() async throws {
    let twins = try await TwinLibrary("abc", labels: ["a": .red, "c": .blue])
    let library = twins.library
    library.nas.remove(twins.path("c"))
    _ = try await library.rescan("Library/c", policy: .folderOpen)
    let start = library.clock.nowMilliseconds()
    library.clock.advance(by: 1)
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET last_checked_at = last_checked_at - 1 WHERE display_name = 'b'")
    }
    library.nas.setAfterListing { [nas = library.nas] in if $0 != "Library/b" { nas.setConnected(false) } }
    twins.recordReads()
    var check = ScheduledRescan(goingOnSince: start)
    await #expect(throws: IndexingError.self) { try await library.indexer.rescanScheduledFolders(&check) }
    #expect(twins.reads.paths == [twins.path("b")])
    library.nas.setAfterListing(nil)
    library.nas.setConnected(true)
    twins.rearrange("ab")
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    check = ScheduledRescan(goingOnSince: start, with: check)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try twins.presentLabels("b") == [.red])
}

/// Why a check can't read a twin with its folder.
private enum TwinHindrance: CaseIterable {
    case folderCannotBeListed, anotherFileCannotBeLookedUp
}

/// The twin of a missing photo is still to be read then, so the next check has to look for it. If only its
/// folder isn't sure, it is read without that.
@Test(arguments: TwinHindrance.allCases)
private func aCheckThatCouldNotReadATwinIsNotComplete(_ hindrance: TwinHindrance) async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    library.nas.addFile("Library/b/gone.jpg", size: 300)
    try await library.rescanAll()
    library.nas.remove("Library/b/gone.jpg")
    twins.rearrange("ab")
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    func hinder(_ isOn: Bool) {
        switch hindrance {
        case .folderCannotBeListed: library.nas.failListing(of: "Library/b", isOn ? .permissionDenied : nil)
        case .anotherFileCannotBeLookedUp: library.nas.failLookup(of: "Library/b/gone.jpg", isOn ? .permissionDenied : nil)
        }
    }
    hinder(true)
    library.clock.advance(by: 1)
    var check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try twins.presentLabels("b") == [hindrance == .folderCannotBeListed ? nil : .red])
    let checkedAt = try library.folder("Library/b").lastCheckedAt ?? .max
    #expect(checkedAt < library.clock.nowMilliseconds(), "the next one begins with it, also after quitting")
    hinder(false)
    check = ScheduledRescan()
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try twins.presentLabels("b") == [.red])
}

/// Otherwise it would list such a folder again after each folder that I open.
@Test func aCheckThatGoesOnDoesNotListTheFolderOfATwinAgainThatItCouldNotRead() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    twins.rearrange("ab")
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    library.nas.failListing(of: "Library/b", .permissionDenied)
    library.nas.addFile("Library/n/new.jpg", size: 300)
    library.nas.setBeforeHash { if $0 == "Library/n/new.jpg" { throw CancellationError() } }
    let listed = library.nas.listings.count
    var check = ScheduledRescan()
    await #expect(throws: CancellationError.self) { try await library.indexer.rescanScheduledFolders(&check) }
    library.nas.setBeforeHash(nil)
    try await library.indexer.rescanScheduledFolders(&check)
    let folders = library.nas.listings.dropFirst(listed)
    #expect(folders.count { $0 == "Library/n" } == 2 && folders.count { $0 == "Library/b" } == 1)
}

/// The daily check goes first, and begins with what this one leaves.
@Test func readingWhatIsLeftEndsWhenTheDailyCheckIsDue() async throws {
    let twins = try await TwinLibrary("ab", labels: ["a": .red])
    let library = twins.library
    library.nas.addFile("Library/n/new.jpg", size: 300)
    var check = ScheduledRescan(hashingLimit: 0)
    try await library.indexer.rescanScheduledFolders(&check)
    twins.recordReads()
    let now = library.clock.nowMilliseconds()
    for (end, reads) in [(now, []), (now + 1, [twins.path("a"), "Library/n/new.jpg"])] {
        var reading = ScheduledRescan(readingWhatIsLeftAfter: check, until: end)
        try await library.indexer.rescanScheduledFolders(&reading)
        #expect(twins.reads.takeAll() == reads)
    }
}

/// What happened to a twin that a check wanted to read.
private enum TwinFate: CaseIterable {
    case deleted, edited
}

/// Otherwise the twins of every photo that was ever deleted would be read each day.
@Test(arguments: TwinFate.allCases)
private func aCheckIsCompleteAlsoIfATwinIsGone(_ fate: TwinFate) async throws {
    let twins = try await TwinLibrary("abc", labels: ["a": .red])
    let library = twins.library
    library.nas.remove(twins.path("a"))
    _ = try await library.rescan("Library/a", policy: .folderOpen)
    library.nas.remove(twins.path("b"))
    if fate == .edited { library.nas.addFile(twins.path("b"), size: 300, content: "e") }
    twins.recordReads()
    for expected in [true, false] {
        library.clock.advance(by: 1)
        var check = ScheduledRescan()
        try await library.indexer.rescanScheduledFolders(&check)
        #expect(twins.reads.takeAll().contains(twins.path("c")) == expected)
    }
}

/// Nothing is decided about a new photo while another one of its size has no fingerprint.
@Test func aPhotoThatAnotherOneWaitsForIsReadBeforeOthers() async throws {
    let library = try MoveLibrary()
    library.nas.addFolders("Library/A", "Library/Z")
    for number in 1...3 { library.nas.addFile("Library/A/\(number).jpg", size: 500 + Int64(number)) }
    library.nas.addFile("Library/Z/new.jpg", size: 700, modified: 5_000)
    library.nas.addFile("Library/Z/other.jpg", size: 700, modified: 9_000, content: "b")
    try await library.indexEverything()
    try await library.labelAndRead("Library/Z/new.jpg")
    try await library.indexer.fingerprintWhatIsLeft(hashingLimit: 1)
    #expect(try library.item("Library/Z/other.jpg").contentFingerprint != nil)
    #expect(try library.allItems().count { $0.contentFingerprint != nil } == 2)
}

@Test(.timeLimit(.minutes(1)))
func aPhotoThatCouldNotBeReadIsTriedAgainOnceItChanged() async throws {
    let library = try await CheckedLibrary()
    library.files.setUnreadable(["bad.jpg"])
    try await library.index("New", ["bad.jpg"])
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    library.files.setUnreadable([])
    #expect(await checks.dueCheck() == nil)
    library.nas.addFile("Library/New/bad.jpg", modified: 8_000)
    _ = try await library.indexer.rescanFolder(library.folder("New").id, policy: .folderOpen)
    #expect(try await library.runDueCheck(checks)?.hashed == ["bad.jpg"])
}

@Test(.timeLimit(.minutes(1)))
func aCheckThatGoesOnAfterAnOutageDoesNotTryUnreadablePhotosAgain() async throws {
    let library = try await CheckedLibrary()
    try await library.index("B", ["bad.jpg"])
    try await library.index("C", ["c.jpg"])
    library.changePhoto("Library/B/bad.jpg")
    library.changePhoto("Library/C/c.jpg")
    library.files.setUnreadable(["bad.jpg"])
    let checks = library.open()
    library.nas.setAfterListing { [nas = library.nas, clock = library.clock] in
        clock.advance(by: 1)
        if $0 == "Library/C" { nas.setConnected(false) }
    }
    #expect(try await library.runDueCheck(checks)?.hashed.contains("bad.jpg") == true)
    library.nas.setAfterListing(nil)
    library.nas.setConnected(true)
    let goingOn = try #require(try await library.runDueCheck(checks))
    #expect(goingOn == FinishedCheck(folders: ["C"], hashed: ["c.jpg"]), "\(goingOn)")
    // Nor does the reading after it.
    #expect(try await !library.runAllDueChecks(checks).contains("bad.jpg"))
}

/// Without that, nothing could be decided about the labeled photo until the next day.
@Test func aFileThatMayNotBeTheLabeledPhotoIsReadAlsoAtTheLimit() async throws {
    let library = try await makeLabeledInbox()
    let before = try library.item(inbox)
    library.nas.addFile(inbox, size: before.fileSize, modified: before.modifiedAt + 400, content: "b")
    var check = ScheduledRescan(hashingLimit: 0)
    try await library.indexer.rescanScheduledFolders(&check)
    #expect(try library.items(inbox).map(\.colorLabel) == [.red, nil])
    #expect(try library.items(inbox).map(\.isMissing) == [true, false])
}

@Test(.timeLimit(.minutes(1)))
func photosInAFolderWithARecordedFailureAreLeftAlone() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    try await library.index("New", ["new.jpg"])
    #expect(await checks.dueCheck() != nil)
    try library.catalog.database.write { db in
        try db.execute(sql: "UPDATE folders SET index_state = 'stale', failure = 'unreadable' WHERE display_name = 'New'")
    }
    #expect(await checks.dueCheck() == nil)
}

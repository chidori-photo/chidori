// Covers how a check of chosen folders takes turns with everything else, and how it ends, in
// features/app/check-folder.feature. `ChosenFolderCheckTests` has what it finds.
import Synchronization
import Testing
import ChidoriDomain
import TestSupport
@testable import ChidoriServices

/// The library with the folders `A`, `B` and `C`, one changed photo in each. `A` was checked
/// longest ago, and `C` is the one that the user chooses.
private struct Turns {
    let library: CheckedLibrary
    let checks: ChangeChecks
    private let listed: Int

    init() async throws {
        library = try await CheckedLibrary()
        for name in ["B", "C"] {
            library.clock.advance(by: 1)
            try await library.index(name, [name.lowercased() + ".jpg"])
            library.changePhoto("Library/\(name)/\(name.lowercased()).jpg")
        }
        checks = library.open()
        listed = library.nas.listings.count
    }

    var files: HashedFiles { library.files }
    var pauses: CheckPauses { library.pauses }
    var received: [CheckEvents.Kind] { library.events.received }
    /// The folders it has listed, in order.
    var listedFolders: [String] { library.listedFolders(after: listed) }

    /// Starts the check of these folders. Returns once it has started, or also while it reads `file`.
    func check(_ names: String..., holding file: String? = nil) async throws -> Task<ChangeChecks.End?, Never> {
        if let file { files.hold(file) }
        let ids = try names.map { try library.folder($0).id }
        let known = startedCount
        let isOver = TestFlag()
        let check = Task {
            defer { isOver.set() }
            return await checks.runForUser(inFolders: ids)
        }
        try await waitUntil { startedCount > known || isOver.hasBeenSet }
        try #require(startedCount > known, "It didn't start")
        if file != nil { try await files.waitUntilHeld() }
        return check
    }

    private var startedCount: Int { received.count { $0 == .startedFolders(isAutomatic: false) } }

    func states() throws -> [IndexState] {
        try library.catalog.database.folders().map(\.indexState)
    }

    func endPauses() {
        (1...20).forEach { _ in pauses.endNext() }
    }
}

private func isGotThrough(_ end: ChangeChecks.End?) -> Bool {
    if case .gotThrough = end { true } else { false }
}

private func isStopped(_ end: ChangeChecks.End?) -> Bool {
    if case .stopped = end { true } else { false }
}

private func isLostVolume(_ end: ChangeChecks.End?) -> Bool {
    if case .lostVolume = end { true } else { false }
}

@Test(.timeLimit(.minutes(1)))
func aCheckOfChosenFoldersTellsWhatItFound() async throws {
    let turns = try await Turns()
    let id = try turns.library.folder("C").id
    #expect(isGotThrough(try await turns.check("C").value))
    var report = FolderCheckReport(folderIDs: [id], checkedFolderCount: 1)
    report.changedCount = 1
    #expect(turns.received == [
        .startedFolders(isAutomatic: false), .ended(.gotThrough), .found([id]), .checkedFolders(report),
        .over(.gotThrough),
    ])
    #expect(turns.listedFolders == ["C"])
    #expect(turns.checks.status == .idle && turns.checks.folderIDs == nil)
    // It says nothing about the others.
    #expect(try turns.library.savedTime == nil)
    #expect(await turns.checks.dueCheck()?.folderIDs == nil)
    #expect(await turns.checks.dueCheck()?.looksForChanges == true)
}

// MARK: - It goes first

private enum Other: CaseIterable {
    case automatic, user, onlyReading
}

/// Whoever started the other check, and whatever that does.
@Test(.timeLimit(.minutes(1)), arguments: Other.allCases)
private func theOtherCheckStopsAndGoesOnAfterwards(_ other: Other) async throws {
    let turns = try await Turns()
    if other == .onlyReading {
        turns.files.setUnreadable(["a.jpg", "b.jpg", "c.jpg"])
        try await turns.library.runDueCheck(turns.checks)
        turns.files.setUnreadable([])
        for name in ["one.jpg", "two.jpg"] { turns.library.nas.addFile("Library/B/" + name, size: 300) }
        _ = try await turns.library.indexer.rescanFolder(try turns.library.folder("B").id)
        turns.files.hold("one.jpg")
    } else {
        turns.files.hold("a.jpg")
    }
    let known = turns.received.count
    let listed = turns.listedFolders.count
    let first = Task { () -> ChangeChecks.End? in
        guard other != .user else { return await turns.checks.runForUser() }
        guard let due = await turns.checks.dueCheck() else { return nil }
        #expect(due.looksForChanges == (other == .automatic))
        return await turns.checks.run(due, isAutomatic: true)
    }
    try await turns.files.waitUntilHeld()
    #expect(turns.checks.folderIDs == nil)

    let chosen = try await turns.check("C")
    // It makes way at once. The NAS still reads a file for it, and here only one at a time.
    try await turns.pauses.waitForPause(1)
    turns.files.release()
    #expect(isGotThrough(await chosen.value))
    #expect(turns.listedFolders.dropFirst(listed).last == "C")
    #expect(!turns.listedFolders.dropFirst(listed).contains("B"))
    // Nor does it begin with the new photos of a folder that was opened.
    #expect(!turns.files.readNames.contains("two.jpg"))
    #expect(turns.checks.status == .waiting && turns.checks.folderIDs == nil)

    turns.endPauses()
    #expect(isGotThrough(await first.value))
    let events = turns.received.dropFirst(known)
    #expect(events.contains(.startedFolders(isAutomatic: false)))
    #expect(events.last == .over(.gotThrough))
    #expect(events.count { $0 == .over(.gotThrough) } == 2)
    if other == .onlyReading {
        #expect(turns.files.readNames.contains("two.jpg"))
    } else {
        #expect(turns.listedFolders.contains("B"))
        #expect(try turns.library.savedTime != nil)
    }
}

/// An index job isn't interrupted, and the user waits for an opened folder too.
@Test(.timeLimit(.minutes(1)), arguments: ChangeChecks.Work.allCases)
func aCheckOfChosenFoldersComesAfterOtherWork(_ kind: ChangeChecks.Work) async throws {
    let turns = try await Turns()
    let work = OngoingWork(kind, turns.checks)
    try await work.waitUntilStarted()
    let check = try await turns.check("C")
    for number in 1...3 {
        try await turns.pauses.waitForPause(number)
        turns.pauses.endNext()
    }
    // Nor does a job of chidori's own come in between, although nothing is read now.
    #expect(await turns.checks.during(.automaticIndexJob) { true } == nil)
    // The window can say what comes next.
    #expect(turns.received == [.startedFolders(isAutomatic: false)])
    #expect(turns.checks.status == .waiting)
    #expect(turns.checks.folderIDs == [try turns.library.folder("C").id])
    #expect(turns.listedFolders.isEmpty)

    await work.end()
    turns.endPauses()
    #expect(isGotThrough(await check.value))
    #expect(turns.listedFolders == ["C"])
}

@Test(.timeLimit(.minutes(1)), arguments: [ChangeChecks.Work.openedFolder, .usersIndexJob])
func aCheckOfChosenFoldersMakesWayAndGoesOn(_ kind: ChangeChecks.Work) async throws {
    let turns = try await Turns()
    let check = try await turns.check("B", "C", holding: "b.jpg")
    let work = OngoingWork(kind, turns.checks)
    try await work.waitUntilStarted()
    #expect(work.statusAtStart == .waiting)
    turns.files.release()
    await work.end()
    turns.endPauses()
    #expect(isGotThrough(await check.value))
    #expect(turns.listedFolders == ["B", "B", "C"])
    guard case .checkedFolders(let report)? = turns.received.dropLast().last else {
        Issue.record("It didn't say what it found")
        return
    }
    #expect(report.changedCount == 2)
}

/// Two would share the NAS and the message, and the second could be about the same folders.
@Test(.timeLimit(.minutes(1)))
func nothingElseStartsWhileChosenFoldersAreChecked() async throws {
    let turns = try await Turns()
    let check = try await turns.check("C", holding: "c.jpg")
    #expect(turns.checks.status == .running)
    let b = try turns.library.folder("B").id
    #expect(await turns.checks.runForUser(inFolders: [b]) == nil)
    #expect(await turns.checks.runForUser() == nil)
    #expect(await turns.checks.run(ScheduledRescan(), isAutomatic: true) == nil)
    #expect(await turns.checks.during(.automaticIndexJob) { true } == nil)
    turns.files.release()
    #expect(isGotThrough(await check.value))
    #expect(turns.listedFolders == ["C"])
}

// MARK: - How it ends

@Test(.timeLimit(.minutes(1)))
func stoppingEndsOnlyTheCheckOfChosenFolders() async throws {
    let turns = try await Turns()
    let states = try turns.states()
    turns.files.hold("a.jpg")
    let all = Task { await turns.checks.run(ScheduledRescan(), isAutomatic: true) }
    try await turns.files.waitUntilHeld()
    await turns.checks.during(.openedFolder) {}
    turns.files.release()
    try await turns.pauses.waitForPause(1)
    let check = try await turns.check("C", holding: "c.jpg")

    // However long this takes, the other check waits.
    for number in 1...3 {
        turns.pauses.endNext()
        try await turns.pauses.waitForPause(number + 1)
    }
    #expect(turns.listedFolders == ["A", "C"])

    // The button for reading photos isn't about it.
    await turns.checks.stop(.onlyReading)
    #expect(turns.checks.folderIDs != nil)
    await turns.checks.stop(.chosenFolders)
    #expect(isStopped(await check.value))
    #expect(try turns.states() == states)
    #expect(turns.checks.folderIDs == nil && turns.checks.status == .waiting)
    #expect(!turns.received.contains { if case .checkedFolders = $0 { true } else { false } })

    turns.files.release()
    turns.endPauses()
    #expect(isGotThrough(await all.value))
    #expect(turns.listedFolders.contains("B"))
}

/// Otherwise, nothing would start by itself for a day.
@Test(.timeLimit(.minutes(1)))
func stoppingItPutsOffNoDailyCheck() async throws {
    let turns = try await Turns()
    let check = try await turns.check("C", holding: "c.jpg")
    await turns.checks.stop(.chosenFolders)
    turns.files.release()
    #expect(isStopped(await check.value))
    #expect(await turns.checks.dueCheck()?.looksForChanges == true)
}

/// The window shows Stop Checking for the folder until it hears that this check is over. A click in
/// that moment comes when the check of all folders is the only one left.
@Test(.timeLimit(.minutes(1)))
func aStopForTheFolderThatComesTooLateLeavesTheOtherCheckAlone() async throws {
    let turns = try await Turns()
    turns.files.hold("a.jpg")
    let all = Task { await turns.checks.run(ScheduledRescan(), isAutomatic: true) }
    try await turns.files.waitUntilHeld()
    let hasStopped = TestFlag()
    turns.library.events.setAction { [checks = turns.checks] event in
        guard case .checkedFolders = event else { return }
        await checks.stop(.chosenFolders)
        hasStopped.set()
    }
    let chosen = try await turns.check("C")
    turns.files.release()
    #expect(isGotThrough(await chosen.value))
    #expect(hasStopped.hasBeenSet)
    // Only now: the other check pauses again and again while there is this one.
    turns.endPauses()
    #expect(isGotThrough(await all.value))
    #expect(turns.listedFolders.contains("B"))
    #expect(try turns.library.savedTime != nil)
}

/// The other way round: the window still shows the check of all folders, but that is over, or has just
/// made way.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aStopForAllFoldersLeavesTheCheckOfChosenOnesAlone(isOtherOneWaiting: Bool) async throws {
    let turns = try await Turns()
    var all: Task<ChangeChecks.End?, Never>?
    if isOtherOneWaiting {
        turns.files.hold("a.jpg")
        all = Task { await turns.checks.run(ScheduledRescan(), isAutomatic: true) }
        try await turns.files.waitUntilHeld()
        await turns.checks.during(.openedFolder) {}
        turns.files.release()
        try await turns.pauses.waitForPause(1)
    }
    let chosen = try await turns.check("C", holding: "c.jpg")
    await turns.checks.stop(.allFolders)
    #expect(turns.checks.folderIDs != nil)
    if let all { #expect(isStopped(await all.value)) }
    turns.files.release()
    turns.endPauses()
    #expect(isGotThrough(await chosen.value))
    #expect(turns.listedFolders.last == "C")
    #expect(!turns.listedFolders.contains("B"))
}

/// Reading photos can begin right after the daily check that the window still shows.
@Test(.timeLimit(.minutes(1)))
func aStopForAllFoldersDoesNotEndReadingPhotos() async throws {
    let turns = try await Turns()
    try await turns.library.runDueCheck(turns.checks)
    turns.library.nas.addFile("Library/B/one.jpg", size: 300)
    _ = try await turns.library.indexer.rescanFolder(try turns.library.folder("B").id)
    turns.files.hold("one.jpg")
    let due = try #require(await turns.checks.dueCheck())
    #expect(!due.looksForChanges)
    let reading = Task { await turns.checks.run(due, isAutomatic: true) }
    try await turns.files.waitUntilHeld()
    let stop = Task.immediate { await turns.checks.stop(.allFolders) }
    // The actor has got it once it has answered this, which came later.
    await turns.checks.during(.choosingFolders) {}
    turns.files.release()
    await stop.value
    #expect(isGotThrough(await reading.value))
}

/// A day of quiet after Stop Checking doesn't end because the user checks one folder.
@Test(.timeLimit(.minutes(1)))
func itDoesNotBringTheDailyCheckBackEither() async throws {
    let turns = try await Turns()
    try await turns.library.stopACheck(turns.checks)
    #expect(await turns.checks.dueCheck() == nil)
    #expect(isGotThrough(try await turns.check("C").value))
    #expect(await turns.checks.dueCheck() == nil)
}

@Test(.timeLimit(.minutes(1)))
func aCheckOfChosenFoldersThatFailsPutsOffNothing() async throws {
    let turns = try await Turns()
    turns.library.catalog.writer.setMediaFailure(.storageFailure)
    let end = try await turns.check("C").value
    guard case .failed? = end else {
        Issue.record("It ended with \(String(describing: end))")
        return
    }
    #expect(!turns.received.contains { if case .checkedFolders = $0 { true } else { false } })
    turns.library.catalog.writer.setMediaFailure(nil)
    #expect(await turns.checks.dueCheck()?.looksForChanges == true)
}

/// The window still offers to stop it until it hears that it is over.
@Test(.timeLimit(.minutes(5)))
func itCanBeStoppedWhenItIsNearlyOver() async throws {
    let turns = try await Turns()
    let stopping = Mutex<Task<Void, Never>?>(nil)
    let isStopping = TestFlag()
    let test = TestInCharge()
    turns.library.events.setAction { [checks = turns.checks] event in
        guard case .ended = event else { return }
        stopping.withLock { $0 = Task.immediate { isStopping.set(); await checks.stop(.chosenFolders) } }
        await isStopping.wait()
        guard isStopping.hasBeenSet else { return }
        // Until the actor has got it.
        let deadline = ContinuousClock.now + hangLimit
        while await checks.status != .waiting, ContinuousClock.now < deadline {
            await pauseBetweenPolls()
        }
        guard await checks.status == .waiting else {
            test.record("Gave up waiting for the check to wait", sourceLocation: #_sourceLocation)
            return
        }
        await checks.during(.choosingFolders) {}
    }
    #expect(isStopped(try await turns.check("C").value))
    #expect(!turns.received.contains { if case .checkedFolders = $0 { true } else { false } })
}

@Test(.timeLimit(.minutes(1)))
func itCanBeStoppedWhileItWaits() async throws {
    let turns = try await Turns()
    let work = OngoingWork(.usersIndexJob, turns.checks)
    try await work.waitUntilStarted()
    let check = try await turns.check("C")
    try await turns.pauses.waitForPause(1)
    await turns.checks.stop(.chosenFolders)
    #expect(isStopped(await check.value))
    #expect(turns.checks.status == .idle)
    await work.end()
    #expect(turns.listedFolders.isEmpty)
}

/// Quitting cancels whoever started it.
@Test(.timeLimit(.minutes(1)))
func quittingEndsItAndKeepsWhatWasFound() async throws {
    let turns = try await Turns()
    let states = try turns.states()
    let check = try await turns.check("B", "C", holding: "c.jpg")
    check.cancel()
    turns.files.release()
    #expect(isStopped(await check.value))
    #expect(try turns.states() == states)
    let b = try turns.library.catalog.database.mediaItems(inFolder: try turns.library.folder("B").id)
    #expect(b.map(\.modifiedAt) == [2_000])

    let reopened = turns.library.open()
    let known = turns.listedFolders.count
    try await turns.library.runDueCheck(reopened)
    #expect(turns.listedFolders.dropFirst(known).contains("C"))
}

@Test(.timeLimit(.minutes(1)))
func afterAnOutageItGoesOnWithTheFoldersThatAreLeft() async throws {
    let turns = try await Turns()
    let check = try await turns.check("B", "C", holding: "c.jpg")
    turns.library.nas.setConnected(false)
    turns.files.release()
    #expect(isLostVolume(await check.value))
    #expect(turns.received.last == .over(.lostVolume))
    #expect(turns.checks.status == .idle && turns.checks.folderIDs == nil)
    #expect(try turns.library.catalog.database.folders().allSatisfy { !$0.isMissing })

    // The next look goes on with it, before the check of all folders that is due as well.
    turns.library.nas.setConnected(true)
    let known = (turns.received.count, turns.listedFolders.count)
    await lookOnce(turns.checks)
    #expect(turns.received.dropFirst(known.0).first == .startedFolders(isAutomatic: true))
    let listed = turns.listedFolders.dropFirst(known.1)
    #expect(listed.first == "C")
    #expect(listed.dropFirst().contains("A"))
    let reports = turns.received.compactMap { if case .checkedFolders(let report) = $0 { report } else { nil } }
    #expect(reports.map(\.changedCount) == [2])

    // It is done then.
    await lookOnce(turns.checks)
    #expect(turns.received.count { $0 == .startedFolders(isAutomatic: true) } == 1)
}

/// That one looks at the folders that are left too.
@Test(.timeLimit(.minutes(1)))
func aCheckOfAllFoldersTakesOverAfterAnOutage() async throws {
    let turns = try await Turns()
    let check = try await turns.check("C", holding: "c.jpg")
    turns.library.nas.setConnected(false)
    turns.files.release()
    #expect(isLostVolume(await check.value))
    turns.library.nas.setConnected(true)
    #expect(isGotThrough(await turns.checks.runForUser()))
    await lookOnce(turns.checks)
    #expect(!turns.received.contains(.startedFolders(isAutomatic: true)))
}

/// Looks once whether a check is due, and runs it.
func lookOnce(_ checks: ChangeChecks) async {
    let looks = TestFlag()
    await ChangeChecks.runWhenDue({ checks }, if: { true }, pause: { _ in
        if looks.hasBeenSet { throw CancellationError() }
        looks.set()
    })
}

// MARK: - Before a move

/// "A second folder comes next" in features/labeling/move-a-folder.feature.
@Test(.timeLimit(.minutes(1)))
func foldersAreMadeReadyForAMoveOneAfterTheOther() async throws {
    let turns = try await Turns()
    let (a, b, c) = (
        try turns.library.folder("A").id, try turns.library.folder("B").id, try turns.library.folder("C").id)
    let first = try await turns.check("A", holding: "a.jpg")
    for id in [c, b, c] { await turns.checks.readyMove(ofFolder: id, with: []) }
    #expect(turns.checks.folderIDs == [a])
    #expect(turns.checks.foldersReadiedForMove == [c, b])
    let gate = TestGate()
    defer { gate.open() }
    turns.library.nas.setAfterListing { if $0 == "Library/C" { gate.wait() } }
    turns.files.release()
    #expect(isGotThrough(await first.value))
    try await waitUntil { turns.listedFolders.contains("C") }
    // It is still the first one while it is read.
    #expect(turns.checks.folderIDs == [c])
    #expect(turns.checks.foldersReadiedForMove == [c, b])
    gate.open()
    try await waitUntil { turns.checks.foldersReadiedForMove.isEmpty && turns.checks.status == .idle }
    #expect(turns.listedFolders == ["A", "C", "B"])
}

@Test(.timeLimit(.minutes(1)))
func foldersWaitForTheVolumeBeforeTheyAreMadeReady() async throws {
    let turns = try await Turns()
    let (b, c) = (try turns.library.folder("B").id, try turns.library.folder("C").id)
    turns.files.hold("b.jpg")
    await turns.checks.readyMove(ofFolder: b, with: [])
    await turns.checks.readyMove(ofFolder: c, with: [])
    try await turns.files.waitUntilHeld()
    turns.library.nas.setConnected(false)
    turns.files.release()
    try await waitUntil { turns.checks.status == .idle }
    #expect(turns.checks.foldersReadiedForMove == [c])
    #expect(!turns.listedFolders.contains("C"))

    turns.library.nas.setConnected(true)
    // The check of all folders takes the place of the one that was interrupted.
    #expect(isGotThrough(await turns.checks.runForUser()))
    let known = turns.listedFolders.count
    await lookOnce(turns.checks)
    try await waitUntil { turns.checks.foldersReadiedForMove.isEmpty && turns.checks.status == .idle }
    #expect(turns.listedFolders.dropFirst(known) == ["C"])
}

/// Those that nobody has checked for too long are looked at too.
@Test(.timeLimit(.minutes(1)))
func aFolderIsMadeReadyWithOthers() async throws {
    let turns = try await Turns()
    let a = try turns.library.folder("A").id
    await turns.checks.readyMove(ofFolder: try turns.library.folder("C").id, with: [a])
    try await waitUntil { turns.checks.foldersReadiedForMove.isEmpty && turns.checks.status == .idle }
    #expect(Set(turns.listedFolders) == ["A", "C"])
    // Both have changes, but the user hears only about the folder that they chose.
    let reports = turns.received.compactMap { if case .checkedFolders(let report) = $0 { report } else { nil } }
    #expect(reports.map(\.changedCount) == [1] && reports.map(\.checkedFolderCount) == [1])
}

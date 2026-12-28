// Covers how a check runs, makes way and ends in features/app/scheduled-rescans.feature.
// `ChangeChecksTests` has the rules for which one is due.
import Foundation
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let hour: Int64 = 60 * 60 * 1_000

extension ChangeChecks.Work: CaseIterable {
    public static let allCases: [Self] = [
        .openedFolder, .usersIndexJob, .automaticIndexJob, .choosingFolders,
    ]
}

/// The library with the folders `A`, `B` and `C`, one changed photo in each, and a check of all
/// folders. `A` was checked longest ago.
private struct Check {
    let library: CheckedLibrary
    let checks: ChangeChecks
    private let listed: Int

    init(hashingLimit: Int = 50_000) async throws {
        library = try await CheckedLibrary()
        for name in ["B", "C"] {
            library.clock.advance(by: 1)
            try await library.index(name, [name.lowercased() + ".jpg"])
            library.changePhoto("Library/\(name)/\(name.lowercased()).jpg")
        }
        checks = library.open(hashingLimit: hashingLimit)
        listed = library.nas.listings.count
    }

    var files: HashedFiles { library.files }
    var pauses: CheckPauses { library.pauses }
    var events: CheckEvents { library.events }
    /// The folders it has listed, in order.
    var listedFolders: [String] { library.listedFolders(after: listed) }

    func start(isAutomatic: Bool = false) -> Task<ChangeChecks.End?, Never> {
        Task {
            // With the same limit as one that is due.
            guard let due = await checks.dueCheck() else { return nil }
            return await checks.run(due, isAutomatic: isAutomatic)
        }
    }

    /// Starts it, and returns while it reads this file.
    func start(holding name: String) async throws -> Task<ChangeChecks.End?, Never> {
        files.hold(name)
        let check = start()
        try await files.waitUntilHeld()
        return check
    }

    /// Starts it, lets it make way while it reads `a.jpg`, and returns in the first pause.
    func startAndMakeWay() async throws -> Task<ChangeChecks.End?, Never> {
        let check = try await start(holding: "a.jpg")
        await checks.during(.openedFolder) {}
        files.release()
        try await pauses.waitForPause(1)
        _ = files.takeNames()
        return check
    }

    /// What it tells once it has looked at all three.
    func foundEverywhere() throws -> CheckEvents.Kind {
        .found(Set(try ["A", "B", "C"].map(folderID)))
    }

    func folderID(_ name: String) throws -> Int64 {
        try library.folder(name).id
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

// MARK: - How far it is

@Test(.timeLimit(.minutes(1)))
func aCheckTellsItsFolderAndHowManyItIsDoneWithAlsoWhileItMakesWay() async throws {
    let check = try await Check()
    let indexer = check.library.indexer
    let running = try await check.start(holding: "b.jpg")
    let inB = CheckProgress(.folders(finished: 1, found: 3), readingFolder: try check.library.folder("B").path)
    #expect(indexer.checkProgress == inB)

    await check.checks.during(.openedFolder) {}
    check.files.release()
    try await check.pauses.waitForPause(1)
    #expect(indexer.checkProgress == inB)

    check.files.hold("c.jpg")
    check.pauses.endNext()
    try await check.files.waitUntilHeld()
    #expect(indexer.checkProgress
        == CheckProgress(.folders(finished: 2, found: 3), readingFolder: try check.library.folder("C").path))
    check.files.release()
    #expect(isGotThrough(await running.value))
    #expect(indexer.checkProgress == nil)
}

@Test(.timeLimit(.minutes(1)))
func aCheckOfChosenFoldersLeavesNoNumbersToTheOtherCheck() async throws {
    let check = try await Check()
    let all = try await check.startAndMakeWay()
    #expect(check.library.indexer.checkProgress?.amount == .folders(finished: 0, found: 3))
    check.files.hold("c.jpg")
    let folderID = try check.folderID("C")
    let chosen = Task { await check.checks.runForUser(inFolders: [folderID]) }
    try await check.files.waitUntilHeld()
    #expect(check.library.indexer.checkProgress?.amount == .folders(finished: 0, found: 1))
    check.files.release()
    #expect(isGotThrough(await chosen.value))
    #expect(check.library.indexer.checkProgress == nil)
    for _ in 1...3 { check.pauses.endNext() }
    #expect(isGotThrough(await all.value))
}

/// No total, because counting what is left would take long in a large library.
@Test(.timeLimit(.minutes(1)))
func readingPhotosTellsHowManyWereRead() async throws {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runAllDueChecks(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["one.jpg", "two.jpg"])
    let due = try #require(await checks.dueCheck())
    library.files.hold("two.jpg")
    let check = Task { await checks.run(due, isAutomatic: true) }
    try await library.files.waitUntilHeld()
    #expect(library.indexer.checkProgress
        == CheckProgress(.photos(labeled: 0, others: 1), readingFolder: try library.folder("New").path))
    library.files.release()
    #expect(isGotThrough(await check.value))
}

// MARK: - One at a time

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aCheckTellsHowItWentAndIsOver(isAutomatic: Bool) async throws {
    let check = try await Check()
    #expect(check.checks.status == .idle)
    #expect(isGotThrough(await check.start(isAutomatic: isAutomatic).value))
    #expect(check.events.received == [
        .started(isAutomatic: isAutomatic), .ended(.gotThrough), try check.foundEverywhere(), .over(.gotThrough),
    ])
    // That nothing changed is told too, because the NAS was just reached.
    let count = check.events.received.count
    _ = await check.checks.run(ScheduledRescan(), isAutomatic: isAutomatic)
    #expect(check.events.received.dropFirst(count) == [
        .started(isAutomatic: isAutomatic), .ended(.gotThrough), .found([]), .over(.gotThrough),
    ])
    #expect(check.checks.status == .idle)
    #expect(check.pauses.startedCount == 0)
}

@Test(.timeLimit(.minutes(1)))
func aSecondCheckDoesNotStart() async throws {
    let check = try await Check()
    let first = try await check.start(holding: "a.jpg")
    #expect(check.checks.status == .running)
    #expect(await check.checks.run(ScheduledRescan(), isAutomatic: false) == nil)

    // Nor while the first one waits.
    await check.checks.during(.openedFolder) {}
    check.files.release()
    try await check.pauses.waitForPause(1)
    #expect(check.checks.status == .waiting)
    #expect(await check.checks.run(ScheduledRescan(), isAutomatic: false) == nil)

    check.pauses.endNext()
    #expect(isGotThrough(await first.value))
    #expect(check.events.received.count { $0 == .started(isAutomatic: false) } == 1)
}

@Test(.timeLimit(.minutes(1)), arguments: [
    ChangeChecks.Work.usersIndexJob, .automaticIndexJob, .choosingFolders,
])
func aCheckDoesNotStartNextToOtherWork(_ kind: ChangeChecks.Work) async throws {
    let check = try await Check()
    let work = OngoingWork(kind, check.checks)
    try await work.waitUntilStarted()
    #expect(await check.checks.run(ScheduledRescan(), isAutomatic: false) == nil)
    #expect(check.events.received.isEmpty)
    #expect(check.listedFolders.isEmpty)

    await work.end()
    #expect(isGotThrough(await check.start().value))
}

/// The window learns a moment later that a check has started. What the user starts in
/// between comes first.
@Test(.timeLimit(.minutes(1)), arguments: [ChangeChecks.Work.openedFolder, .usersIndexJob])
func workThatStartsTogetherWithACheckComesFirst(_ kind: ChangeChecks.Work) async throws {
    let check = try await Check()
    let isStarting = TestFlag()
    check.events.setAction { event in
        guard case .started = event else { return }
        isStarting.set()
        // Making way cancels the task that this runs in.
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
    let running = check.start()
    await isStarting.wait()
    let work = OngoingWork(kind, check.checks)
    try await work.waitUntilStarted()
    for number in 1...3 {
        try await check.pauses.waitForPause(number)
        check.pauses.endNext()
    }
    #expect(check.listedFolders.isEmpty)
    #expect(check.files.readNames.isEmpty)

    await work.end()
    (1...3).forEach { _ in check.pauses.endNext() }
    #expect(isGotThrough(await running.value))
}

/// The click on the folder can also arrive first.
@Test(.timeLimit(.minutes(1)))
func aCheckThatStartsTogetherWithAnOpenedFolderWaitsForIt() async throws {
    let check = try await Check()
    let work = OngoingWork(.openedFolder, check.checks)
    try await work.waitUntilStarted()
    let running = check.start()
    for number in 1...3 {
        try await check.pauses.waitForPause(number)
        check.pauses.endNext()
    }
    #expect(check.events.received == [.started(isAutomatic: false)])
    #expect(check.listedFolders.isEmpty)
    #expect(check.files.readNames.isEmpty)

    await work.end()
    (1...3).forEach { _ in check.pauses.endNext() }
    #expect(isGotThrough(await running.value))
}

/// Otherwise the check that the user asked for would wait for the whole job.
@Test(.timeLimit(.minutes(1)))
func anAutomaticIndexJobIsRefusedFromTheStartOfACheck() async throws {
    let check = try await Check()
    let wasRefused = TestFlag()
    check.events.setAction { [checks = check.checks] event in
        guard case .started = event else { return }
        if await checks.during(.automaticIndexJob, { true }) == nil {
            wasRefused.set()
        }
    }
    #expect(isGotThrough(await check.start().value))
    #expect(wasRefused.hasBeenSet)
    #expect(check.pauses.startedCount == 0)
}

/// The last event of a check can still be on its way when the next one starts.
@Test(.timeLimit(.minutes(1)))
func theEndOfACheckIsNotTakenForTheEndOfTheNext() async throws {
    let check = try await Check()
    let gate = TestFlag()
    let isTellingTheEnd = TestFlag()
    let seen = StatusLog()
    check.events.setAction { [checks = check.checks] event in
        guard case .over = event, checks.status == .idle else { return }
        isTellingTheEnd.set()
        await gate.wait()
        seen.append(checks.status)
    }
    let first = check.start()
    await isTellingTheEnd.wait()
    check.events.setAction(nil)
    check.library.nas.addFile("Library/C/new.jpg")
    check.files.hold("new.jpg")
    let second = Task { await check.checks.run(ScheduledRescan(), isAutomatic: false) }
    try await check.files.waitUntilHeld()
    gate.set()
    #expect(isGotThrough(await first.value))
    #expect(seen.all == [.running])

    check.files.release()
    #expect(isGotThrough(await second.value))
}

/// Nothing of the first one is left then, so the next one neither waits for it nor is refused.
@Test(.timeLimit(.minutes(1)))
func aCheckCanStartAndEndWhileTheEndOfTheLastOneIsHandled() async throws {
    let check = try await Check()
    let ends = CheckEnds()
    check.events.setAction { [checks = check.checks, events = check.events] event in
        guard case .over = event else { return }
        events.setAction(nil)
        await ends.append(checks.run(ScheduledRescan(), isAutomatic: true))
    }
    #expect(isGotThrough(await check.start().value))
    #expect(await ends.all.map(isGotThrough) == [true])
    #expect(check.events.received == [
        .started(isAutomatic: false), .ended(.gotThrough), try check.foundEverywhere(), .over(.gotThrough),
        .started(isAutomatic: true), .ended(.gotThrough), .found([]), .over(.gotThrough),
    ])
    #expect(check.checks.status == .idle)
}

// MARK: - Making way

/// However long the work takes. The NAS still reads a file for the check meanwhile, but
/// nobody waits for that.
@Test(.timeLimit(.minutes(1)), arguments: [ChangeChecks.Work.openedFolder, .usersIndexJob])
func aCheckMakesWayAtOnceAndGoesOnWithTheRest(_ kind: ChangeChecks.Work) async throws {
    let check = try await Check()
    let running = try await check.start(holding: "b.jpg")
    let work = OngoingWork(kind, check.checks)
    try await work.waitUntilStarted()
    #expect(work.statusAtStart == .waiting)
    check.files.release()
    for number in 1...12 {
        try await check.pauses.waitForPause(number)
        check.pauses.endNext()
    }
    try await check.pauses.waitForPause(13)
    #expect(check.files.readNames == ["a.jpg", "b.jpg"])
    #expect(try check.library.savedTime == nil)

    await work.end()
    // One pause without a click is enough.
    check.pauses.endNext()
    #expect(isGotThrough(await running.value))
    #expect(check.pauses.startedCount == 13)
    // `A` was done, so it isn't checked again.
    #expect(check.listedFolders == ["A", "B", "B", "C"])
    #expect(check.files.readNames == ["a.jpg", "b.jpg", "b.jpg", "c.jpg"])
    #expect(try check.library.savedTime == check.library.clock.nowMilliseconds())
}

@Test(.timeLimit(.minutes(1)))
func foldersThatWereCheckedLongestAgoComeFirst() async throws {
    let check = try await Check()
    let database = check.library.catalog.database
    for (time, name) in ["C", "A", "B"].enumerated() {
        let id = try check.folderID(name)
        _ = try database.markFolderStale(folderID: id)
        _ = try database.markFolderIndexed(folderID: id, checkedAt: Int64(time + 1))
    }
    #expect(isGotThrough(await check.start().value))
    #expect(check.listedFolders == ["C", "A", "B"])
}

/// The file it was reading counts, although it is read again.
@Test(.timeLimit(.minutes(1)))
func theHashingLimitCoversAllPartsOfACheck() async throws {
    let check = try await Check(hashingLimit: 3)
    let running = try await check.start(holding: "b.jpg")
    await check.checks.during(.openedFolder) {}
    check.files.release()
    check.pauses.endNext()
    #expect(isGotThrough(await running.value))
    #expect(check.files.readNames == ["a.jpg", "b.jpg", "b.jpg"])
    // The rest is due soon.
    #expect(try await check.library.runDueCheck(check.checks)?.hashed == ["c.jpg"])
    #expect(await check.checks.dueCheck() == nil)
}

/// Every pause has a click in it.
@Test(.timeLimit(.minutes(1)))
func aCheckWaitsForABurstOfClicksButNotForever() async throws {
    let check = try await Check()
    let running = try await check.startAndMakeWay()
    for number in 1...10 {
        try await check.pauses.waitForPause(number)
        #expect(check.files.readNames.isEmpty)
        await check.checks.during(.openedFolder) {}
        check.pauses.endNext()
    }
    #expect(isGotThrough(await running.value))
    #expect(check.pauses.startedCount == 10)
    #expect(check.files.readNames == ["a.jpg", "b.jpg", "c.jpg"])
}

/// The last folder takes long to check. That uses up no more patience.
@Test(.timeLimit(.minutes(1)))
func afterManyClicksACheckGoesOnOnceTheLastFolderIsDone() async throws {
    let check = try await Check()
    let running = try await check.startAndMakeWay()
    for number in 1...8 {
        try await check.pauses.waitForPause(number)
        await check.checks.during(.openedFolder) {}
        check.pauses.endNext()
    }
    try await check.pauses.waitForPause(9)
    let work = OngoingWork(.openedFolder, check.checks)
    try await work.waitUntilStarted()
    for number in 9...11 {
        try await check.pauses.waitForPause(number)
        check.pauses.endNext()
    }
    try await check.pauses.waitForPause(12)
    #expect(check.files.readNames.isEmpty)
    // A click in this pause doesn't make it wait again.
    await check.checks.during(.openedFolder) {}
    await work.end()
    check.pauses.endNext()
    #expect(isGotThrough(await running.value))
    #expect(check.pauses.startedCount == 12)
}

@Test(.timeLimit(.minutes(1)), arguments: ChangeChecks.Work.allCases)
func aCheckThatWaitsDoesNotGoOnNextToOtherWork(_ kind: ChangeChecks.Work) async throws {
    let check = try await Check()
    let running = try await check.startAndMakeWay()
    let work = OngoingWork(kind, check.checks)
    try await work.waitUntilStarted()
    for number in 1...12 {
        try await check.pauses.waitForPause(number)
        check.pauses.endNext()
    }
    try await check.pauses.waitForPause(13)
    #expect(check.files.readNames.isEmpty)
    await work.end()
    check.pauses.endNext()
    #expect(isGotThrough(await running.value))
}

/// Showing what was found takes a moment, and the pause is over by then.
@Test(.timeLimit(.minutes(1)), arguments: ChangeChecks.Work.allCases)
func workThatStartsWhileChangesAreShownComesFirst(_ kind: ChangeChecks.Work) async throws {
    let check = try await Check()
    check.library.nas.addFile("Library/A/new.jpg")
    let running = try await check.start(holding: "b.jpg")
    await check.checks.during(.openedFolder) {}
    check.files.release()
    let work = Slot()
    check.events.setAction { [checks = check.checks] event in
        guard case .found = event else { return }
        await work.start(kind, checks)
    }
    for number in 1...3 {
        try await check.pauses.waitForPause(number)
        check.pauses.endNext()
    }
    try await check.pauses.waitForPause(4)
    #expect(check.files.readNames == ["a.jpg", "new.jpg", "b.jpg"])

    check.events.setAction(nil)
    await work.end()
    (1...2).forEach { _ in check.pauses.endNext() }
    #expect(isGotThrough(await running.value))
}

@Test(.timeLimit(.minutes(1)))
func anAutomaticIndexJobDoesNotInterruptACheck() async throws {
    let check = try await Check()
    let running = try await check.start(holding: "a.jpg")
    let result = await check.checks.during(.automaticIndexJob) { true }
    #expect(result == nil)
    check.files.release()
    #expect(isGotThrough(await running.value))
    #expect(check.pauses.startedCount == 0)
    #expect(await check.checks.during(.automaticIndexJob) { true } == true)
}

@Test(.timeLimit(.minutes(1)))
func aCheckGoesOnWhileFoldersAreChosen() async throws {
    let check = try await Check()
    let running = try await check.start(holding: "a.jpg")
    let choosing = OngoingWork(.choosingFolders, check.checks)
    try await choosing.waitUntilStarted()
    #expect(check.checks.status == .running)
    check.files.release()
    #expect(isGotThrough(await running.value))
    #expect(check.pauses.startedCount == 0)
    await choosing.end()
}

// MARK: - Telling what was found

/// An index job doesn't hold it up.
@Test(.timeLimit(.minutes(1)), arguments: [ChangeChecks.Work.openedFolder, .usersIndexJob])
func whatACheckFoundIsToldAfterTheOpenedFolder(_ kind: ChangeChecks.Work) async throws {
    let check = try await Check()
    check.library.nas.addFile("Library/A/new.jpg")
    let running = try await check.start(holding: "b.jpg")
    let work = OngoingWork(kind, check.checks)
    try await work.waitUntilStarted()
    check.files.release()
    check.pauses.endNext()
    try await check.pauses.waitForPause(2)
    // It was reading `B`, so that may have changed too.
    let found = CheckEvents.Kind.found([try check.folderID("A"), try check.folderID("B")])
    #expect(check.events.received == [.started(isAutomatic: false)] + (kind == .openedFolder ? [] : [found]))

    await work.end()
    check.pauses.endNext()
    #expect(isGotThrough(await running.value))
    #expect(check.events.received == [
        .started(isAutomatic: false), found, .ended(.gotThrough),
        .found([try check.folderID("B"), try check.folderID("C")]), .over(.gotThrough),
    ])
}

/// An earlier check was cut off before it compared a moved photo. The next one
/// recognizes it first, and then hashes for a long time. Showing the photo can take long
/// too, or open a folder.
@Test(.timeLimit(.minutes(1)))
func whatIsRecognizedAtTheStartIsToldAtOnceAndHoldsNothingUp() async throws {
    let check = try await Check()
    #expect(isGotThrough(await check.start().value))
    let nas = check.library.nas
    nas.remove("Library/A/a.jpg")
    nas.addFile("Library/B/moved.jpg")
    nas.addFile("Library/C/new.jpg", content: "n")
    check.files.hold("new.jpg")
    let earlier = Task { await check.checks.run(ScheduledRescan(), isAutomatic: false) }
    try await check.files.waitUntilHeld()
    await check.checks.stop(.allFolders)
    check.files.release()
    #expect(isStopped(await earlier.value))
    _ = check.files.takeNames()
    let known = check.events.received.count

    let isTold = TestFlag()
    let gate = TestFlag()
    check.events.setAction { [checks = check.checks] event in
        guard case .found(let changes) = event, !changes.isEmpty else { return }
        isTold.set()
        await gate.wait()
        await checks.during(.openedFolder) {}
    }
    check.files.hold("new.jpg")
    let running = Task { await check.checks.run(ScheduledRescan(), isAutomatic: false) }
    await isTold.wait()
    try await check.files.waitUntilHeld()
    let moved = Set([try check.folderID("A"), try check.folderID("B")])
    #expect(check.events.received.dropFirst(known) == [.started(isAutomatic: false), .found(moved)])
    // The opened folder doesn't wait either.
    await check.checks.during(.openedFolder) {}
    gate.set()
    check.files.release()
    // The folder that opens for each event makes the check wait again.
    (1...20).forEach { _ in check.pauses.endNext() }
    #expect(isGotThrough(await running.value))
}

// MARK: - Ending

private enum Moment: CaseIterable, Sendable {
    case whileItRuns, whileItWaits
}

@Test(.timeLimit(.minutes(1)), arguments: Moment.allCases)
private func aStoppedCheckTellsWhatItFoundAndNoneIsDueForADay(_ moment: Moment) async throws {
    let check = try await Check()
    let library = check.library
    library.nas.addFile("Library/A/new.jpg")
    let running = try await check.start(holding: "b.jpg")
    if moment == .whileItWaits {
        await check.checks.during(.openedFolder) {}
        try await check.pauses.waitForPause(1)
    }
    // Although the file is still being read.
    await check.checks.stop(.allFolders)
    #expect(check.checks.status == .idle)
    #expect(isStopped(await running.value))
    check.files.release()
    // It was reading `B`, so that may have changed too.
    let found = CheckEvents.Kind.found([try check.folderID("A"), try check.folderID("B")])
    #expect(check.events.received == [
        .started(isAutomatic: false), .ended(.stopped), found, .over(.stopped),
    ])
    #expect(check.files.readNames == ["a.jpg", "new.jpg", "b.jpg"])
    #expect(try library.savedTime == nil)

    library.clock.advance(by: 24 * hour - 1)
    #expect(await check.checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(await check.checks.dueCheck()?.looksForChanges == true)
}

/// The pause is over by then, so nothing else keeps it from going on.
@Test(.timeLimit(.minutes(1)))
func aCheckThatIsStoppedWhileChangesAreShownDoesNotGoOn() async throws {
    let check = try await Check()
    let running = try await check.start(holding: "a.jpg")
    await check.checks.during(.openedFolder) {}
    check.files.release()
    let isShowing = TestFlag()
    let seen = StatusLog()
    check.events.setAction { [checks = check.checks] event in
        seen.append(checks.status)
        guard case .found = event, !isShowing.hasBeenSet else { return }
        isShowing.set()
        // Stopping cancels the task that this runs in.
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
    check.pauses.endNext()
    await isShowing.wait()
    await check.checks.stop(.allFolders)
    #expect(isStopped(await running.value))
    #expect(!seen.all.contains(.running))
}

/// It has saved its time, but the window still shows what it found.
@Test(.timeLimit(.minutes(1)))
func aCheckThatIsStoppedWhenItIsNearlyOverIsStillGivenUp() async throws {
    let check = try await Check(hashingLimit: 1)
    let isEnding = TestFlag()
    check.events.setAction { event in
        guard case .ended = event else { return }
        isEnding.set()
        // Stopping cancels the task that this runs in.
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
    let running = check.start()
    await isEnding.wait()
    await check.checks.stop(.allFolders)
    #expect(isStopped(await running.value))
    // What comes last knows it.
    #expect(check.events.received == [
        .started(isAutomatic: false), .ended(.gotThrough), try check.foundEverywhere(), .over(.stopped),
    ])
    // Without Stop, the rest would be due now.
    #expect(await check.checks.dueCheck() == nil)

    // That is over for the next one.
    check.events.setAction(nil)
    #expect(isGotThrough(await check.checks.run(ScheduledRescan(), isAutomatic: false)))
}

@Test(.timeLimit(.minutes(1)))
func stoppingWithoutACheckChangesNothing() async throws {
    let check = try await Check()
    await check.checks.stop(.allFolders)
    #expect(isGotThrough(await check.start().value))
}

/// Quitting cancels the task that started it.
@Test(.timeLimit(.minutes(1)), arguments: Moment.allCases)
private func aCheckThatIQuitDuringEndsButIsNotGivenUp(_ moment: Moment) async throws {
    let check = try await Check()
    let before = try check.library.folder("B")
    let running = try await check.start(holding: "b.jpg")
    if moment == .whileItWaits {
        await check.checks.during(.openedFolder) {}
        try await check.pauses.waitForPause(1)
    }
    running.cancel()
    #expect(isStopped(await running.value))
    check.files.release()
    #expect(check.checks.status == .idle)
    #expect(try check.library.savedTime == nil)
    #expect(await check.checks.dueCheck()?.looksForChanges == true)
    let events = check.events.received
    #expect(events.last == .over(.stopped))
    #expect(events.count { $0 == .over(.stopped) } == 1)
    // The folder stays as it was, and hashes that were made are kept.
    #expect(try check.library.folder("A").indexState == .indexed)
    #expect(try check.library.folder("B") == before)
    let items = try check.library.catalog.database.mediaItems(inFolder: check.folderID("A"))
    #expect(items.map { $0.contentFingerprint != nil } == [true])

    #expect(isGotThrough(await check.start().value))
    #expect(check.events.received.dropFirst(events.count) == [
        .started(isAutomatic: false), .ended(.gotThrough),
        .found([try check.folderID("B"), try check.folderID("C")]), .over(.gotThrough),
    ])
}

/// The volume can also be gone completely, and not only stop answering.
@Test(.timeLimit(.minutes(1)), arguments: [true, false])
func aCheckThatLosesTheVolumeWhileItWaitsEndsAndIsDueSoon(isMounted: Bool) async throws {
    let check = try await Check()
    let running = try await check.startAndMakeWay()
    check.library.nas.setConnected(false)
    check.library.nas.setMounted(isMounted)
    check.pauses.endNext()
    #expect(isLostVolume(await running.value))
    let found = CheckEvents.Kind.found([try check.folderID("A")])
    #expect(check.events.received == [
        .started(isAutomatic: false), found, .ended(.lostVolume), .over(.lostVolume),
    ])
    #expect(try check.library.savedTime == nil)
    #expect(await check.checks.dueCheck()?.looksForChanges == true)
}

/// Trying again every few minutes would only repeat the message.
@Test(.timeLimit(.minutes(1)))
func aCheckThatFailsForAnotherReasonIsTriedAgainADayLater() async throws {
    let check = try await Check()
    check.library.catalog.writer.setMediaFailure(.storageFailure)
    guard case .failed(let error) = await check.start().value else {
        Issue.record("The check didn't fail")
        return
    }
    #expect(error as? CatalogError == .storageFailure)
    #expect(check.events.received == [.started(isAutomatic: false), .ended(.failed), .over(.failed)])
    #expect(try check.library.savedTime == nil)
    check.library.clock.advance(by: 24 * hour - 1)
    #expect(await check.checks.dueCheck() == nil)
    check.library.clock.advance(by: 1)
    #expect(await check.checks.dueCheck() != nil)
}

/// It has checked everything else, so only the videos wait for the next day.
@Test(.timeLimit(.minutes(1)))
func aCheckWithoutFFprobeSaysSoAtItsEnd() async throws {
    let check = try await Check()
    let nas = check.library.nas
    nas.setVideoError(.toolUnavailable)
    nas.addFile("Library/A/v.mov")
    nas.addFile("Library/C/v.mov")
    // Making way in between doesn't make it another check.
    let running = try await check.start(holding: "b.jpg")
    await check.checks.during(.openedFolder) {}
    check.files.release()
    check.pauses.endNext()
    guard case .failed(let error) = await running.value else {
        Issue.record("The check didn't say that ffprobe is missing")
        return
    }
    #expect(error as? IndexingError == .imageDecoderUnavailable)
    #expect(nas.takeVideoReads().paths == ["Library/A/v.mov"])
    let found = check.events.received.compactMap { if case .found(let folderIDs) = $0 { folderIDs } else { nil } }
    // `B` too, because the check made way while it read that one.
    #expect(try found.reduce(into: []) { $0.formUnion($1) } == Set(["A", "B", "C"].map(check.folderID)))
    #expect(check.events.received.suffix(2) == [.ended(.failed), .over(.failed)])
    #expect(check.events.received.count { $0 == .ended(.failed) || $0 == .over(.failed) } == 2)

    #expect(try check.library.savedTime == CheckedLibrary.startTime + 2)
    check.library.clock.advance(by: 24 * hour - 1)
    #expect(await check.checks.dueCheck() == nil)
    check.library.clock.advance(by: 1)
    nas.setVideoError(nil)
    #expect(isGotThrough(await check.start().value))
    #expect(nas.takeVideoReads().paths == ["Library/A/v.mov", "Library/C/v.mov"])
}

/// The rest of the photos get their fingerprints as soon as with ffprobe. That needs no ffprobe.
@Test(.timeLimit(.minutes(1)))
func aCheckWithoutFFprobeThatReachedItsLimitIsContinuedSoon() async throws {
    let check = try await Check(hashingLimit: 3)
    check.library.nas.setVideoError(.toolUnavailable)
    check.library.nas.addFile("Library/A/v.mov")
    guard case .failed = await check.start().value else {
        Issue.record("The check didn't say that ffprobe is missing")
        return
    }
    #expect(check.files.takeNames() == ["a.jpg", "v.mov", "b.jpg"])
    #expect(isGotThrough(await check.start().value))
    #expect(check.files.takeNames() == ["c.jpg"])
    #expect(await check.checks.dueCheck() == nil)
}

// MARK: - Only reading photos

/// The library after a check of all folders, with the new folder `New` an hour later.
private func makeNewPhotos() async throws -> (CheckedLibrary, ChangeChecks) {
    let library = try await CheckedLibrary()
    let checks = library.open()
    try await library.runDueCheck(checks)
    library.clock.advance(by: hour)
    try await library.index("New", ["1.jpg", "2.jpg"])
    _ = library.files.takeNames()
    return (library, checks)
}

@Test(.timeLimit(.minutes(1)), arguments: [ChangeChecks.Work.openedFolder, .usersIndexJob, .automaticIndexJob])
func readingPhotosMakesWayAndGoesOn(_ kind: ChangeChecks.Work) async throws {
    let (library, checks) = try await makeNewPhotos()
    let listed = library.nas.listings.count
    let running = try await startReading(library, checks, holding: "2.jpg")
    #expect(await checks.during(kind) { true } == true)
    library.files.release()
    library.pauses.endNext()
    #expect(isGotThrough(await running.value))
    #expect(library.files.readNames == ["1.jpg", "2.jpg", "2.jpg"])
    #expect(library.listedFolders(after: listed).isEmpty)
    // It isn't the daily check.
    #expect(try library.savedTime == CheckedLibrary.startTime)
    #expect(await checks.dueCheck() == nil)
}

/// Starts the check that is due, and returns while it reads this file.
private func startReading(
    _ library: CheckedLibrary, _ checks: ChangeChecks, holding name: String
) async throws -> Task<ChangeChecks.End?, Never> {
    library.files.hold(name)
    let due = try #require(await checks.dueCheck())
    #expect(!due.looksForChanges)
    let running = Task { await checks.run(due, isAutomatic: true) }
    try await library.files.waitUntilHeld()
    return running
}

/// Reading can take hours, and nobody has asked for it. That goes on afterwards.
@Test(.timeLimit(.minutes(1)), arguments: Moment.allCases)
private func myCheckStartsAtOnceWhilePhotosAreOnlyRead(_ moment: Moment) async throws {
    let (library, checks) = try await makeNewPhotos()
    let reading = try await startReading(library, checks, holding: "2.jpg")
    if moment == .whileItWaits {
        await checks.during(.openedFolder) {}
        try await library.pauses.waitForPause(1)
    }
    let listed = library.nas.listings.count
    let isOver = TestFlag()
    let mine = Task {
        defer { isOver.set() }
        return await checks.runForUser()
    }
    // Although the file is still being read.
    try await waitUntil { library.events.received.last == .started(isAutomatic: false) || isOver.hasBeenSet }
    library.files.release()
    #expect(isGotThrough(await mine.value))
    #expect(library.listedFolders(after: listed).sorted() == ["A", "New"])
    #expect(try library.savedTime == library.clock.nowMilliseconds())
    library.pauses.endNext()
    #expect(isStopped(await reading.value))
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: ["2.jpg"]))
}

/// Otherwise my click would do nothing.
@Test(.timeLimit(.minutes(1)))
func nothingThatStartsByItselfComesBetweenReadingPhotosAndMyCheck() async throws {
    let (library, checks) = try await makeNewPhotos()
    let reading = try await startReading(library, checks, holding: "1.jpg")
    let started = StatusLog()
    library.events.setAction { [events = library.events] event in
        guard case .over = event else { return }
        events.setAction(nil)
        if await checks.run(ScheduledRescan(), isAutomatic: true) != nil { started.append(.running) }
        await checks.during(.automaticIndexJob) { started.append(.waiting) }
    }
    let mine = Task { await checks.runForUser() }
    try await waitUntil { checks.status == .idle || library.events.received.count { $0 == .started(isAutomatic: false) } == 1 }
    library.files.release()
    #expect(isGotThrough(await mine.value))
    #expect(started.all.isEmpty)
    _ = await reading.value
}

/// How reading photos ends for longer than a moment.
private enum ReadingEnd: CaseIterable {
    case iStopIt, itFails
}

/// The daily check comes when it is due all the same.
@Test(.timeLimit(.minutes(1)), arguments: ReadingEnd.allCases)
private func readingPhotosThatEndedGoesOnOnlyAfterTheNextDailyCheck(_ end: ReadingEnd) async throws {
    let (library, checks) = try await makeNewPhotos()
    let running = try await startReading(library, checks, holding: "1.jpg")
    switch end {
    case .iStopIt:
        await checks.stop(.onlyReading)
        library.files.release()
        #expect(isStopped(await running.value))
    case .itFails:
        library.catalog.writer.setMediaFailure(.storageFailure)
        library.files.release()
        guard case .failed = await running.value else {
            Issue.record("Reading didn't fail")
            return
        }
        library.catalog.writer.setMediaFailure(nil)
    }
    #expect(await library.open().dueCheck()?.looksForChanges == false, "after reopening chidori")
    library.clock.advance(by: 23 * hour - 1)
    #expect(await checks.dueCheck() == nil)
    library.clock.advance(by: 1)
    #expect(try await library.runDueCheck(checks)?.folders.sorted() == ["A", "New"])
    #expect(try await library.runDueCheck(checks) == FinishedCheck(folders: [], hashed: ["1.jpg", "2.jpg"]))
}

/// The daily check can have taken its place a moment ago.
@Test(.timeLimit(.minutes(1)))
func stoppingTheReadingLeavesACheckOfFoldersAlone() async throws {
    let check = try await Check()
    let running = try await check.start(holding: "a.jpg")
    await check.checks.stop(.onlyReading)
    #expect(check.checks.status == .running)
    check.files.release()
    #expect(isGotThrough(await running.value))
}

// MARK: - Helpers

/// Work that is started while an event is handled.
private actor Slot {
    private var work: OngoingWork?

    /// Returns once it has started. Only the first call counts.
    func start(_ kind: ChangeChecks.Work, _ checks: ChangeChecks) async {
        guard work == nil else { return }
        let new = OngoingWork(kind, checks)
        work = new
        do {
            try await new.waitUntilStarted()
        } catch {
            Issue.record("The work didn't start")
        }
    }

    func end() async {
        await work?.end()
    }
}

private actor CheckEnds {
    private(set) var all: [ChangeChecks.End?] = []

    func append(_ end: ChangeChecks.End?) {
        all.append(end)
    }
}

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ChangeChecks.Status] = []

    var all: [ChangeChecks.Status] { lock.withLock { values } }

    func append(_ status: ChangeChecks.Status) {
        lock.withLock { values.append(status) }
    }
}

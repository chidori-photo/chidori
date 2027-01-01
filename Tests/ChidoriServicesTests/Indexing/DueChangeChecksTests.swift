// Covers when checks start by themselves in features/app/scheduled-rescans.feature.
// `ChangeChecksTests` has the rules for which one is due, and `RunningChangeChecksTests`
// those for running one.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
@testable import ChidoriServices

private let startTime = CheckedLibrary.startTime

/// chidori while it looks from time to time whether a check is due. A class, so that a
/// test that fails ends that as well.
private final class DueLoop: Sendable {
    let library: CheckedLibrary
    let checks: ChangeChecks
    let pauses = CheckPauses()
    let isCatalogOpen = Mutex(true)
    /// What the window answers when a check is due. The check waits for it.
    let canStart = Mutex<@Sendable () async -> Bool>({ true })
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(hashingLimit: Int = 50_000) async throws {
        library = try await CheckedLibrary()
        checks = library.open(hashingLimit: hashingLimit)
        task.withLock {
            $0 = Task { [weak self, pauses] in
                await ChangeChecks.runWhenDue(
                    { [weak self] in self?.openChecks },
                    if: { [weak self] in await self?.canStart.withLock { $0 }() ?? false },
                    pause: { try await pauses.pause($0) })
            }
        }
    }

    private var openChecks: ChangeChecks? { isCatalogOpen.withLock { $0 } ? checks : nil }

    /// Ends the pause, and returns once the next one starts.
    func look() async throws {
        let next = max(pauses.startedCount, 1) + 1
        pauses.endNext()
        try await pauses.waitForPause(next)
    }

    /// Like closing the window. Returns once everything has ended.
    func close() async {
        let task = task.withLock { $0 }
        task?.cancel()
        await task?.value
    }

    deinit {
        task.withLock { $0?.cancel() }
    }
}

@Test(.timeLimit(.minutes(1)))
func aDueCheckStarts30SecondsAfterTheLaunchOrWithALookEvery5Minutes() async throws {
    let loop = try await DueLoop()
    try await loop.pauses.waitForPause(1)
    #expect(loop.library.events.received.isEmpty)
    try await loop.look()
    func events(found: Set<Int64>) -> [CheckEvents.Kind] {
        [.started(isAutomatic: true), .ended(.gotThrough), .found(found), .over(.gotThrough)]
    }
    let first = events(found: [try loop.library.folder("A").id])
    #expect(loop.library.events.received == first)
    #expect(try loop.library.savedTime == startTime)

    try await loop.look()
    #expect(loop.library.events.received == first, "none is due")
    loop.library.clock.advance(by: 24 * 60 * 60 * 1_000)
    try await loop.look()
    #expect(loop.library.events.received == first + events(found: []))
    #expect(loop.pauses.lengths == [.seconds(30)] + Array(repeating: .seconds(5 * 60), count: 3))
    await loop.close()
}

/// It doesn't wait until all photos are read, or for another look.
@Test(.timeLimit(.minutes(1)))
func theDailyCheckStartsWhenItIsDueAlsoWhilePhotosAreOnlyRead() async throws {
    let loop = try await DueLoop()
    let library = loop.library
    try await loop.look()
    let hour: Int64 = 60 * 60 * 1_000
    library.clock.advance(by: hour)
    try await library.index("New", ["1.jpg", "2.jpg"])
    _ = library.files.takeNames()
    library.files.hold("1.jpg")
    loop.pauses.endNext()
    try await library.files.waitUntilHeld()
    library.clock.advance(by: 23 * hour)
    library.files.release()
    try await loop.pauses.waitForPause(3)
    #expect(library.files.takeNames() == ["1.jpg"])
    #expect(try library.savedTime == startTime + 24 * hour)
    try await loop.look()
    #expect(library.files.takeNames() == ["2.jpg"])
    await loop.close()
}

private let longPause = Duration.seconds(5 * 60)

/// Opens a library with five new photos, of which one check may read two, and lets it read those.
private func readTheFirstNewPhotos() async throws -> DueLoop {
    let loop = try await DueLoop(hashingLimit: 2)
    try await loop.look()
    #expect(loop.pauses.lengths.last == longPause)
    loop.library.clock.advance(by: 60 * 60 * 1_000)
    try await loop.library.index("New", (1...5).map { "\($0).jpg" })
    _ = loop.library.files.takeNames()
    try await loop.look()
    #expect(loop.library.files.takeNames().sorted() == ["1.jpg", "2.jpg"])
    return loop
}

/// A pause of minutes after each 50,000 photos made reading millions take days longer (issue #1053).
@Test(.timeLimit(.minutes(1)))
func readingPhotosGoesOnAMomentAfterItReachedTheHashingLimit() async throws {
    let loop = try await readTheFirstNewPhotos()
    #expect(loop.pauses.lengths.last == ChangeChecks.pauseLength)
    try await loop.look()
    #expect(loop.library.files.takeNames().sorted() == ["3.jpg", "4.jpg"])
    #expect(loop.pauses.lengths.last == ChangeChecks.pauseLength)
    try await loop.look()
    #expect(loop.library.files.takeNames() == ["5.jpg"])
    #expect(loop.pauses.lengths.last == longPause, "nothing is left")
    await loop.close()
}

/// The window can still show the button for a moment after the reading reached its limit.
@Test(.timeLimit(.minutes(1)))
func stoppingTheReadingRightAfterItReachedTheHashingLimitHolds() async throws {
    let loop = try await readTheFirstNewPhotos()
    await loop.checks.stop(.onlyReading)
    try await loop.look()
    #expect(loop.library.files.takeNames().isEmpty)
    #expect(loop.pauses.lengths.last == longPause)

    loop.library.clock.advance(by: 4 * 60 * 60 * 1_000)
    try await loop.look()
    try await loop.look()
    #expect(loop.library.files.takeNames().sorted() == ["3.jpg", "4.jpg"], "after the next check of all folders")
    await loop.close()
}

/// The click was about a check that is over.
@Test(.timeLimit(.minutes(1)))
func stoppingACheckOfFoldersTooLateDoesNotStopTheReading() async throws {
    let loop = try await readTheFirstNewPhotos()
    await loop.checks.stop(.allFolders)
    try await loop.look()
    #expect(loop.library.files.takeNames().sorted() == ["3.jpg", "4.jpg"])
    await loop.close()
}

/// What one part of the reading reached says nothing about how the next one ended.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func readingThatEndedEarlyIsLookedAtMinutesLater(byOutage: Bool) async throws {
    let loop = try await readTheFirstNewPhotos()
    let pauses = loop.pauses.startedCount
    loop.library.files.hold("3.jpg")
    loop.pauses.endNext()
    try await loop.library.files.waitUntilHeld()
    if byOutage {
        loop.library.nas.setMounted(false)
        loop.library.files.setUnreadable(["3.jpg", "4.jpg"])
        loop.library.files.release()
    } else {
        await loop.checks.stop(.onlyReading)
        loop.library.files.release()
    }
    try await loop.pauses.waitForPause(pauses + 1)
    #expect(loop.library.events.received.last == .over(byOutage ? .lostVolume : .stopped))
    #expect(loop.pauses.lengths.last == longPause)
    await loop.close()
}

@Test(.timeLimit(.minutes(1)))
func aCatalogThatIsNotOpenYetIsLookedAtLater() async throws {
    let loop = try await DueLoop()
    loop.isCatalogOpen.withLock { $0 = false }
    try await loop.look()
    #expect(loop.library.events.received.isEmpty)
    loop.isCatalogOpen.withLock { $0 = true }
    try await loop.look()
    #expect(try loop.library.savedTime == startTime)
    await loop.close()
}

/// Also if the work starts at the last moment, while the window is asked.
@Test(.timeLimit(.minutes(1)), arguments: ChangeChecks.Work.allCases, [false, true])
func aDueCheckWaitsForAnotherLookWhileThereIsOtherWork(
    _ kind: ChangeChecks.Work, startsLate: Bool
) async throws {
    let loop = try await DueLoop()
    let work = LateWork()
    let start: @Sendable () async -> Bool = { [checks = loop.checks] in await work.start(kind, checks) }
    if startsLate {
        loop.canStart.withLock { $0 = start }
    } else {
        _ = await start()
    }
    try await loop.look()
    #expect(loop.library.events.received.isEmpty)

    await work.work?.end()
    loop.canStart.withLock { $0 = { true } }
    try await loop.look()
    #expect(try loop.library.savedTime == startTime)
    await loop.close()
}

/// The window looks for the volume then, which would be too much every five minutes.
@Test(.timeLimit(.minutes(1)))
func theWindowIsAskedOnlyIfACheckIsDueAndCanPutItOff() async throws {
    let loop = try await DueLoop()
    let window = Window()
    loop.canStart.withLock { $0 = { window.ask() } }
    try await loop.look()
    try await loop.look()
    #expect(window.questions == 2)
    #expect(loop.library.events.received.isEmpty)

    window.allow()
    try await loop.look()
    #expect(try loop.library.savedTime == startTime)
    try await loop.look()
    #expect(window.questions == 3)
    await loop.close()
}

@Test(.timeLimit(.minutes(1)))
func closingTheWindowEndsTheCheckThatIsRunning() async throws {
    let loop = try await DueLoop()
    loop.library.files.hold("a.jpg")
    loop.pauses.endNext()
    try await loop.library.files.waitUntilHeld()
    #expect(loop.checks.status == .running)
    // It ends although the NAS doesn't answer.
    await loop.close()
    #expect(loop.checks.status == .idle)
    #expect(loop.library.events.received.last == .over(.stopped))
    #expect(loop.pauses.lengths == [.seconds(30), .seconds(5 * 60)])
    #expect(try loop.library.savedTime == nil)
    loop.library.files.release()
}

/// Looking for a volume that was away can take long.
@Test(.timeLimit(.minutes(1)))
func closingTheWindowWhileItIsAskedStartsNoCheck() async throws {
    let loop = try await DueLoop()
    let window = Window()
    loop.canStart.withLock {
        $0 = {
            _ = window.ask()
            // Closing cancels the task that this runs in, where a sleep returns at once.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
            }
            return true
        }
    }
    loop.pauses.endNext()
    try await waitUntil { window.questions == 1 }
    await loop.close()
    #expect(loop.library.events.received.isEmpty)
    #expect(loop.checks.status == .idle)
}

private actor LateWork {
    private(set) var work: OngoingWork?

    func start(_ kind: ChangeChecks.Work, _ checks: ChangeChecks) async -> Bool {
        let work = OngoingWork(kind, checks)
        self.work = work
        try? await work.waitUntilStarted()
        return true
    }
}

/// Counts how often it is asked whether a check can start.
private final class Window: Sendable {
    private let state = Mutex((questions: 0, isAllowed: false))

    var questions: Int { state.withLock { $0.questions } }

    func allow() {
        state.withLock { $0.isAllowed = true }
    }

    func ask() -> Bool {
        state.withLock {
            $0.questions += 1
            return $0.isAllowed
        }
    }
}

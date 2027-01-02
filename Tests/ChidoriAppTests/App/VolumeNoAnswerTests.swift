// Covers features/indexing/volume-no-answer.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let noAnswerText = "Volume doesn't answer. chidori tries again by itself."
private let noAnswerTitle = "Volume doesn't answer"

/// An open folder with 100 photos in a grid, on a NAS that can stop answering.
@MainActor
private struct SilentLibrary {
    let nas = UnsteadyNAS()
    let monitor = FakeVolumeMonitor()
    let pauses = ManualPauses()
    /// The pauses before chidori looks whether a scheduled check is due.
    let looks = ManualPauses()
    let clock = FakeClock()
    let fileSystem: FakeFileSystem
    let directory: URL
    let model: AppModel
    let grid: SmallGrid

    init(
        failing errors: [String: ImageDecodingError] = [:], checksWhenDue: Bool = false,
        holdingChecks gate: AppTestGate? = nil
    ) async throws {
        for (name, error) in errors {
            nas.fail(name, with: error)
        }
        directory = try makeTemporaryDirectory()
        let names = (0..<100).map { String(format: "%03d.jpg", $0) }
        fileSystem = FakeFileSystem(["/Volumes/Test/Library": names.map { LargeFolder.file($0) }])
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: nas.mountResolver,
            connection: nas,
            volumeMonitor: monitor,
            clock: clock,
            thumbnailGenerator: nas
        )
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        nas.hold(with: gate)
        let (pauses, looks) = (pauses, looks)
        model = AppModel(
            openEnvironment: { environment }, scheduledRescansEnabled: checksWhenDue,
            pauseBeforeDueCheck: { try await looks.pause(for: $0) },
            pauseBetweenConnectionChecks: { try await pauses.pause(for: $0) })
        await model.start()
        grid = SmallGrid(model: model)
        grid.update()
        await waitUntilShownSettled()
    }

    func remove() {
        grid.coordinator.tearDown()
        try? FileManager.default.removeItem(at: directory)
    }

    func waitUntilShownSettled() async {
        await waitUntil {
            grid.update()
            return !grid.shownItemIDs.isEmpty && grid.shownItemIDs.allSatisfy { isSettled($0) }
        }
    }

    private func isSettled(_ id: Int64) -> Bool {
        switch model.thumbnails[id] {
        case .loaded?, .unavailable?: true
        case .loading?, nil: false
        }
    }

    var showsAllThumbnails: Bool {
        grid.shownItemIDs.allSatisfy { if case .loaded? = model.thumbnails[$0] { true } else { false } }
    }

    /// Scrolls to photos that haven't been asked for yet, and waits for them to load or fail.
    func scroll(to offset: Double) async {
        grid.scroll(toOffset: offset)
        await waitUntilShownSettled()
    }

    var shownFailures: Set<String> {
        Set(grid.shownItemIDs.compactMap { model.thumbnails.failures[$0].map { "\($0)" } })
    }

    /// Lets the NAS stop answering, and waits for the first connection check to fail.
    func stopAnswering() async {
        nas.setAnswers(false)
        grid.scroll(toOffset: 2_000)
        await waitUntilShownSettled()
        await waitUntil { pauses.startedCount >= 1 }
    }

    /// Lets the NAS stop answering, and holds the connection check that this leads to.
    func holdCheck(with gate: AppTestGate) async throws {
        nas.hold(with: gate)
        nas.setAnswers(false)
        grid.scroll(toOffset: 2_000)
        await waitUntil { gate.isBlocking }
    }

    /// Ends the pause, and waits until the check after it has led to the next one.
    func checkAgain() async {
        let started = pauses.startedCount
        pauses.end()
        await waitUntil { pauses.startedCount == started + 1 }
    }

    /// Unmounts the volume, if it isn't yet, and expects one connection check after it is
    /// mounted again.
    func unmountAndMountAgain(sourceLocation: SourceLocation = #_sourceLocation) async {
        nas.setMounted(false)
        monitor.reportChange()
        await waitUntil { model.shownVolume == .unavailable && model.recovery == nil }
        let checks = nas.checkReadCount

        nas.setAnswers(true)
        nas.setMounted(true)
        monitor.reportChange()
        await waitUntil { model.shownVolume == .available }
        await waitUntil { model.recovery == nil }

        #expect(nas.checkReadCount == checks + 1, sourceLocation: sourceLocation)
    }

    func answerAgain() async {
        nas.setAnswers(true)
        pauses.end()
        await waitUntil { model.recovery == nil }
        await waitUntilShownSettled()
    }

    func expectShown(_ title: String, message: String?, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(model.librarySubtitle == title, sourceLocation: sourceLocation)
        #expect(model.volumeMessage == message, sourceLocation: sourceLocation)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(10)))
struct VolumeNoAnswerTests {
    @Test func aNASThatStopsAnsweringIsSaidUntilItAnswersAgain() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let normal = library.model.librarySubtitle
        let checks = library.nas.checkReadCount

        await library.stopAnswering()

        library.expectShown(noAnswerTitle, message: noAnswerText)
        #expect(library.nas.checkReadCount == checks + 1)
        #expect(!library.model.canPerform(.connect))
        #expect(library.model.libraryStatus?.text.contains(noAnswerText) == true)
        #expect(library.shownFailures == ["\(ThumbnailFailure.photo(.disconnected))"])

        await library.answerAgain()

        library.expectShown(normal, message: nil)
        #expect(library.showsAllThumbnails)
        #expect(library.pauses.startedCount == 1, "no further check is planned")
        #expect(library.nas.checkReadCount == checks + 2)
    }

    @Test func aThumbnailThatTakesTooLongMeanwhileSaysThatTheNASIsAway() async throws {
        let names = Dictionary(uniqueKeysWithValues: (0..<100).map {
            (String(format: "%03d.jpg", $0), ImageDecodingError.timedOut)
        })
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()
        for (name, error) in names {
            library.nas.fail(name, with: error)
        }
        library.nas.setAnswers(true)

        // Nothing has checked since, so chidori still takes the NAS as silent.
        await library.scroll(to: 6_000)

        #expect(library.shownFailures == ["\(ThumbnailFailure.photo(.disconnected))"])
    }

    @Test func aThumbnailThatTookTooLongSaysThatTheNASIsAwayOnceTheVolumeIsUnmounted() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        for number in 0..<100 {
            library.nas.fail(String(format: "%03d.jpg", number), with: .timedOut)
        }
        // The thumbnails take too long, and the check that this leads to doesn't end yet.
        library.nas.hold(with: gate)
        library.grid.scroll(toOffset: 2_000)
        await waitUntil { gate.isBlocking }
        await library.waitUntilShownSettled()
        #expect(library.shownFailures == ["\(ThumbnailFailure.photo(.tooSlow))"])

        library.nas.setMounted(false)
        library.monitor.reportChange()
        await waitUntil { library.model.shownVolume == .unavailable }
        library.nas.hold(with: nil)
        gate.open()
        await waitUntil { library.model.recovery == nil }

        #expect(library.shownFailures == ["\(ThumbnailFailure.photo(.disconnected))"])
    }

    @Test func aSlowPhotoAloneSaysNothingAboutTheVolume() async throws {
        let gate = AppTestGate()
        defer { gate.open() }
        // Held, so that every thumbnail has ended before the check passes. Which of the two came
        // first was a matter of chance.
        let library = try await SilentLibrary(failing: ["000.jpg": .timedOut], holdingChecks: gate)
        defer { library.remove() }
        await waitUntil { gate.isBlocking }
        gate.open()

        // It is tried once more, so it can be loading at first.
        let tooSlow: Set = ["\(ThumbnailFailure.photo(.tooSlow))"]
        await waitUntil {
            // The check forgets the failure, and this grid has no SwiftUI that would ask again.
            library.grid.update()
            return library.model.recovery == nil && library.shownFailures == tooSlow
        }

        #expect(library.nas.askedNames.count { $0 == "000.jpg" } == 2)
        #expect(library.model.shownVolume == .available)
        #expect(library.model.volumeMessage == nil)
        #expect(library.pauses.startedCount == 0)
    }

    @Test func checksComeLessAndLessOften() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()
        let checks = library.nas.checkReadCount

        for _ in 1...6 {
            await library.checkAgain()
        }

        #expect(library.pauses.waits == [3, 6, 12, 24, 48, 60, 60].map { Duration.seconds($0) })
        #expect(library.nas.checkReadCount == checks + 6)
    }

    @Test func wakingWhileNothingIsWrongChecksNothing() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let checks = library.nas.checkReadCount

        library.monitor.reportWake()
        await waitUntilMainThreadIsIdle()

        #expect(library.model.recovery == nil)
        #expect(library.nas.checkReadCount == checks)
        #expect(library.pauses.startedCount == 0)
    }

    @Test func afterSleepTheNextCheckComesSoon() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()
        for _ in 1...3 {
            await library.checkAgain()
        }
        let checks = library.nas.checkReadCount

        library.monitor.reportWake()
        await waitUntil { library.pauses.startedCount == 5 }

        #expect(library.pauses.waits.last == ConnectionWatch.firstWait)
        #expect(library.nas.checkReadCount == checks, "the network gets a moment")
        library.expectShown(noAnswerTitle, message: noAnswerText)
        await library.checkAgain()
        #expect(library.pauses.waits.last == .seconds(6))
    }

    @Test func aCheckFromBeforeSleepThatFindsNoAnswerIsNotBelieved() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let normal = library.model.librarySubtitle
        let gate = AppTestGate()
        defer { gate.open() }
        library.nas.hold(with: gate)
        library.nas.setAnswers(false)
        library.grid.scroll(toOffset: 2_000)
        await waitUntil { gate.isBlocking }

        library.monitor.reportWake()
        await waitUntilMainThreadIsIdle()
        library.nas.hold(with: nil)
        gate.open()
        await waitUntil { library.pauses.startedCount == 1 }

        #expect(library.pauses.waits == [ConnectionWatch.firstWait])
        library.expectShown(normal, message: nil)
        await library.checkAgain()
        library.expectShown(noAnswerTitle, message: noAnswerText)
    }

    @Test func aCheckThatNeverEndsLeadsToNoSecondOne() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        library.nas.hold(with: gate)
        library.nas.setAnswers(false)
        library.grid.scroll(toOffset: 2_000)
        await waitUntil { gate.isBlocking }
        let checks = library.nas.checkReadCount

        await library.scroll(to: 6_000)
        library.monitor.reportWake()
        library.monitor.reportChange()
        library.clock.advance(by: 24 * 3_600_000)
        await waitUntilMainThreadIsIdle()

        #expect(library.pauses.startedCount == 0)
        #expect(library.nas.checkReadCount == checks)
        library.nas.hold(with: nil)
    }

    @Test func aNASThatAnswersNowAndThenDoesNotMakeTheMessageFlicker() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let normal = library.model.librarySubtitle
        await library.stopAnswering()
        await library.answerAgain()
        library.clock.advance(by: 30_000)

        library.nas.setAnswers(false)
        await library.scroll(to: 6_000)
        await waitUntil { library.pauses.startedCount == 2 }

        library.expectShown(normal, message: nil)
        await library.checkAgain()
        library.expectShown(noAnswerTitle, message: noAnswerText)
    }

    @Test func aMinuteAfterAnAnswerTheMessageComesAtOnce() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()
        await library.answerAgain()
        library.clock.advance(by: 60_000)

        library.nas.setAnswers(false)
        await library.scroll(to: 6_000)
        await waitUntil { library.pauses.startedCount == 2 }

        library.expectShown(noAnswerTitle, message: noAnswerText)
    }

    @Test func unmountingEndsTheChecksAndMountingChecksAtOnce() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()

        library.nas.setMounted(false)
        library.monitor.reportChange()
        await waitUntil { library.model.recovery == nil }

        #expect(library.model.shownVolume == .unavailable)
        #expect(library.model.librarySubtitle == "Volume unavailable")
        let checks = library.nas.checkReadCount
        await library.scroll(to: 6_000)
        // The failed thumbnails ask for a check, which ends without one.
        await waitUntil { library.model.recovery == nil }
        #expect(library.nas.checkReadCount == checks)
        #expect(library.pauses.startedCount == 1)

        library.nas.setAnswers(true)
        library.nas.setMounted(true)
        library.monitor.reportChange()
        await waitUntil { library.model.shownVolume == .available && library.model.recovery == nil }
        await library.waitUntilShownSettled()

        #expect(library.pauses.startedCount == 1, "the check didn't wait")
        #expect(library.showsAllThumbnails)
    }

    @Test func aStallThatOnlyAnIndexJobNoticedIsCheckedOnceTheVolumeIsMountedAgain() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        library.nas.setAnswers(false)
        library.fileSystem.setFailure(.unavailable, at: "/Volumes/Test/Library")
        await library.model.indexEverything()
        await waitUntil { library.pauses.startedCount == 1 }

        await library.unmountAndMountAgain()
    }

    @Test func aDoubtThatFindsTheVolumeUnmountedIsCheckedOnceItIsMountedAgain() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        // macOS hasn't reported it, so the check is the first to find out.
        library.nas.setMounted(false)
        library.model.suspectNAS()

        await library.unmountAndMountAgain()
    }

    @Test func aCheckThatTheVolumeGoesAwayDuringIsTheLast() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let gate = AppTestGate()
        defer { gate.open() }
        try await library.holdCheck(with: gate)
        let checks = library.nas.checkReadCount

        library.nas.setMounted(false)
        library.monitor.reportChange()
        await waitUntil { library.model.shownVolume == .unavailable }
        library.nas.hold(with: nil)
        gate.open()
        await waitUntil { library.model.recovery == nil }

        #expect(library.nas.checkReadCount == checks)
        #expect(library.pauses.startedCount == 0)
        #expect(library.model.librarySubtitle == "Volume unavailable")
    }

    @Test func aCheckFromBeforeTheVolumeCameBackIsRepeatedAtOnce() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let normal = library.model.librarySubtitle
        let gate = AppTestGate()
        defer { gate.open() }
        try await library.holdCheck(with: gate)
        let checks = library.nas.checkReadCount
        library.nas.setMounted(false)
        library.monitor.reportChange()
        await waitUntil { library.model.shownVolume == .unavailable }

        library.nas.setMounted(true)
        library.monitor.reportChange()
        await waitUntil { library.model.shownVolume == .available }
        #expect(library.nas.checkReadCount == checks, "the first one still runs")
        // The read from before fails, and the next one is answered.
        library.nas.hold(with: nil)
        library.nas.failNextCheckRead()
        library.nas.setAnswers(true)
        gate.open()
        await waitUntil { library.model.recovery == nil }
        await library.waitUntilShownSettled()

        #expect(library.nas.checkReadCount == checks + 1)
        #expect(library.pauses.startedCount == 0)
        library.expectShown(normal, message: nil)
        #expect(library.showsAllThumbnails)
    }

    @Test func aSuspicionThatTheCheckRefutesLeadsToOneCheck() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let normal = library.model.librarySubtitle
        let checks = library.nas.checkReadCount

        library.model.suspectNAS()
        await waitUntil { library.model.recovery == nil }

        #expect(library.nas.checkReadCount == checks + 1)
        #expect(library.pauses.startedCount == 0)
        library.expectShown(normal, message: nil)
    }

    @Test func noScheduledCheckStartsWhileTheVolumeDoesNotAnswer() async throws {
        let library = try await SilentLibrary(checksWhenDue: true)
        defer { library.remove() }
        await library.stopAnswering()
        let listed = library.fileSystem.listedPaths.count
        let schedule = Task { await library.model.runDueChecks() }
        defer { schedule.cancel() }
        await waitUntil { library.looks.startedCount == 1 }

        library.looks.end()
        await waitUntil { library.looks.startedCount == 2 }
        #expect(library.fileSystem.listedPaths.count == listed)

        await library.answerAgain()
        library.looks.end()
        await waitUntil { library.looks.startedCount == 3 }
        #expect(library.fileSystem.listedPaths.count > listed)
    }

    @Test func anotherVolumeDoesNotBringTheNextCheckForward() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()
        let checks = library.nas.checkReadCount

        library.monitor.reportChange()
        await waitUntilMainThreadIsIdle()
        await library.model.lookAtVolume()
        await library.model.noticeNewMount()

        #expect(library.nas.checkReadCount == checks)
        #expect(library.pauses.startedCount == 1)
    }

    @Test func aVolumeThatWasMountedAgainBetweenTwoLooksIsCheckedAtOnce() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        let normal = library.model.librarySubtitle
        await waitUntil { library.model.volume.mount != nil }
        await library.stopAnswering()

        // The check would pass now, but the next one is still waiting.
        library.nas.setAnswers(true)
        library.nas.mountAnew()
        library.monitor.reportChange()
        await waitUntil { library.model.recovery == nil }
        await library.waitUntilShownSettled()

        #expect(library.pauses.startedCount == 1)
        library.expectShown(normal, message: nil)
        #expect(library.showsAllThumbnails)
    }

    @Test func theChecksGoOnWhileTheWindowIsClosed() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()

        library.model.windowDidClose()
        await library.checkAgain()
        library.nas.setAnswers(true)
        library.pauses.end()

        await waitUntil { library.model.recovery == nil }
        #expect(library.model.shownVolume == .available)
    }

    @Test func noMessageAsksToConnectAVolumeThatIsMounted() {
        let listing = AppModel.FolderListingError(folderName: "2020", reason: .volumeDisconnected)
        let check = AppModel.RescanActionError.volumeDisconnected
        for mounted in [VolumeAvailability.available, .noAnswer] {
            #expect(listing.userMessage(volume: mounted)
                == "The volume disconnected while opening “2020”. Expand the folder again.")
            #expect(check.userMessage(volume: mounted)
                == "The volume disconnected during the check. Choose Check for Changes.")
        }
        #expect(listing.userMessage(volume: .unavailable).contains("Connect it again"))
        #expect(check.userMessage(volume: .unavailable).contains("Connect it again"))
    }

    // No thumbnail fails here, which would ask for the check too.
    @Test func aCheckForChangesThatLosesTheVolumeAsksForAConnectionCheck() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        library.nas.setAnswers(false)
        library.fileSystem.setFailure(.unavailable, at: "/Volumes/Test/Library")

        _ = await library.model.rescanIndexedFolders()
        await waitUntil { library.pauses.startedCount == 1 }

        library.expectShown(noAnswerTitle, message: noAnswerText)
    }

    @Test func aFailedIndexJobAsksForAConnectionCheck() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        library.nas.setAnswers(false)
        library.fileSystem.setFailure(.unavailable, at: "/Volumes/Test/Library")

        await library.model.indexEverything()
        await waitUntil { library.pauses.startedCount == 1 }

        library.expectShown(noAnswerTitle, message: noAnswerText)
    }
}

/// Doesn't tell where the volume is until the test opens the gate.
private struct StalledMountResolver: VolumeMountResolver {
    let gate = AppTestGate()

    func mountPath(for volume: Volume) -> String? {
        gate.blockUntilOpen()
        return "/Volumes/Test"
    }
}

/// Opening during a stall waits as long as the app does for a first answer.
@MainActor
@Test(.timeLimit(.minutes(1)))
func openingDuringAStallSaysThatTheVolumeDoesNotAnswer() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let resolver = StalledMountResolver()
    defer { resolver.gate.open() }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(["/Volumes/Test/Library": []]),
        mountResolver: resolver)
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)

    await model.start()

    #expect(model.librarySubtitle == noAnswerTitle)
    #expect(model.volumeMessage == noAnswerText)
    #expect(!model.canPerform(.connect))
    #expect(model.libraryStatus?.controls.contains(.connect) == false)
}

#if DEBUG
extension WindowTests {
    @Test func theMessageAboutAVolumeThatDoesNotAnswerHasNoButtons() async throws {
        let library = try await SilentLibrary()
        defer { library.remove() }
        await library.stopAnswering()
        let app = await HostedApp(library.model, size: NSSize(width: 1_200, height: 800))
        defer { app.closeForGood() }

        #expect(try app.controls(HostedApp.buttonRoles, inside: "Messages").isEmpty)
    }
}
#endif

/// Nobody knows whether the volume is mounted, so nothing asks to connect it.
@MainActor
@Test(.timeLimit(.minutes(1)))
func choosingFoldersDuringAStallDoesNotSayThatTheVolumeIsNotMounted() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let resolver = StalledMountResolver()
    defer { resolver.gate.open() }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(["/Volumes/Test/Library": []]),
        mountResolver: resolver)
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
    await model.start()

    await model.chooseFoldersToIndex()

    #expect(model.indexingError == nil)
    #expect(model.volumeMessage == noAnswerText)
    // A stall that nothing had noticed yet would be found this way.
    #expect(model.recovery != nil)
}

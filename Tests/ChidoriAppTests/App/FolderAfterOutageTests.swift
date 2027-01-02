// Covers what is checked after an outage in features/app/folder-open-rescans.feature, and
// opening a folder in features/indexing/volume-no-answer.feature.
import Foundation
import Synchronization
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

enum FolderOutage: CaseIterable {
    /// The volume is gone, and the window says so.
    case noticed
    /// The volume is gone, but macOS hasn't reported it.
    case unnoticed
    /// The NAS doesn't answer, but the volume stays mounted.
    case stall
}

/// A clock that can hold up whoever reads the time next.
private final class HoldingClock: CatalogClock {
    private let clock = FakeClock(1_234)
    private let gate = Mutex<AppTestGate?>(nil)

    func holdNextReading(with gate: AppTestGate) { self.gate.withLock { $0 = gate } }

    func nowMilliseconds() -> Int64 {
        let holding = gate.withLock { gate in
            defer { gate = nil }
            return gate
        }
        holding?.blockUntilOpen()
        return clock.nowMilliseconds()
    }

    func awakeTime() -> Duration { clock.awakeTime() }
    func wait(for duration: Duration) async throws { try await clock.wait(for: duration) }
}

/// chidori with two indexed folders, Photos and Other, on a NAS that can go away.
@MainActor
private struct OutageLibrary {
    static let parentPath = "/Volumes/Test/Library"
    nonisolated static let photosPath = "/Volumes/Test/Library/Photos"
    nonisolated static let otherPath = "/Volumes/Test/Library/Other"

    let nas = UnsteadyNAS()
    let monitor = FakeVolumeMonitor()
    let pauses = ManualPauses()
    /// A check of all folders that made way doesn't go on unless a test ends this.
    let continuing = ManualPauses()
    let fileSystem = FakeFileSystem([
        photosPath: [LargeFolder.file("a.jpg"), LargeFolder.file("damaged.jpg")],
        otherPath: [LargeFolder.file("o.jpg")],
    ])
    let directory: URL
    let environment: AppEnvironment
    let model: AppModel
    let photos: Folder
    let other: Folder

    init(clock: any CatalogClock = FakeClock(1_234)) async throws {
        nas.fail("damaged.jpg", with: .unreadable)
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem, mountResolver: nas.mountResolver, connection: nas, volumeMonitor: monitor,
            clock: clock, thumbnailGenerator: nas)
        try addLibraryRoot(to: environment)
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        _ = try environment.chooseIndexSubtrees.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Other")),
        ])
        _ = try await environment.indexer.runNextJob()
        let folders = try environment.catalogStore.folders()
        photos = try #require(folders.first { $0.path.displayPath == "Library/Photos" })
        other = try #require(folders.first { $0.path.displayPath == "Library/Other" })
        self.environment = environment
        let (pauses, continuing) = (pauses, continuing)
        model = AppModel(
            openEnvironment: { environment }, scheduledRescansEnabled: false,
            pauseBeforeContinuing: { try await continuing.pause(for: .zero) },
            pauseBetweenConnectionChecks: { try await pauses.pause(for: $0) })
        await model.start()
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    var availability: VolumeAvailability? { model.currentSnapshot?.volumeStatus?.availability }
    var shownNames: [String]? { model.folderContents?.items.map(\.displayName) }

    func begin(_ outage: FolderOutage) async {
        switch outage {
        case .noticed:
            nas.setMounted(false)
            monitor.reportChange()
            await waitUntil { availability == .unavailable }
        case .unnoticed:
            nas.setMounted(false)
        case .stall:
            nas.setAnswers(false)
            for path in [Self.photosPath, Self.otherPath] {
                fileSystem.setFailure(.unavailable, at: path)
            }
        }
    }

    /// Ends it, and waits until chidori has made up for it.
    func end(_ outage: FolderOutage) async throws {
        switch outage {
        case .noticed, .unnoticed:
            // A connection check has found out by now, or macOS has reported it.
            await waitUntil { availability == .unavailable }
            nas.setMounted(true)
            monitor.reportChange()
            await waitUntil { availability == .available }
        case .stall:
            try #require(model.recovery != nil)
            await waitUntil { pauses.startedCount > 0 }
            answerAndCheck()
        }
        await waitUntil { model.recovery == nil }
    }

    /// Ends a stall and starts the next connection check, without waiting for what follows.
    func answerAndCheck() {
        nas.setAnswers(true)
        for path in [Self.photosPath, Self.otherPath] {
            fileSystem.setFailure(nil, at: path)
        }
        pauses.end()
    }
}

@MainActor
@Suite(.timeLimit(.minutes(10)))
struct FolderAfterOutageTests {
    @Test(arguments: FolderOutage.allCases)
    func theOpenFolderIsCheckedOnceTheNASIsBack(outage: FolderOutage) async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        library.fileSystem.setListing(
            ["a.jpg", "damaged.jpg", "new.jpg"].map { LargeFolder.file($0) }, at: OutageLibrary.photosPath)
        await library.begin(outage)
        await model.selectFolder(library.photos.id)
        #expect(library.shownNames == ["a.jpg", "damaged.jpg"])
        #expect(model.folderContents?.folder?.indexState == .indexed)
        let error: AppModel.RescanActionError? = switch outage {
        case .noticed: nil
        case .unnoticed: .volumeUnavailable
        case .stall: .volumeDisconnected
        }
        #expect(model.rescanError == error)
        let selected = try #require(model.folderContents?.items.first?.id)
        model.selectItem(selected)
        library.fileSystem.resetCalls()

        try await library.end(outage)

        #expect(library.shownNames == ["a.jpg", "damaged.jpg", "new.jpg"])
        #expect(library.fileSystem.listedPaths == [OutageLibrary.photosPath])
        #expect(model.rescanError == nil)
        #expect(model.selectedItemID == selected)
        #expect(library.availability == .available)
    }

    @Test func aFolderThatIOpenWhileTheNASDoesNotAnswerIsCheckedOnceItDoes() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        model.suspectNAS()
        await waitUntil { library.pauses.startedCount == 1 }
        library.fileSystem.resetCalls()

        await model.selectFolder(library.photos.id)

        #expect(library.fileSystem.listedPaths.isEmpty)
        #expect(model.rescanError == nil)

        try await library.end(.stall)

        #expect(library.fileSystem.listedPaths == [OutageLibrary.photosPath])
        #expect(model.rescanError == nil)
    }

    @Test func whileTheVolumeDoesNotAnswerNoOtherMessageSaysSo() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        let parent = try #require(library.photos.parentID)
        await library.begin(.stall)
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.parentPath)
        model.suspectNAS()
        await waitUntil { library.pauses.startedCount == 1 }

        #expect(await !model.listSubfolders(of: parent))
        _ = await model.rescanIndexedFolders()
        await model.indexFolders([library.photos.id], again: true)
        // As after opening a photo.
        model.mediaActionError = .timedOut

        #expect(model.volumeMessage != nil)
        #expect(model.shownFolderListingError == nil)
        #expect(model.shownRescanError == nil)
        #expect(model.shownIndexingError == nil)
        #expect(model.mediaActionMessage == nil)

        library.fileSystem.setFailure(nil, at: OutageLibrary.parentPath)
        try await library.end(.stall)

        #expect(model.shownFolderListingError == nil)
        #expect(model.shownRescanError == nil)
        #expect(model.mediaActionMessage == nil)
        // The job still waits to be resumed.
        #expect(model.shownIndexingError == .volumeDisconnected)
    }

    @Test func aMessageThatAsksToConnectGoesOnceTheVolumeIsMountedAgain() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.noticed)
        #expect(await !model.listSubfolders(of: try #require(library.photos.parentID)))
        #expect(model.shownFolderListingError?.reason == .volumeUnavailable)
        model.mediaActionError = .volumeUnavailable

        try await library.end(.noticed)

        #expect(model.shownFolderListingError == nil)
        #expect(model.mediaActionMessage == nil)
    }

    @Test func aFolderInTheTreeThatLosesTheVolumeAsksForAConnectionCheck() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        library.nas.setAnswers(false)
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.parentPath)

        #expect(await !library.model.listSubfolders(of: try #require(library.photos.parentID)))
        await waitUntil { library.pauses.startedCount == 1 }

        #expect(library.model.shownVolume == .noAnswer)
    }

    @Test func aMessageAboutACheckGoesIfAnIndexJobKeepsTheFolderFromBeingCheckedAgain() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        #expect(model.rescanError == .volumeDisconnected)
        await waitUntil { library.pauses.startedCount == 1 }
        // The job waits in its first read.
        let gate = ReadGate()
        defer { gate.release() }
        library.fileSystem.setBeforeListing { path in
            if path == OutageLibrary.otherPath { gate.pass() }
        }
        let job = Task { await model.indexFolders([library.other.id], again: true) }
        await waitUntil { gate.didEnter }

        try await library.end(.stall)

        #expect(model.isIndexing)
        #expect(model.rescanError == nil)

        gate.release()
        await job.value
    }

    @Test func aMessageAboutACheckGoesIfILeaveTheFolderBeforeItIsCheckedAgain() async throws {
        let clock = HoldingClock()
        let library = try await OutageLibrary(clock: clock)
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        #expect(model.rescanError == .volumeDisconnected)
        await waitUntil { library.pauses.startedCount == 1 }
        // Another check, which the one of my folder has to wait for.
        let changeChecks = try #require(model.changeChecks)
        let gate = AppTestGate()
        defer { gate.open() }
        clock.holdNextReading(with: gate)
        let other = Task { await changeChecks.compareRenamedFolders() }
        await waitUntil { gate.isBlocking }
        library.answerAndCheck()
        await waitUntil { model.outage.isCheckingFolder }

        await model.selectFolder(try #require(library.photos.parentID))
        gate.open()
        await waitUntil { !model.outage.isCheckingFolder }

        #expect(model.rescanError == nil)

        await other.value
        await changeChecks.stop(.allFolders)
    }

    @Test func aCheckAfterTheOutageThatFailsTooKeepsItsMessage() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        await waitUntil { library.pauses.startedCount == 1 }
        library.fileSystem.resetCalls()
        library.answerAndCheck()
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.photosPath)

        await waitUntil { model.recovery == nil && !model.isRescanning }

        #expect(library.fileSystem.listedPaths == [OutageLibrary.photosPath])
        #expect(model.rescanError == .volumeDisconnected)
    }

    /// The check after the outage can also have to wait, here for one of the other folder.
    @Test(arguments: [false, true])
    func aMessageThatIDismissedStaysAwayIfTheCheckAfterTheOutageFailsToo(isWaiting: Bool) async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        model.dismissRescanError()
        await waitUntil { library.pauses.startedCount == 1 }
        let gate = ReadGate()
        defer { gate.release() }
        if isWaiting {
            library.fileSystem.setBeforeListing { path in
                if path == OutageLibrary.otherPath { gate.pass() }
            }
            model.checkFolderOfPhoto(library.other.id)
            await waitUntil { gate.didEnter }
        }
        library.fileSystem.resetCalls()
        library.answerAndCheck()
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.photosPath)
        if isWaiting {
            await waitUntil { model.recovery == nil }
            gate.release()
        }

        await waitUntil { model.recovery == nil && !model.isRescanning }

        #expect(library.fileSystem.listedPaths.contains(OutageLibrary.photosPath))
        #expect(model.rescanError == nil)
    }

    /// Only a check or a job that gets through makes a message that I dismissed news again. That
    /// the NAS answers a connection check says nothing about the folder.
    @Test func aMessageThatIDismissedStaysAwayIfTheFolderIsNotCheckedAgainAfterTheOutage() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        model.dismissRescanError()
        // Left, so that no check of it follows the outage.
        await model.selectFolder(try #require(library.photos.parentID))
        try await library.end(.stall)
        library.fileSystem.resetCalls()

        // A check that starts by itself, and loses the volume again.
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.photosPath)
        model.checkFolderOfPhoto(library.photos.id)
        await waitUntil { !library.fileSystem.listedPaths.isEmpty && !model.isRescanning && model.recovery == nil }

        #expect(library.fileSystem.listedPaths == [OutageLibrary.photosPath])
        #expect(model.rescanError == nil)
    }

    /// If it went meanwhile, a check that fails too would bring it right back.
    @Test func theMessageStaysWhileTheCheckAfterTheOutageWaitsForAnotherOne() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        await waitUntil { library.pauses.startedCount == 1 }
        let gate = ReadGate()
        defer { gate.release() }
        library.fileSystem.setBeforeListing { path in
            if path == OutageLibrary.otherPath { gate.pass() }
        }
        model.checkFolderOfPhoto(library.other.id)
        await waitUntil { gate.didEnter }

        library.answerAndCheck()
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.photosPath)
        await waitUntil { model.recovery == nil }

        #expect(model.isRescanning)
        #expect(model.rescanError == .volumeDisconnected)

        gate.release()
        await waitUntil { !model.isRescanning }
        #expect(model.rescanError == .volumeDisconnected)
    }

    @Test func onlyTheFolderThatIsStillOpenIsChecked() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        await library.begin(.noticed)
        await library.model.selectFolder(library.photos.id)
        await library.model.selectFolder(library.other.id)
        library.fileSystem.resetCalls()

        try await library.end(.noticed)
        #expect(library.fileSystem.listedPaths == [OutageLibrary.otherPath])
        await library.model.selectFolder(library.photos.id)
        #expect(library.fileSystem.listedPaths == [OutageLibrary.otherPath, OutageLibrary.photosPath])
    }

    @Test func aFolderThatILeftForOneThatIsNotIndexedIsNotChecked() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        await library.begin(.noticed)
        await library.model.selectFolder(library.photos.id)
        await library.model.selectFolder(try #require(library.photos.parentID))
        library.fileSystem.resetCalls()

        try await library.end(.noticed)
        #expect(library.fileSystem.listedPaths.isEmpty)
    }

    @Test func theCheckDoesNotReadADamagedPhotoAgain() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await model.selectFolder(library.photos.id)
        let damaged = try #require(model.folderContents?.items.first { $0.displayName == "damaged.jpg" })
        model.requestThumbnail(for: damaged)
        await waitUntil { model.thumbnails[damaged.id] == .unavailable }
        await waitUntil { model.recovery == nil }
        library.fileSystem.setListing(
            ["a.jpg", "damaged.jpg", "new.jpg"].map { LargeFolder.file($0) }, at: OutageLibrary.photosPath)

        await library.begin(.noticed)
        await model.selectFolder(library.photos.id)
        try await library.end(.noticed)

        #expect(library.shownNames?.count == 3)
        #expect(model.thumbnails[damaged.id] == .unavailable)
        #expect(library.nas.askedNames == ["damaged.jpg"])
    }

    /// Listing it says that the NAS is gone, but the connection check says that it isn't.
    @Test func aFolderThatSeemsDisconnectedAlwaysIsCheckedOnceMore() async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        library.fileSystem.setFailure(.unavailable, at: OutageLibrary.photosPath)
        library.fileSystem.resetCalls()
        await library.model.selectFolder(library.photos.id)
        await waitUntil { library.model.recovery == nil }

        #expect(library.fileSystem.listedPaths == [OutageLibrary.photosPath, OutageLibrary.photosPath])
        #expect(library.model.rescanError == .volumeDisconnected)
        #expect(library.pauses.startedCount == 0)
    }

    /// The NAS answers again, but listing the folder still says that it is gone.
    @Test(arguments: [true, false])
    func theCheckNeitherBringsBackNorRepeatsTheMessage(isDismissed: Bool) async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        #expect(model.rescanError == .volumeDisconnected)
        if isDismissed {
            model.dismissRescanError()
        }
        let expected = model.rescanError
        await waitUntil { library.pauses.startedCount > 0 }
        let gate = ReadGate()
        defer { gate.release() }
        library.fileSystem.setBeforeListing { if $0 == OutageLibrary.photosPath { gate.pass() } }

        library.nas.setAnswers(true)
        library.pauses.end()
        await waitUntil { gate.didEnter }
        // If it went away and came back, VoiceOver would read it again.
        #expect(model.rescanError == expected)
        gate.release()
        await waitUntil { model.recovery == nil }
        #expect(model.rescanError == expected)
    }

    /// The check after the outage waits for one that I started by opening the folder. That one
    /// gets through, and the next one doesn't.
    @Test(arguments: [false, true])
    func aCheckThatHasToWaitAnswersOnlyIfIAskedForIt(isOpenedOnceMore: Bool) async throws {
        let library = try await OutageLibrary()
        defer { library.remove() }
        let model = library.model
        let fileSystem = library.fileSystem
        // Held, so that no connection check has failed yet when I open the folder again. After
        // a failed one, opening it doesn't check it.
        let connectionCheck = AppTestGate()
        defer { connectionCheck.open() }
        library.nas.hold(with: connectionCheck)
        await library.begin(.stall)
        await model.selectFolder(library.photos.id)
        model.dismissRescanError()
        await waitUntil { connectionCheck.isBlocking }
        library.nas.setAnswers(true)
        fileSystem.setFailure(nil, at: OutageLibrary.photosPath)
        let gate = ReadGate()
        defer { gate.release() }
        fileSystem.setBeforeListing { path in
            guard path == OutageLibrary.photosPath else { return }
            if gate.didEnter {
                fileSystem.setFailure(.unavailable, at: path)
            }
            gate.pass()
        }
        let opening = Task { await model.selectFolder(library.photos.id) }
        await waitUntil { gate.didEnter }
        if isOpenedOnceMore {
            await model.selectFolder(library.photos.id)
        }
        library.nas.hold(with: nil)
        connectionCheck.open()
        await waitUntil { model.recovery == nil }
        fileSystem.resetCalls()

        gate.release()
        await opening.value
        await waitUntil { model.recovery == nil && !model.isRescanning }

        #expect(fileSystem.listedPaths.count > 1)
        #expect(model.rescanError == (isOpenedOnceMore ? .volumeDisconnected : nil))
    }
}

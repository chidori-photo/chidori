// Covers what macOS is told while chidori works, in features/app/closing-the-window.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriFileSystem
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Makes fingerprints, but waits while the test holds it, and can fail like a NAS that went away.
private final class HoldableHasher: ContentHasher, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: AppTestGate?
    private var fails = false
    private var waiting = false

    var isWaiting: Bool { lock.withLock { waiting } }

    func hold() {
        lock.withLock { gate = AppTestGate() }
    }

    func release(failing: Bool = false) {
        lock.withLock {
            fails = failing
            waiting = false
            gate?.open()
            gate = nil
        }
    }

    func quickFingerprint(atPath path: String, size: Int64, modifiedAt: Int64) throws -> ContentFingerprint {
        let gate = lock.withLock {
            waiting = self.gate != nil
            return self.gate
        }
        gate?.blockUntilOpen()
        guard !lock.withLock({ fails }) else {
            throw ContentHashingError.unavailable
        }
        return try ContentFingerprint(fileSize: size, sha256: String(repeating: "a", count: 64))
    }
}

/// Copies the catalog once the gate is open, or fails then.
private struct HeldCopier: CatalogCopier {
    let catalog: any CatalogCopier
    let gate: AppTestGate
    let fails: Bool
    var catalogFileID: UInt64? { catalog.catalogFileID }

    func copyCatalog(toFileAtPath path: String) throws -> CopiedCatalog {
        gate.blockUntilOpen()
        guard !fails else { throw CatalogBackupError.nasFull }
        return try catalog.copyCatalog(toFileAtPath: path)
    }

    func checkCatalog(thoroughly: Bool) throws {}
}

/// A library with the photo `a.jpg` and the empty folder `Photos`.
@MainActor
private struct WorkLibrary {
    static let root = "/Volumes/Test/Library"

    let directory: URL
    let activity = FakeWorkActivity()
    let reads = HeldReads()
    let hasher = HoldableHasher()
    let fileSystem = FakeFileSystem([:])
    let copying = AppTestGate()
    /// A check that made way waits until the test counts here, and so does the look whether
    /// one is due.
    let pauseEnds = OpenCounter()
    let looks = OpenCounter()
    let model: AppModel

    /// - Parameter isIndexed: The photo has changed since, so a check reads it.
    init(isIndexed: Bool = false, backupFails: Bool = false) async throws {
        directory = try makeTemporaryDirectory()
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent("backups"), withIntermediateDirectories: true)
        var environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem, decoder: reads.decoder, workActivity: activity, hasher: hasher)
        try addLibraryRoot(to: environment)
        func setPhoto(modified: Int64, in fileSystem: FakeFileSystem) {
            fileSystem.setListing([
                FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: modified),
                FileEntry(name: "Photos", kind: .directory),
            ], at: Self.root)
        }
        setPhoto(modified: 1_000, in: fileSystem)
        if isIndexed {
            _ = try environment.chooseIndexScope.execute(.everything)
            _ = try await environment.indexer.runNextJob()
            setPhoto(modified: 2_000, in: fileSystem)
        }
        let settings = EphemeralCatalogBackupSettingsStore()
        settings.saveFolder(FolderLocation(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "server", share: "share")),
            relativePath: try RelativePath("backups")))
        environment.catalogBackups = CatalogBackups(
            store: environment.catalogStore,
            copier: HeldCopier(
                catalog: try #require(environment.catalogStore as? any CatalogCopier),
                gate: copying, fails: backupFails),
            files: SystemBackupFileStore(temporaryDirectory: directory),
            iCloud: SystemICloudCopyStore(
                drive: directory.appendingPathComponent("icloud"), isSignedIn: { false }),
            connection: TemporaryVolume(url: directory),
            settings: settings,
            clock: FakeClock(1_800_000_000_000),
            reader: NASReader(maxReads: 1, maxThreads: 4, timeLimit: .never),
            randomSeed: 1)
        let opened = environment
        // Unlike a gate, this can be canceled.
        @Sendable func wait(for counter: OpenCounter) async throws {
            while counter.value == 0 {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let started = OpenCounter()
        model = AppModel(
            openEnvironment: { opened },
            folderPicker: FakeFolderPicker(),
            pollInterval: .milliseconds(5),
            // It looks only once.
            pauseBeforeDueCheck: { [looks] _ in
                started.increment()
                try await wait(for: started.value == 1 ? looks : OpenCounter())
            },
            pauseBeforeContinuing: { [pauseEnds] in try await wait(for: pauseEnds) },
            catalogBackupLaunchDelay: .seconds(86_400)
        )
    }

    /// Starts an index job that waits for the photo.
    func startIndexing() async -> Task<Void, Never> {
        reads.hold()
        let indexing = Task { await model.indexEverything() }
        await waitUntil { [fileSystem] in fileSystem.listedPaths.contains(Self.root) }
        return indexing
    }

    /// Starts a check that waits for the photo.
    func startCheck() async -> Task<Bool, Never> {
        hasher.hold()
        let check = Task { await model.rescanIndexedFolders() }
        await waitUntil { [hasher] in hasher.isWaiting }
        return check
    }

    func remove() {
        reads.release()
        hasher.release()
        copying.open()
        pauseEnds.increment()
        try? FileManager.default.removeItem(at: directory)
    }
}

private enum WorkEnd: CaseIterable {
    case done, stopped, outage
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: WorkEnd.allCases)
private func macOSIsToldAboutAnIndexJobUntilItEnds(end: WorkEnd) async throws {
    let library = try await WorkLibrary()
    defer { library.remove() }
    let model = library.model
    await model.start()
    #expect(library.activity.counts == [0, 0], "nothing goes on")
    let indexing = await library.startIndexing()
    #expect(library.activity.counts == [1, 0])
    switch end {
    case .done: library.reads.release()
    case .stopped: model.cancelIndexing()
    case .outage:
        library.fileSystem.setFailure(.unavailable, at: WorkLibrary.root + "/Photos")
        library.reads.release()
    }
    await indexing.value
    #expect(model.indexingError == (end == .outage ? .volumeDisconnected : nil))
    #expect((model.finishedIndexing != nil) == (end == .done))
    #expect(library.activity.counts == [1, 1])
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: WorkEnd.allCases)
private func macOSIsToldAboutACheckUntilItEnds(end: WorkEnd) async throws {
    let library = try await WorkLibrary(isIndexed: true)
    defer { library.remove() }
    let model = library.model
    await model.start()
    let before = library.activity.counts
    #expect(before[0] == before[1], "nothing goes on")
    let check = await library.startCheck()
    #expect(library.activity.counts == [before[0] + 1, before[1]])
    switch end {
    case .done: library.hasher.release()
    case .stopped: model.perform(.stopRescan)
    case .outage: library.hasher.release(failing: true)
    }
    #expect(await check.value == (end != .outage))
    #expect(model.rescanError == (end == .outage ? .volumeDisconnected : nil))
    #expect(library.activity.counts == [before[0] + 1, before[1] + 1])
}

/// Until it goes on, it isn't over.
@MainActor
@Test(.timeLimit(.minutes(5)))
func aCheckThatMakesWayIsStillOneActivity() async throws {
    let library = try await WorkLibrary(isIndexed: true)
    defer { library.remove() }
    let model = library.model
    await model.start()
    let before = library.activity.counts
    let check = await library.startCheck()
    let indexing = Task { await model.indexEverything() }
    await waitUntil { model.checkStatus == .waiting }
    library.hasher.release()
    await indexing.value
    #expect(model.checkStatus == .waiting && !model.isIndexing)
    #expect(library.activity.counts == [before[0] + 1, before[1]])
    library.pauseEnds.increment()
    #expect(await check.value)
    #expect(library.activity.counts == [before[0] + 1, before[1] + 1])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func macOSIsToldAboutTheCheckOfAnOpenedFolder() async throws {
    let library = try await WorkLibrary(isIndexed: true)
    defer { library.remove() }
    let model = library.model
    let listing = AppTestGate()
    defer { listing.open() }
    library.fileSystem.setBeforeListing { _ in listing.blockUntilOpen() }
    let start = Task { await model.start() }
    await waitUntil { model.isRescanning }
    #expect(library.activity.counts == [1, 0])
    listing.open()
    await start.value
    #expect(library.activity.counts == [1, 1])
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func macOSIsToldAboutABackupUntilItEnds(fails: Bool) async throws {
    let library = try await WorkLibrary(backupFails: fails)
    defer { library.remove() }
    let model = library.model
    await model.start()
    let backup = Task { await model.backUpCatalog() }
    await waitUntil { model.isBackingUpCatalog }
    #expect(library.activity.counts == [1, 0])
    library.copying.open()
    #expect(await backup.value != fails)
    #expect(library.activity.counts == [1, 1])
}

@MainActor
@Test(.timeLimit(.minutes(5)), arguments: [false, true])
func workAtTheSameTimeIsOneActivity(backupEndsFirst: Bool) async throws {
    let library = try await WorkLibrary()
    defer { library.remove() }
    let model = library.model
    await model.start()
    let indexing = await library.startIndexing()
    let backup = Task { await model.backUpCatalog() }
    await waitUntil { model.isBackingUpCatalog }
    #expect(library.activity.counts == [1, 0])
    func endIndexing() async {
        library.reads.release()
        await indexing.value
    }
    func endBackup() async {
        library.copying.open()
        _ = await backup.value
    }
    if backupEndsFirst { await endBackup() } else { await endIndexing() }
    #expect(library.activity.counts == [1, 0], "the other one goes on")
    if backupEndsFirst { await endIndexing() } else { await endBackup() }
    #expect(library.activity.counts == [1, 1])
}

@MainActor
@Test(.timeLimit(.minutes(5)))
func closingTheWindowDoesNotEndTheActivity() async throws {
    let library = try await WorkLibrary()
    defer { library.remove() }
    let model = library.model
    await model.start()
    let indexing = await library.startIndexing()
    model.windowDidClose()
    #expect(library.activity.counts == [1, 0])
    library.reads.release()
    await indexing.value
    #expect(library.activity.counts == [1, 1])
    model.windowDidOpen()
    #expect(library.activity.counts == [1, 1])
}

/// The window was never open. Quitting ends the check, and with it the activity.
@MainActor
@Test(.timeLimit(.minutes(5)))
func macOSIsToldAboutACheckThatStartsByItselfUntilIQuit() async throws {
    let library = try await WorkLibrary(isIndexed: true)
    defer { library.remove() }
    library.hasher.hold()
    let app = LaunchedApp(library.model)
    defer { app.quit() }
    await waitUntil { library.model.isCatalogOpen }
    // No check starts next to that of the first folder.
    await library.model.launchCheck?.value
    library.looks.increment()
    await waitUntil { [hasher = library.hasher] in hasher.isWaiting }
    let during = library.activity.counts
    #expect(during[0] == during[1] + 1)
    app.quit()
    library.hasher.release()
    await app.delegate.work?.value
    #expect(library.activity.counts == [during[0], during[0]])
}

// MARK: - The port

/// Stands for macOS behind the real adapter.
private final class RecordingProcessInfo: ProcessInfo, @unchecked Sendable {
    private let lock = NSLock()
    private var begun: [ProcessInfo.ActivityOptions] = []
    private var tokens: [ObjectIdentifier] = []
    private var ended = 0

    var options: [ProcessInfo.ActivityOptions] { lock.withLock { begun } }
    var counts: [Int] { lock.withLock { [begun.count, ended] } }

    override func beginActivity(options: ProcessInfo.ActivityOptions, reason: String) -> any NSObjectProtocol {
        let token = NSObject()
        lock.withLock {
            begun.append(options)
            tokens.append(ObjectIdentifier(token))
        }
        return token
    }

    override func endActivity(_ activity: any NSObjectProtocol) {
        lock.withLock { ended += tokens.contains(ObjectIdentifier(activity)) ? 1 : 0 }
    }
}

@Test(arguments: [false, true])
func anActivityLastsAsLongAsItIsHeld(isSystem: Bool) {
    let process = RecordingProcessInfo()
    let fake = FakeWorkActivity()
    let port: any WorkActivity = isSystem ? SystemWorkActivity(process: process) : fake
    func counts() -> [Int] { isSystem ? process.counts : fake.counts }

    var first: (any Sendable)? = port.begin()
    let second = port.begin()
    #expect(counts() == [2, 0])
    _ = first
    first = nil
    #expect(counts() == [2, 1])
    withExtendedLifetime(second) {}
}

@Test func theMacMayGoToSleepDuringAnActivity() throws {
    let process = RecordingProcessInfo()
    let activity = SystemWorkActivity(process: process).begin()
    let options = try #require(process.options.first)
    #expect(options.contains(.userInitiatedAllowingIdleSystemSleep))
    #expect(!options.contains(.idleSystemSleepDisabled))
    #expect(!options.contains(.idleDisplaySleepDisabled))
    withExtendedLifetime(activity) {}
}

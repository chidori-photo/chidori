// Covers when the Dock icon changes, in features/app/dock-icon.feature.
import Foundation
import SQLite3
import Testing
import ChidoriServices
import ChidoriDomain
import TestSupport
@testable import ChidoriApp

/// The seconds between two changes of the icon, which end when the test says so.
@MainActor
private final class Seconds {
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var count = 0

    func wait() async {
        await withCheckedContinuation {
            count += 1
            waiting = $0
        }
    }

    /// Ends the second that runs, if any. Another one follows if the icon has changed then.
    func pass(_ progress: DockProgress) async {
        guard let pause = progress.pause else { return }
        await waitUntil { self.waiting != nil }
        waiting?.resume()
        waiting = nil
        await pause.value
    }
}

private func running(_ share: Double, of folders: Int = 10, isResumed: Bool = false) -> DockProgress.Job {
    .running(IndexProgress(
        finishedFolderCount: 0, foundFolderCount: folders, finishedShare: share, mediaCount: 0,
        isResumed: isResumed))
}

private func bar(_ percent: Int) -> DockBar { DockBar(percent: percent, isPaused: false) }
private func paused(_ percent: Int) -> DockBar { DockBar(percent: percent, isPaused: true) }

/// What the icon shows after each of these jobs, with a second between them.
@MainActor
private func icons(after jobs: [DockProgress.Job]) async -> [DockBar?] {
    let icon = FakeDockIcon(), seconds = Seconds()
    let progress = DockProgress(icon: icon, pauseBetweenUpdates: seconds.wait)
    for job in jobs {
        progress.show(job)
        await seconds.pass(progress)
    }
    return icon.bars
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct DockProgressTests {
    @Test func theBarFillsUpUntilTheJobIsOver() async {
        #expect(await icons(after: [running(0), running(0.25), running(0.999), .over])
            == [bar(0), bar(25), bar(99), nil])
    }

    @Test func withASingleFolderThereIsNoBar() async {
        #expect(await icons(after: [running(0, of: 1), .paused, .over]) == [])
        #expect(await icons(after: [running(0, of: 1), running(0, of: 2)]) == [bar(0)])
    }

    @Test func theBarNeverMovesBack() async {
        #expect(await icons(after: [running(0.5), running(0.2), running(0.5), running(0.6)])
            == [bar(50), bar(60)])
    }

    /// The first half was done before, so half of the rest is a quarter of all.
    @Test func aResumedJobGoesOnWhereTheBarWas() async {
        #expect(await icons(after: [
            running(0.5), .paused,
            .starting, running(0, of: 1, isResumed: true), running(0.5, isResumed: true), .paused,
            .starting, running(0.2, isResumed: true), .over,
        ]) == [bar(50), paused(50), bar(50), bar(75), paused(75), bar(80), nil])
    }

    /// It can still find that the NAS is away.
    @Test func aRunThatReportsNothingLeavesTheIconAlone() async {
        #expect(await icons(after: [running(0.5), .paused, .starting, .paused]) == [bar(50), paused(50)])
    }

    @Test func anotherJobBeginsAnew() async {
        #expect(await icons(after: [running(0.5), .paused, .starting, running(0.1), .over, .starting, running(0)])
            == [bar(50), paused(50), bar(10), nil, bar(0)])
    }

    /// Nobody said how the first one ended.
    @Test func anotherJobBeginsAnewRightAfterTheLastOne() async {
        #expect(await icons(after: [running(0.5), .starting, running(0.1)]) == [bar(50), bar(10)])
    }

    /// As after opening chidori again: nobody knows how far the job was.
    @Test func aPausedJobFromBeforeHasNoBar() async {
        #expect(await icons(after: [.paused, .over]) == [])
        #expect(await icons(after: [.paused, .starting, running(0.3, isResumed: true)]) == [bar(30)])
    }

    @Test func theIconChangesAtMostOnceASecond() async {
        let icon = FakeDockIcon(), seconds = Seconds()
        let progress = DockProgress(icon: icon, pauseBetweenUpdates: seconds.wait)
        progress.show(running(0.1))
        progress.show(running(0.2))
        progress.show(running(0.3))
        #expect(icon.bars == [bar(10)])
        await seconds.pass(progress)
        #expect(icon.bars == [bar(10), bar(30)], "the newest one, though nothing came since")
        progress.show(.over)
        #expect(icon.bars.count == 2)
        await seconds.pass(progress)
        #expect(icon.bars == [bar(10), bar(30), nil])
    }

    @Test func nothingHappensWhileItLooksTheSame() async {
        let icon = FakeDockIcon(), seconds = Seconds()
        let progress = DockProgress(icon: icon, pauseBetweenUpdates: seconds.wait)
        progress.show(running(0.101))
        await seconds.pass(progress)
        for share in [0.102, 0.105, 0.109] {
            progress.show(running(share))
        }
        #expect(icon.bars == [bar(10)])
        #expect(seconds.count == 1, "no timer runs either")
    }
}

/// A library with the folders A and B, whose job waits for B.
@MainActor
private struct DockLibrary {
    static let root = "/Volumes/Test/Library"

    let directory: URL
    let fileSystem = FakeFileSystem([
        root: [FileEntry(name: "A", kind: .directory), FileEntry(name: "B", kind: .directory)],
        root + "/A": [FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)],
    ])
    let icon: FakeDockIcon
    private let progress: DockProgress
    let readingB = AppTestGate()
    let model: AppModel

    init() async throws {
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem)
        try addLibraryRoot(to: environment)
        icon = FakeDockIcon()
        // As if each second were over at once.
        progress = DockProgress(icon: icon, pauseBetweenUpdates: {})
        model = AppModel(
            openEnvironment: { environment },
            folderPicker: FakeFolderPicker(),
            dockProgress: progress,
            pollInterval: .milliseconds(5))
        await model.start()
    }

    /// Starts a job that has read A and waits for B.
    func startIndexing() async -> Task<Void, Never> {
        fileSystem.setBeforeListing { [readingB] in
            if $0.hasSuffix("/B") { readingB.blockUntilOpen() }
        }
        let indexing = Task { await model.indexEverything() }
        await waitUntilItReadsB()
        return indexing
    }

    /// The model hears of it with the next look at the progress, and the icon a bit later.
    func waitUntilItReadsB() async {
        await waitUntil { [model] in
            // B and the root folder that it is in, and nothing is left after it.
            guard let progress = model.indexProgress, progress.readingFolderIDs.count == 2 else { return false }
            return progress.foundFolderCount == progress.finishedFolderCount + 1
        }
        let looks = model.loadGeneration
        await waitUntil { [model] in model.loadGeneration >= looks + 2 }
        await settle()
    }

    /// Waits until the icon shows the newest state. If it never comes to rest, the test fails.
    func settle() async {
        for _ in 0..<100 {
            guard let pause = progress.pause else { return }
            await pause.value
        }
        Issue.record("The icon changes again and again")
    }

    /// Changes the catalog behind chidori's back.
    func execute(_ sql: String) throws {
        var database: OpaquePointer?
        let path = directory.appendingPathComponent("Chidori/catalog.sqlite").path
        try #require(sqlite3_open(path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 60_000)
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }

    /// Makes every later change of this kind fail, such as "DELETE ON index_jobs".
    func refuse(_ change: String) throws {
        try execute("CREATE TRIGGER test_failure BEFORE \(change) BEGIN SELECT RAISE(ABORT, 'test'); END")
    }

    func remove() {
        readingB.open()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct IndexingInTheDockTests {
    @Test(arguments: [false, true])
    func anIndexJobHasABar(withWindow: Bool) async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        if !withWindow { library.model.windowDidClose() }
        #expect(library.icon.bars == [])
        let indexing = await library.startIndexing()
        #expect(library.icon.bars.last == bar(50))
        library.readingB.open()
        await indexing.value
        #expect(library.model.finishedIndexing != nil)
        await library.settle()
        #expect(library.icon.bars.last == .some(nil))
    }

    @Test func aPausedJobKeepsItsBarUntilIAbandonIt() async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        let model = library.model
        let indexing = await library.startIndexing()
        #expect(library.icon.bars.last == bar(50))
        model.cancelIndexing()
        await indexing.value
        await library.settle()
        #expect(library.icon.bars.last == paused(50))
        await model.refreshLibrary()
        await library.settle()
        #expect(library.icon.bars.last == paused(50))
        await model.abandonIndexing()
        await library.settle()
        #expect(library.icon.bars.last == .some(nil))
    }

    @Test func aResumedJobGoesOnFromThere() async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        let model = library.model
        let indexing = await library.startIndexing()
        #expect(library.icon.bars.last == bar(50))
        model.cancelIndexing()
        await indexing.value
        await library.settle()
        #expect(library.icon.bars.last == paused(50))
        let resumed = Task { await model.resumeIndexing() }
        await library.waitUntilItReadsB()
        #expect(library.icon.bars.last == bar(50))
        library.readingB.open()
        await resumed.value
        await library.settle()
        #expect(library.icon.bars.last == .some(nil))
        #expect(library.icon.bars.compactMap { $0?.percent }.min() == library.icon.bars.first??.percent)
    }

    /// chidori calls that paused, because it can go on once the NAS is back.
    @Test func anOutagePausesTheBar() async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        let indexing = await library.startIndexing()
        #expect(library.icon.bars.last == bar(50))
        library.fileSystem.setFailure(.unavailable, at: DockLibrary.root + "/B")
        library.readingB.open()
        await indexing.value
        #expect(library.model.indexingError == .volumeDisconnected)
        await library.settle()
        #expect(library.icon.bars.last == paused(50))
    }

    /// The newest snapshot can be one from before the job ended. The next job can begin before
    /// there is a newer one. The model is told so here, because that depends on the moment.
    @Test func aJobBeginsAnewIfNobodySawTheLastOneEnd() async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        let model = library.model
        let indexing = await library.startIndexing()
        #expect(library.icon.bars.last == bar(50))
        let snapshot = model.currentSnapshot
        #expect(snapshot?.coverage?.activeJob?.status == .running)
        model.indexProgress = nil
        model.libraryWork.end(.indexing)
        #expect(library.icon.bars.last == bar(50), "an old snapshot doesn't take the bar away")
        model.libraryWork.begin(.indexing)
        #expect(library.icon.bars.last == bar(50))
        model.indexProgress = IndexProgress(
            finishedFolderCount: 1, foundFolderCount: 10, finishedShare: 0.1, mediaCount: 0)
        // What was just set is shown with the next snapshot.
        model.currentSnapshot = snapshot
        #expect(library.icon.bars.last == bar(10))
        library.readingB.open()
        await indexing.value
        await library.settle()
        #expect(library.icon.bars.last == .some(nil))
    }

    /// In the second case, the job can't even be paused then.
    @Test(arguments: [
        ("UPDATE ON index_jobs WHEN NEW.status = 'completed'", AppModel.IndexingActionError.failed),
        ("UPDATE ON index_jobs", .interruptionFailed),
    ])
    func theBarOfAFailedJobIsGoneForGood(refused: String, error: AppModel.IndexingActionError) async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        let model = library.model
        let indexing = await library.startIndexing()
        #expect(library.icon.bars.last == bar(50))
        try library.refuse(refused)
        library.readingB.open()
        await indexing.value
        #expect(model.indexingError == error)
        await library.settle()
        #expect(library.icon.bars.last == .some(nil))
        model.dismissIndexingError()
        await model.refreshLibrary()
        await library.settle()
        #expect(library.icon.bars.last == .some(nil))
        #expect(library.icon.bars.allSatisfy { $0?.isPaused != true }, "nobody paused it")
    }

    enum OtherFailure: CaseIterable { case abandoning, choosingFolders, readingTheCatalog }

    @Test(arguments: OtherFailure.allCases)
    func anotherErrorLeavesTheBarOfAPausedJob(failure: OtherFailure) async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        let model = library.model
        let indexing = await library.startIndexing()
        model.cancelIndexing()
        await indexing.value
        await library.settle()
        #expect(library.icon.bars.last == paused(50))
        let count = library.icon.bars.count
        switch failure {
        case .abandoning:
            try library.refuse("DELETE ON index_jobs")
            await model.abandonIndexing()
            #expect(model.indexingError == .failed)
        case .choosingFolders:
            // No folder has this ID.
            await model.indexFolders([999])
            #expect(model.indexingError == .failed)
        case .readingTheCatalog:
            try library.execute("ALTER TABLE index_jobs RENAME TO hidden_jobs")
            await model.refreshLibrary()
            #expect(model.currentSnapshot == nil)
            try library.execute("ALTER TABLE hidden_jobs RENAME TO index_jobs")
        }
        await model.refreshLibrary()
        await library.settle()
        #expect(model.currentSnapshot?.coverage?.activeJob?.status == .interrupted)
        #expect(library.icon.bars.count == count)
    }

    @Test func aCheckForChangesLeavesTheIconAlone() async throws {
        let library = try await DockLibrary()
        defer { library.remove() }
        library.readingB.open()
        await library.model.indexEverything()
        await library.settle()
        let count = library.icon.bars.count
        library.fileSystem.setListing(
            [FileEntry(name: "b.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)],
            at: DockLibrary.root + "/B")
        #expect(await library.model.rescanIndexedFolders())
        await library.settle()
        #expect(library.icon.bars.count == count)
    }
}

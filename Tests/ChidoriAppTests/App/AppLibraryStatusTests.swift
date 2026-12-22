// Covers the status bar in features/indexing/indexing-flow.feature.
#if DEBUG
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func coverage(
    indexed: Int = 2,
    notIndexed: Int = 1,
    job: IndexJobStatus? = nil,
    isAutomatic: Bool = false,
    failedFolders: [Folder] = []
) throws -> IndexCoverage {
    try IndexCoverage(
        rootID: 1,
        indexedFolderCount: indexed,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: notIndexed,
        activeJob: job.map {
            IndexJob(id: 1, rootID: 1, scope: .everything, status: $0, isAutomatic: isAutomatic)
        },
        failedFolders: failedFolders,
        chosenFolderCounts: [.indexed: indexed, .notIndexed: notIndexed]
    )
}

private let selection = LibraryIndexAction.indexFolders(FoldersToIndex(ids: [2], hasUnfinished: true))

private func status(
    _ coverage: IndexCoverage,
    volume: VolumeAvailability = .available,
    isIndexing: Bool = false,
    isRescanning: Bool = false
) -> LibraryStatus {
    LibraryStatus(
        coverage: coverage,
        volume: volume,
        isIndexing: isIndexing,
        isRescanning: isRescanning,
        selection: selection
    )
}

@Test func statusOffersWhatFitsTheMoment() throws {
    let idle = status(try coverage())
    #expect(idle.controls == [.start(selection)])
    #expect(idle.more == [.chooseFolders, .checkForChanges, .indexRemaining, .reindexEverything])
    #expect(idle.canStartIndexing)

    let running = status(try coverage(job: .running), isIndexing: true)
    #expect(running.controls == [.pause])
    #expect(running.more.isEmpty)
    // Until the first progress arrives.
    #expect(running.text == "Starting to index")
    // The job is saved a moment after indexing starts.
    let starting = status(try coverage(), isIndexing: true)
    #expect(starting.controls == [.pause])
    #expect(starting.text == running.text)

    let paused = status(try coverage(job: .interrupted))
    #expect(paused.controls == [.resume, .abandon])
    #expect(paused.more.isEmpty)
    #expect(paused.text == "2 of 3 chosen folders indexed, indexing paused")
}

/// Also after a crash, which leaves the job `running`.
@Test(arguments: [IndexJobStatus.queued, .interrupted, .running])
func automaticJobDoesNotKeepMeFromStartingMyOwn(job: IndexJobStatus) throws {
    let idle = status(try coverage())
    let waiting = status(try coverage(job: job, isAutomatic: true))
    #expect(waiting.controls == [.resume, .abandon])
    #expect(waiting.more == [selection] + idle.more)
    #expect(waiting.canStartIndexing)
    #expect(waiting.text == status(try coverage(job: job)).text)

    #expect(status(try coverage(job: job)).more.isEmpty)
    let running = status(try coverage(job: job, isAutomatic: true), isIndexing: true)
    #expect(running.more.isEmpty)
    let unavailable = status(try coverage(job: job, isAutomatic: true), volume: .unavailable)
    #expect(unavailable.more.isEmpty)
    #expect(!unavailable.canStartIndexing)
}

@Test func failedFoldersCanBeRetriedUnlessMyOwnJobIsActive() throws {
    let failed = Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/A"),
        indexState: .notIndexed,
        failure: .timedOut
    )
    #expect(status(try coverage(failedFolders: [failed])).offersRetry)
    #expect(status(try coverage(job: .interrupted, isAutomatic: true, failedFolders: [failed])).offersRetry)
    #expect(!status(try coverage(job: .interrupted, failedFolders: [failed])).offersRetry)
    #expect(!status(try coverage(job: .interrupted, isAutomatic: true)).offersRetry)
}

@Test func runningStatusCountsTheJobInsteadOfTheLibrary() throws {
    let running = LibraryStatus(
        coverage: try coverage(indexed: 2, notIndexed: 900, job: .running),
        volume: .available,
        isIndexing: true,
        isRescanning: false,
        progress: IndexProgress(finishedFolderCount: 12, foundFolderCount: 40, mediaCount: 8_200)
    )
    #expect(running.text == "Indexing: 12 of 40 folders done, \(8_200.formatted()) photos and videos so far")
    #expect(running.controls == [.pause])

    #expect(LibrarySummaryText.progressText(IndexProgress(
        finishedFolderCount: 0, foundFolderCount: 1, mediaCount: 1, isResumed: true
    )) == "Indexing the rest: 0 of 1 folder done, 1 photo or video so far")
}

private func report(_ folders: Int, _ media: Int, isResumed: Bool = false) -> IndexingReport {
    IndexingReport(
        jobID: 1,
        processedFolderCount: folders,
        // Unsupported files must not be counted as photos.
        indexedMediaCount: media + 90,
        photoAndVideoCount: media,
        isResumed: isResumed
    )
}

@Test func onlyTheRightEndIsAnnounced() {
    func announcement(
        _ isIndexing: Bool,
        finished: IndexingReport? = nil,
        hasError: Bool = false,
        job: IndexJobStatus? = nil
    ) -> String? {
        LibrarySummaryText.indexingAnnouncement(
            isIndexing: isIndexing, finished: finished, hasError: hasError, job: job
        )
    }
    #expect(announcement(true) == "Indexing started")
    #expect(announcement(false, finished: report(2, 5))
        == LibrarySummaryText.finishedText(report(2, 5)))
    #expect(announcement(false, job: .interrupted) == "Indexing paused")
    #expect(announcement(false, job: .queued) == "Indexing queued")
    #expect(announcement(false, hasError: true, job: .interrupted) == nil)
    #expect(announcement(false) == nil)
}

@Test func finishedTextNamesWhatWasIndexed() {
    func text(_ folders: Int, _ media: Int) -> String {
        LibrarySummaryText.finishedText(report(folders, media))
    }
    #expect(LibrarySummaryText.finishedText(report(10, 8, isResumed: true))
        == "Indexing is done. Since you resumed: 10 folders with 8 photos and videos.")
    #expect(text(40, 52_310)
        == "Indexing is done: 40 folders with \(52_310.formatted()) photos and videos.")
    #expect(text(1, 1) == "Indexing is done: 1 folder with 1 photo or video.")
    #expect(text(2, 0) == "Indexing is done: 2 folders without photos or videos.")
}

@Test func checkingForChangesKeepsTheCoverageAndTheButtons() throws {
    let idle = status(try coverage())
    let rescanning = status(try coverage(), isRescanning: true)
    #expect(rescanning.text == idle.text + ", checking for changes")
    #expect(rescanning.controls == idle.controls)
    #expect(rescanning.more == idle.more)
}

@Test func statusWithoutTheVolumeOffersToCheckAgain() throws {
    let idle = status(try coverage(), volume: .unavailable)
    #expect(idle.controls == [.checkVolume])
    #expect(idle.more.isEmpty)
    #expect(idle.text.contains("Mount it in Finder"))

    // Abandoning only changes the catalog, so it works without the volume.
    let paused = status(try coverage(job: .interrupted), volume: .unavailable)
    #expect(paused.controls == [.checkVolume, .abandon])
}

@Test func statusWithoutTheVolumeStillMentionsTheJob() throws {
    let cases: [(IndexJobStatus, String)] = [
        (.running, "didn't finish"),
        (.interrupted, "paused"),
        (.queued, "queued"),
    ]
    for (job, word) in cases {
        let text = status(try coverage(job: job), volume: .unavailable).text
        #expect(text.contains(word))
        #expect(text.contains("Mount the volume in Finder"))
    }
}

@Test func statusAfterACrashDoesNotClaimThatIndexingRuns() throws {
    let crashed = status(try coverage(job: .running))
    #expect(crashed.controls == [.resume, .abandon])
    #expect(!crashed.text.contains("in progress"))
    #expect(crashed.text.contains("didn't finish"))
}

/// Whether ⇧⌘⌫ reaches Abandon Indexing. A disabled button doesn't take its
/// shortcut, so this also says whether the button can be clicked.
@MainActor
private func takesAbandonShortcut(_ model: AppModel) throws -> Bool {
    let snapshot = try #require(model.currentSnapshot)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 720, height: 200),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    // Otherwise closing it would release it a second time.
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let bar = LibraryStatusBar(model: model, snapshot: snapshot, error: nil)
    window.contentView = NSHostingView(rootView: bar)
    window.layoutIfNeeded()
    // SwiftUI compares the characters with `KeyEquivalent.delete`, U+0008.
    let event = try #require(NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: [.command, .shift],
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: "\u{8}",
        charactersIgnoringModifiers: "\u{8}",
        isARepeat: false,
        keyCode: 51
    ))
    return window.performKeyEquivalent(with: event)
}

@MainActor
@Test func pausedIndexingCantBeAbandonedDuringARescan() throws {
    for volume in [VolumeAvailability.available, .unavailable] {
        let model = PreviewFixtures.makeNotIndexedModel(volume: volume, job: .interrupted)
        #expect(try takesAbandonShortcut(model))
        model.isRescanning = true
        #expect(try !takesAbandonShortcut(model))
    }
}

/// The height the bar takes from the photos in the narrowest window.
@MainActor
private func barHeight(_ model: AppModel) throws -> CGFloat {
    let snapshot = try #require(model.currentSnapshot)
    let bar = LibraryStatusBar(model: model, snapshot: snapshot, error: model.rootFolderError)
    return NSHostingView(rootView: bar.frame(width: 720)).fittingSize.height
}

@MainActor
@Test func statusLeavesTheWindowToThePhotos() throws {
    #expect(try barHeight(PreviewFixtures.makeNotIndexedModel()) <= 64)
    #expect(try barHeight(PreviewFixtures.makeNotIndexedModel(volume: .unavailable)) <= 64)
    #expect(try barHeight(PreviewFixtures.makeModel()) <= 64)
    #expect(try barHeight(PreviewFixtures.makeIndexingModel()) <= 64)
    // My own indexing can be started next to a paused automatic job.
    #expect(try barHeight(PreviewFixtures.makeNotIndexedModel(
        job: .interrupted, isAutomatic: true
    )) <= 64)
    // The longest text next to the widest buttons.
    #expect(try barHeight(PreviewFixtures.makeNotIndexedModel(
        volume: .unavailable, job: .running
    )) <= 80)
    // One more line for a problem.
    #expect(try barHeight(PreviewFixtures.makeDisconnectedModel()) <= 112)
    #expect(try barHeight(PreviewFixtures.makeFailedFoldersModel(
        nameConflicts: PreviewFixtures.nameConflicts()
    )) <= 112)
}
#endif

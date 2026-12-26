// Covers the index status and the messages in features/indexing/indexing-flow.feature
// and features/browsing/library-window.feature.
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

@Test func onlyStartingOrResumingIndexingStandsOut() throws {
    // Something selected is left to index.
    #expect(status(try coverage()).highlightedControl == .start(selection))
    // Nothing is indexed and nothing selected, as after adding the root folder.
    let fresh = LibraryStatus(
        coverage: try coverage(indexed: 0), volume: .available, isIndexing: false, isRescanning: false
    )
    #expect(fresh.highlightedControl == .start(.chooseFolders))
    for job in [IndexJobStatus.interrupted, .queued, .running] {
        #expect(status(try coverage(job: job)).highlightedControl == .resume)
    }

    // Everything chosen is indexed.
    let complete = LibraryStatus(
        coverage: try coverage(notIndexed: 0), volume: .available, isIndexing: false, isRescanning: false
    )
    #expect(complete.controls == [.start(.checkForChanges)])
    #expect(complete.highlightedControl == nil)
    #expect(status(try coverage(job: .running), isIndexing: true).highlightedControl == nil)
    #expect(status(try coverage(job: .interrupted), volume: .unavailable).highlightedControl == nil)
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
    let failed = try Folder(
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

@Test func aScheduledRescanCanBeStoppedAndDoesNotReplaceTheSuggestion() throws {
    func status(_ coverage: IndexCoverage, selection: LibraryIndexAction?) -> LibraryStatus {
        LibraryStatus(
            coverage: coverage, volume: .available, isIndexing: false, isRescanning: true,
            selection: selection, canStopRescan: true
        )
    }
    let left = status(try coverage(), selection: selection)
    #expect(left.controls == [.start(selection), .stopRescan])
    #expect(left.highlightedControl == .start(selection))
    // With nothing left to index, it takes the place of Check for Changes.
    let complete = status(try coverage(notIndexed: 0), selection: nil)
    #expect(complete.controls == [.stopRescan])
    #expect(complete.highlightedControl == nil)
    #expect(status(try coverage(job: .interrupted), selection: selection).controls
        == [.resume, .abandon, .stopRescan])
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

@MainActor
@Test func pausedIndexingCantBeAbandonedDuringARescan() {
    for volume in [VolumeAvailability.available, .unavailable] {
        let model = PreviewFixtures.makeNotIndexedModel(volume: volume, job: .interrupted)
        #expect(model.canPerform(.abandon))
        model.isRescanning = true
        #expect(!model.canPerform(.abandon))
    }
}

/// What the toolbar says below the folder's name.
@Test func theSubtitleSaysWhatMattersMost() throws {
    func subtitle(
        job: IndexJobStatus? = nil, volume: VolumeAvailability = .available,
        isIndexing: Bool = false, isRescanning: Bool = false, progress: IndexProgress? = nil,
        includesSubfolders: Bool = false
    ) throws -> String {
        LibrarySummaryText.subtitle(
            coverage: try coverage(job: job), volume: volume, isIndexing: isIndexing,
            isRescanning: isRescanning, progress: progress, mark: .partlyIndexed,
            items: "240 items",
            includesSubfolders: includesSubfolders
        )
    }
    #expect(try subtitle() == "Partly indexed · 240 items")
    #expect(try subtitle(includesSubfolders: true) == "Partly indexed · 240 items · With subfolders")
    #expect(try subtitle(isRescanning: true) == "Checking for changes")
    #expect(try subtitle(job: .interrupted, isRescanning: true) == "Indexing paused")
    #expect(try subtitle(job: .queued) == "Indexing queued")
    // Left from a crash.
    #expect(try subtitle(job: .running) == "Indexing didn't finish")
    #expect(try subtitle(job: .interrupted, volume: .unavailable) == "Volume unavailable")

    #expect(try subtitle(job: .running, isIndexing: true) == "Starting to index")
    let progress = IndexProgress(finishedFolderCount: 1, foundFolderCount: 1_200, mediaCount: 3_400)
    #expect(try subtitle(job: .running, isIndexing: true, progress: progress)
        == "Indexing 1 of \(1_200.formatted()) folders")
    let rest = IndexProgress(finishedFolderCount: 1, foundFolderCount: 2, mediaCount: 3, isResumed: true)
    #expect(try subtitle(job: .running, isIndexing: true, progress: rest)
        == "Indexing rest: 1 of 2")
}

/// The height that messages take from the photos between the opened sidebar and the right
/// panel in the smallest window.
@MainActor
private func messageHeight(_ model: AppModel) throws -> CGFloat {
    let snapshot = try #require(model.currentSnapshot)
    let messages = LibraryMessages(model: model, snapshot: snapshot).frame(width: 459)
    return NSHostingView(rootView: VStack(spacing: 0) { messages }).fittingSize.height
}

@MainActor
@Test func messagesLeaveTheWindowToThePhotos() throws {
    #expect(try messageHeight(PreviewFixtures.makeModel()) == 0)
    // One line of its own for each problem, wrapped where it is long.
    #expect(try messageHeight(PreviewFixtures.makeFailedFoldersModel()) <= 40)
    #expect(try messageHeight(PreviewFixtures.makeIndexingModel()) <= 52)
    #expect(try messageHeight(PreviewFixtures.makeDisconnectedModel()) <= 72)
    #expect(try messageHeight(PreviewFixtures.makeFailedFoldersModel(
        nameConflicts: PreviewFixtures.nameConflicts()
    )) <= 52)
}

@MainActor
@Test func theDetailsSayWhatTheToolbarHasNoRoomFor() throws {
    let model = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    let snapshot = try #require(model.currentSnapshot)
    let details = OffscreenWindow(LibraryDetails(model: model, snapshot: snapshot) { _ in })
    defer { details.close() }
    let texts = details.spokenNames(.staticText)
    let expected = [
        try #require(model.libraryStatus).text,
        LibrarySummaryText.coverageDetails(try #require(snapshot.coverage)),
        LibrarySummaryText.volumeText(.available),
        "Library/Photos",
        "Indexed · Red label · \(try #require(model.folderContents).snapshot.count) items",
        "Library/Photos/beach.jpg",
        "2 folders couldn't be read",
        "3 names exist in two spellings",
    ]
    for text in expected {
        #expect(texts.contains(text), "\(text)")
    }
    model.selection = MediaSelection()
    #expect(details.spokenNames(.staticText).contains("Nothing selected"))
}

/// The toolbar only says that it is missing.
@MainActor
@Test func aMessageSaysWhatToDoWithoutTheVolume() throws {
    let model = PreviewFixtures.makeNotIndexedModel(volume: .unavailable, job: .interrupted)
    model.indexingError = .volumeUnavailable
    let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    let texts = window.spokenNames(.staticText)
    #expect(texts.contains("Indexing is paused. Mount the volume in Finder to resume it."))
    // Not twice.
    #expect(!texts.contains(AppModel.IndexingActionError.volumeUnavailable.userMessage))
}

/// Why a folder can't be indexed now only matters if something in it is left.
@MainActor
@Test func anIndexedFolderDoesNotSayThatItHasToWait() throws {
    func texts(_ model: AppModel) throws -> [String] {
        let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
        defer { window.close() }
        return window.spokenNames(.staticText)
    }
    let wait = "Note: " + LibrarySummaryText.waitForJobText(isIndexing: false, hasFailed: false)
    #expect(try texts(PreviewFixtures.makeNotIndexedModel(job: .interrupted)).contains(wait))
    #expect(try !texts(PreviewFixtures.makeDisconnectedModel()).contains(wait))
}

@MainActor
private func messageWindow(_ model: AppModel) throws -> OffscreenWindow {
    OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
}

@MainActor
@Test func aMessageOffersWhatCanBeDoneAboutIt() throws {
    func buttons(_ model: AppModel) throws -> [String] {
        let window = try messageWindow(model)
        defer { window.close() }
        return window.spokenNames(.button)
    }
    #expect(try buttons(PreviewFixtures.makeNotIndexedModel(volume: .unavailable)).contains("Check Volume Again"))

    let problems = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    #expect(try buttons(problems).contains("Retry Failed Folders"))
    #expect(try buttons(problems).contains("Show Details"))

    let unloaded = PreviewFixtures.makeModel()
    unloaded.browserError = .loadFailed
    #expect(try buttons(unloaded) == ["Try Again to Load the Folder"])
}

@MainActor
@Test func theMessageAboutProblemsOpensTheDetails() throws {
    let model = PreviewFixtures.makeFailedFoldersModel()
    let window = try messageWindow(model)
    defer { window.close() }
    #expect(window.pressButton("Show Details"))
    #expect(model.detailsRequest != nil)
}

@MainActor
@Test func messagesAboutWhatIJustDidCanBeDismissed() throws {
    let model = PreviewFixtures.makeModel()
    let window = try messageWindow(model)
    defer { window.close() }
    func isShown(_ message: String) -> Bool { window.spokenNames(.staticText).contains(message) }

    model.labelError = .failed
    #expect(isShown("Problem: \(AppModel.LabelActionError.failed.userMessage)"))
    #expect(window.pressButton("Dismiss Label Message"))
    #expect(model.labelError == nil)

    model.sortError = .notChanged(.sorting)
    #expect(isShown("Problem: \(AppModel.SortActionError.notChanged(.sorting).userMessage)"))
    #expect(window.pressButton("Dismiss Sort Message"))
    #expect(model.sortError == nil)

    model.browserError = .folderNotFound
    #expect(isShown("Problem: \(AppModel.BrowserError.folderNotFound.userMessage)"))
    #expect(window.pressButton("Dismiss Folder Message"))
    #expect(model.browserError == nil)

    model.rootFolderError = .rootAlreadyExists
    #expect(isShown("Note: \(AppModel.RootFolderActionError.rootAlreadyExists.userMessage)"))
    #expect(window.pressButton("Dismiss Root Folder Message"))
    #expect(model.rootFolderError == nil)
}

/// Indexing needs the volume, so the message about that comes first.
@MainActor
@Test func withoutTheVolumeNothingAsksMeToIndex() throws {
    func texts(_ model: AppModel) throws -> [String] {
        let window = try messageWindow(model)
        defer { window.close() }
        return window.spokenNames(.staticText)
    }
    #expect(try texts(PreviewFixtures.makeNotIndexedModel(volume: .unavailable))
        == [LibrarySummaryText.volumeText(.unavailable), "Note: Not indexed yet."])
    #expect(try texts(PreviewFixtures.makeNotIndexedModel(volume: .unavailable, job: .interrupted))
        == ["Indexing is paused. Mount the volume in Finder to resume it.", "Note: Not indexed yet."])
    #expect(try texts(PreviewFixtures.makeNotIndexedModel()).contains { $0.contains("Choose folders to index") })

    #expect(LibrarySummaryText.staleText(wasFinished: false, canIndex: false) == "Partly indexed.")
    #expect(LibrarySummaryText.staleText(wasFinished: true, canIndex: false)
        == "May have changed. The photos below were indexed earlier.")

    // A folder that couldn't be read, and the count of all of them.
    let failed = PreviewFixtures.makeFailedFoldersModel(failure: .timedOut)
    #expect(try messageWindow(failed).spokenNames(.button)
        == ["Retry Failed Folders", "Show Details", "Try Again to Read Photos"])
    let snapshot = try #require(failed.currentSnapshot)
    let status = try #require(snapshot.volumeStatus)
    failed.currentSnapshot = LibrarySnapshot(
        rootFolder: snapshot.rootFolder, coverage: snapshot.coverage,
        volumeStatus: VolumeStatus(volumeID: status.volumeID, identity: status.identity, availability: .unavailable)
    )
    #expect(try messageWindow(failed).spokenNames(.button) == ["Check Volume Again", "Show Details"])
    #expect(try !texts(failed).contains { $0.contains("try again") })
}

/// Escape goes to a button before it goes to the large photo, so in Loupe view no
/// message may have it.
@MainActor
@Test func escapeInLoupeViewLeavesTheMessageForTheGrid() throws {
    let model = PreviewFixtures.makeModel()
    model.labelError = .failed
    model.loupe = LoupeState()
    let window = try messageWindow(model)
    defer { window.close() }
    #expect(!window.press(.escape))
    #expect(model.labelError != nil)
    // The large photo gets the key then.
    model.closeLoupe()
    let grid = try messageWindow(model)
    defer { grid.close() }
    #expect(grid.press(.escape))
    #expect(model.labelError == nil)
}
#endif

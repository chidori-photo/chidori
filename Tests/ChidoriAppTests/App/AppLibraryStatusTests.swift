// Covers the index status and the messages in features/indexing/indexing-flow.feature,
// features/browsing/library-window.feature and features/labeling/photo-i-see.feature.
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
        activeJob: try job.map {
            let scope: IndexScope = isAutomatic ? try .folders([2]) : .everything
            return try IndexJob(id: 1, rootID: 1, scope: scope, status: $0, isAutomatic: isAutomatic)
        },
        failedFolders: failedFolders,
        chosenFolderCounts: [.indexed: indexed, .notIndexed: notIndexed],
        left: notIndexed > failedFolders.count ? .folders : notIndexed > 0 ? .onlyProblems : .nothing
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
    #expect(complete.button == nil)
    #expect(complete.more == [.chooseFolders, .checkForChanges, .reindexEverything])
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
    #expect(paused.text == "Indexing is paused. 2 of 3 chosen folders indexed")
    // Even if nothing is left.
    let almostDone = status(try coverage(notIndexed: 0, job: .interrupted))
    #expect(almostDone.text == "Indexing is paused. 2 of 2 chosen folders indexed")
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

private func report(
    _ folders: Int, _ media: Int, of names: [String] = ["Travel"], hasSubfolders: Bool = false,
    hasUnreadable: Bool = false, left: LeftToIndex = .onlyProblems
) -> IndexingReport {
    IndexingReport(
        jobID: 1,
        // Those of the last run only.
        processedFolderCount: 1,
        indexedMediaCount: 90,
        indexed: IndexedFolders(
            names: names, hasSubfolders: hasSubfolders, hasUnreadable: hasUnreadable,
            left: left,
            folderCount: folders, photoAndVideoCount: media)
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
    #expect(announcement(false, finished: report(2, 5, left: .folders))
        == LibrarySummaryText.finishedText(report(2, 5, left: .folders)))
    #expect(announcement(false, job: .interrupted) == "Indexing paused")
    #expect(announcement(false, job: .queued) == "Indexing queued")
    #expect(announcement(false, hasError: true, job: .interrupted) == nil)
    #expect(announcement(false) == nil)
}

@Test func finishedTextNamesWhatIsIndexedAndWhatIsLeft() {
    func text(_ report: IndexingReport) -> String { LibrarySummaryText.finishedText(report) }
    let (folders, media) = (9_000.formatted(), 400_000.formatted())
    #expect(text(report(9_000, 400_000, hasSubfolders: true, left: .folders))
        == "“Travel” and its subfolders are indexed: \(folders) folders with \(media) photos and videos. "
            + "Other folders aren't indexed yet.")
    // What was just named isn't counted again.
    #expect(text(report(1, 1)) == "“Travel” is indexed: 1 photo or video.")
    #expect(text(report(2, 5, of: ["Family", "Travel"]))
        == "“Family” and “Travel” are indexed: 5 photos and videos.")
    #expect(text(report(2, 0, of: ["Family", "Travel"]))
        == "“Family” and “Travel” are indexed, without photos or videos.")
    #expect(text(report(5, 2, of: ["Family", "Travel"], hasSubfolders: true))
        == "“Family”, “Travel” and their subfolders are indexed: 5 folders with 2 photos and videos.")
    #expect(text(report(3, 2, of: ["A", "B", "C"])) == "3 folders are indexed: 2 photos and videos.")
    #expect(text(report(7, 2, of: ["A", "B", "C"], hasSubfolders: true))
        == "3 folders and their subfolders are indexed: 7 folders with 2 photos and videos.")
    #expect(text(report(9_000, 400_000, of: ["Library"], hasSubfolders: true, left: .nothing))
        == "Your whole library is indexed: \(folders) folders with \(media) photos and videos.")
}

@Test func finishedTextDoesNotCallIndexedWhatCouldNotBeRead() {
    func text(_ report: IndexingReport) -> String { LibrarySummaryText.finishedText(report) }
    #expect(text(report(2, 5, hasSubfolders: true, hasUnreadable: true))
        == "“Travel” and its subfolders are indexed as far as they could be read: 2 folders with 5 photos and videos.")
    #expect(text(report(1, 5, of: ["Family", "Travel"], hasUnreadable: true))
        == "“Family” and “Travel” are indexed as far as they could be read: 1 folder with 5 photos and videos.")
    #expect(text(report(0, 0, hasUnreadable: true, left: .folders))
        == "Indexing is done, but “Travel” couldn't be read. Other folders aren't indexed yet.")
    // The catalog couldn't be read again.
    #expect(text(IndexingReport(jobID: 1, processedFolderCount: 1, indexedMediaCount: 1)) == "Indexing is done.")
}

@MainActor
@Test func theMessageLetsMeChooseMoreFoldersOnlyIfSomeAreLeft() throws {
    let model = PreviewFixtures.makeModel()
    for isLeft in [true, false] {
        model.finishedIndexing = report(1, 1, left: isLeft ? .folders : .nothing)
        let window = try messageWindow(model)
        defer { window.close() }
        #expect(window.spokenNames(.button)
            == (isLeft ? ["Choose Folders…", "Dismiss Indexing Message"] : ["Dismiss Indexing Message"]))
        #expect(window.spokenNames(.staticText).contains(
            LibrarySummaryText.finishedText(try #require(model.finishedIndexing))))
    }
}

@Test func checkingForChangesKeepsTheCoverageAndTheButtons() throws {
    let idle = status(try coverage())
    let rescanning = status(try coverage(), isRescanning: true)
    #expect(rescanning.text == "Checking the open folder for changes. " + idle.text)
    #expect(rescanning.controls == idle.controls)
    #expect(rescanning.more == idle.more)
}

/// A picture can show that something changed in a subfolder, or in the folder of a photo in a smart collection.
@MainActor
@Test func theCheckOfAnotherFolderThanTheOpenOneNamesIt() async throws {
    let browser = try await ShuffledBrowser(order: .filename, showsSubfolders: true)
    defer { browser.remove() }
    let model = browser.model
    model.libraryWork.begin(.rescanningFolder)
    for (folder, name) in [(browser.trip, "the open folder"), (browser.other, "“Other”")] {
        model.shownCheck.rescannedFolderID = folder.id
        #expect(model.libraryStatus?.text.hasPrefix("Checking \(name) for changes") == true)
    }
}

private func statusDuringACheck(
    _ check: FolderCheck?, _ coverage: IndexCoverage, selection: LibraryIndexAction? = nil
) -> LibraryStatus {
    LibraryStatus(
        coverage: coverage, volume: .available, isIndexing: false, isRescanning: false,
        selection: selection, check: check
    )
}

/// Whoever started it: what ends a check is in the details.
@Test func aCheckLeavesTheButtonAlone() throws {
    let cases: [(IndexCoverage, LibraryIndexAction?, LibraryStatusControl?)] = [
        (try coverage(), selection, .start(selection)),
        (try coverage(), nil, .start(.chooseFolders)),
        (try coverage(notIndexed: 0), nil, nil),
        (try coverage(job: .interrupted), nil, .resume),
    ]
    let checks: [(FolderCheck, stop: LibraryStatusControl)] = [
        (.automatic, .stopRescan), (.user, .stopRescan), (.folders("“Italy”"), .stopFolderCheck),
        (.onlyReadingPhotos, .stopReading),
    ]
    for (coverage, selection, button) in cases {
        let idle = statusDuringACheck(nil, coverage, selection: selection)
        #expect(idle.button == button)
        for (check, stop) in checks {
            let checking = statusDuringACheck(check, coverage, selection: selection)
            #expect(checking.button == button)
            #expect(checking.others == idle.others + [stop])
            #expect(checking.more == idle.more)
        }
    }
    let idle = statusDuringACheck(nil, try coverage())
    #expect(statusDuringACheck(.automatic, try coverage()).text == "Checking for changes. " + idle.text)
}

/// It looks at no folder. It can be stopped too, and the button says what that stops.
@Test func readingPhotosIsNotCalledCheckingForChanges() throws {
    let idle = statusDuringACheck(nil, try coverage())
    let reading = statusDuringACheck(.onlyReadingPhotos, try coverage())
    #expect(reading.text
        == "Reading photos, so that labels and keywords follow them when they move. " + idle.text)
    #expect(LibraryStatusControl.stopReading.title == "Stop Reading Photos")
    let indexing = LibraryStatus(
        coverage: try coverage(), volume: .available, isIndexing: true, isRescanning: false, check: .onlyReadingPhotos
    )
    #expect(indexing.text == "Starting to index. Reading photos continues afterwards")
    #expect(indexing.controls == [.pause, .stopReading])
}

/// Choosing a folder again that can't be read doesn't help.
@Test func aFolderThatCouldNotBeReadIsNotLeftToChoose() throws {
    let failed = try Folder(
        id: 2, volumeID: 1, parentID: 1, path: try RelativePath("Library/A"), indexState: .notIndexed,
        failure: .permissionDenied)
    #expect(statusDuringACheck(nil, try coverage(notIndexed: 1, failedFolders: [failed])).button == nil)
    #expect(statusDuringACheck(nil, try coverage(notIndexed: 2, failedFolders: [failed])).controls
        == [.start(.chooseFolders)])
}

@Test func statusWithoutTheVolumeOffersToConnectIt() throws {
    let idle = status(try coverage(), volume: .unavailable)
    #expect(idle.controls == [.connect])
    #expect(idle.more.isEmpty)
    #expect(idle.text == "Volume unavailable. Choose Connect to connect it.")

    // Abandoning only changes the catalog, so it works without the volume.
    let paused = status(try coverage(job: .interrupted), volume: .unavailable)
    #expect(paused.controls == [.connect, .abandon])
    #expect(paused.text == "Indexing is paused. Connect the volume to resume it.")
}

@Test func aDriveThatIsAwayHasNoConnect() throws {
    let local = LibraryStatus(
        coverage: try coverage(), volume: .unavailable, isIndexing: false, isRescanning: false,
        volumeKind: .local)
    #expect(local.controls == [.checkVolume])
    #expect(local.text == "Volume unavailable. Connect the drive.")
}

@Test(arguments: [
    (VolumeConnecting.connecting, "Connecting to the volume. macOS may ask for your password."),
    (.failed(.mount(.noAnswer)), "Couldn't connect. The server didn't answer. Choose Connect to try again."),
    (.failed(.mount(.serverNotReached)), "Couldn't connect. The server can't be reached. Choose Connect to try again."),
    (.failed(.mount(.notAllowed)), "Couldn't connect. The server didn't accept the user name or password. Choose Connect to try again."),
    (.failed(.mount(.shareNotFound)), "Couldn't connect. The server has no such share. Choose Connect to try again."),
    (.failed(.mount(.other(-6600))), "Couldn't connect. macOS gave error -6600. Choose Connect to try again."),
    (.failed(.libraryNotFound), "Couldn't connect. macOS connected a share, but chidori can't find your library on it. Choose Connect to try again."),
])
func theStatusSaysHowConnectingGoes(connecting: VolumeConnecting, text: String) throws {
    for isIndexing in [false, true] {
        let shown = LibraryStatus(
            coverage: try coverage(), volume: .unavailable, isIndexing: isIndexing, isRescanning: false,
            connecting: connecting)
        #expect(shown.text.hasSuffix(text))
    }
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
        model.libraryWork.begin(.rescanningFolder)
        #expect(!model.canPerform(.abandon))
    }
}

/// What the toolbar says below the folder's name.
@Test func theSubtitleIsAboutTheOpenFolder() throws {
    func subtitle(
        _ mark: FolderMark? = .indexed, _ photos: String? = "240 photos", missesFolders: Bool = false,
        includesSubfolders: Bool = false
    ) -> String {
        LibrarySummaryText.subtitle(
            job: nil, volume: .available, isIndexing: false, progress: nil, mark: mark,
            missesFolders: missesFolders, photos: photos, includesSubfolders: includesSubfolders)
    }
    #expect(subtitle() == "240 photos")
    #expect(subtitle(includesSubfolders: true) == "240 photos · With subfolders")
    #expect(subtitle(.partlyIndexed) == "Partly indexed · 240 photos")
    #expect(subtitle(.needsALook(.missing), includesSubfolders: true) == "Missing · 240 photos · With subfolders")
    #expect(subtitle(.notIndexed, nil) == "Not indexed")
    // The photos of an indexed folder are still on their way.
    #expect(subtitle(.indexed, nil) == "Indexed")
    // A smart collection.
    #expect(subtitle(nil, "1 photo") == "1 photo")
    #expect(subtitle(nil, "1 photo", missesFolders: true) == "Not everything is indexed · 1 photo")
    // Nothing is open.
    #expect(subtitle(nil, nil) == "")
}

@Test func onlyTheVolumeAndMyIndexJobTakeThePlaceOfTheSubtitle() throws {
    func subtitle(
        job: IndexJobStatus? = nil, isAutomatic: Bool = false, volume: VolumeAvailability = .available,
        isIndexing: Bool = false, progress: IndexProgress? = nil
    ) throws -> String {
        LibrarySummaryText.subtitle(
            job: try coverage(job: job, isAutomatic: isAutomatic).activeJob, volume: volume, isIndexing: isIndexing,
            progress: progress, mark: .indexed, photos: "240 photos", includesSubfolders: false)
    }
    #expect(try subtitle(volume: .unavailable) == "Volume unavailable")
    #expect(try subtitle(job: .interrupted, volume: .unavailable) == "Volume unavailable")
    #expect(try subtitle(job: .queued) == "Indexing queued")
    // Left from a crash.
    #expect(try subtitle(job: .running) == "Indexing didn't finish")
    // I can pause both kinds.
    #expect(try subtitle(job: .interrupted) == "Indexing paused")
    #expect(try subtitle(job: .interrupted, isAutomatic: true) == "Indexing paused")

    // The details have a job that chidori started by itself.
    let some = IndexProgress(finishedFolderCount: 1, foundFolderCount: 2, mediaCount: 3)
    #expect(try subtitle(job: .queued, isAutomatic: true) == "240 photos")
    #expect(try subtitle(job: .running, isAutomatic: true) == "240 photos")
    #expect(try subtitle(job: .running, isAutomatic: true, isIndexing: true, progress: some) == "240 photos")
    // It goes on again.
    #expect(try subtitle(job: .interrupted, isAutomatic: true, isIndexing: true) == "240 photos")
    #expect(try subtitle(job: .interrupted, isIndexing: true) == "Starting to index")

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
    // They are in the details.
    #expect(try messageHeight(PreviewFixtures.makeFailedFoldersModel(
        nameConflicts: PreviewFixtures.nameConflicts()
    )) == 0)
    #expect(try messageHeight(PreviewFixtures.makeIndexingModel()) <= 52)
    #expect(try messageHeight(PreviewFixtures.makeDisconnectedModel()) <= 72)
}

@MainActor
@Test func theDetailsSayWhatTheToolbarHasNoRoomFor() throws {
    let model = PreviewFixtures.makeFailedFoldersModel(nameConflicts: PreviewFixtures.nameConflicts())
    let snapshot = try #require(model.currentSnapshot)
    let details = OffscreenWindow(LibraryDetails(model: model, snapshot: snapshot) { _ in })
    defer { details.close() }
    let texts = details.spokenNames(.staticText)
    let expected = [
        try #require(model.libraryStatus).coverage,
        "Folders: 1 not indexed",
        "Library/Photos",
        "Indexed · Red label · \(try #require(model.folderContents).snapshot.count) photos",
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
    let wait = "Note: " + LibrarySummaryText.notIndexedText(isRoot: true, chance: .afterUnfinishedJob)
    #expect(try texts(PreviewFixtures.makeNotIndexedModel(job: .interrupted)).contains(wait))
    #expect(try !texts(PreviewFixtures.makeDisconnectedModel()).contains { $0.contains("index job") })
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
    #expect(try buttons(PreviewFixtures.makeNotIndexedModel(volume: .unavailable)).contains("Connect"))

    let unloaded = PreviewFixtures.makeModel()
    unloaded.browserError = .loadFailed
    #expect(try buttons(unloaded) == ["Try Again to Load the Folder", "Dismiss Folder Message"])
}

@MainActor
@Test func aPausedJobCanBeResumedWhereTheWindowSpeaksOfIt() throws {
    let resume = LibraryStatusControl.resume.title
    let error = AppModel.IndexingActionError.volumeDisconnected
    let back = PreviewFixtures.makeNotIndexedModel(job: .interrupted)
    back.indexingError = error
    let messages = try messageWindow(back)
    defer { messages.close() }
    #expect(messages.spokenNames(.staticText).contains(
        error.kind.spoken("The volume disconnected while indexing. Choose Resume Indexing.")))
    // One for that message, and one for the folder, which has to wait for the paused job.
    #expect(messages.spokenNames(.button).filter { $0 == resume }.count == 2)

    // Dismissed, the folder still says why it has no photos.
    #expect(messages.pressButton("Dismiss Message about This Folder"))
    let photos = OffscreenWindow(FolderContentsView(model: back, snapshot: try #require(back.currentSnapshot)))
    defer { photos.close() }
    #expect(photos.spokenNames(.button).contains(resume))

    // Without the volume the button couldn't work, and the message says what has to be done first.
    let away = PreviewFixtures.makeNotIndexedModel(volume: .unavailable, job: .interrupted)
    away.indexingError = error
    let awayMessages = try messageWindow(away)
    defer { awayMessages.close() }
    #expect(awayMessages.spokenNames(.staticText).contains(error.kind.spoken(error.userMessage)))
    #expect(!awayMessages.spokenNames(.button).contains(resume))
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

    model.folderLabelError = .failed
    #expect(isShown("Problem: \(AppModel.FolderLabelError.failed.userMessage)"))
    #expect(window.pressButton("Dismiss Folder Label Message"))
    #expect(model.folderLabelError == nil)

    model.sortError = .notChanged(.sorting)
    #expect(isShown("Problem: \(AppModel.SortActionError.notChanged(.sorting).userMessage)"))
    #expect(window.pressButton("Dismiss Sort Message"))
    #expect(model.sortError == nil)

    model.browserError = .folderNotFound
    #expect(isShown("Problem: \(AppModel.BrowserError.folderNotFound.userMessage)"))
    #expect(window.pressButton("Dismiss Folder Message"))
    #expect(model.browserError == nil)

    model.browserError = .loadFailed
    #expect(isShown("Problem: \(AppModel.BrowserError.loadFailed.userMessage)"))
    #expect(window.pressButton("Dismiss Folder Message"))
    #expect(model.browserError == nil)

    model.backupFolderError = .notOnNAS
    #expect(isShown("Problem: \(BackupFolderActionError.notOnNAS.userMessage)"))
    #expect(window.pressButton("Dismiss Message about Backups"))
    #expect(model.backupFolderError == nil)

    model.rootFolderError = .rootAlreadyExists
    #expect(isShown("Note: \(AppModel.RootFolderActionError.rootAlreadyExists.userMessage)"))
    #expect(window.pressButton("Dismiss Root Folder Message"))
    #expect(model.rootFolderError == nil)
}

@MainActor
@Test func aMessageAboutTheOpenFolderCanBeDismissed() throws {
    let model = PreviewFixtures.makeFailedFoldersModel(failure: .timedOut)
    let window = try messageWindow(model)
    defer { window.close() }
    let text = "Problem: " + LibrarySummaryText.failureNotice(.timedOut, showsItems: true)
    #expect(window.spokenNames(.staticText).contains(text))
    #expect(window.pressButton("Dismiss Message about This Folder"))
    #expect(!window.spokenNames(.staticText).contains(text))
    #expect(model.openFolderNotice?.message == .timedOut, "the folder is as before")
}

/// Until indexing is done, a gray button would need another line that explains it.
@MainActor
@Test(arguments: [(true, IndexChance.afterIndexing), (false, .now)])
func tryAgainIsThereOnlyWhenItWorks(isIndexing: Bool, chance: IndexChance) throws {
    let model = PreviewFixtures.makeFailedFoldersModel(failure: .timedOut)
    if isIndexing {
        model.libraryWork.begin(.indexing)
    } else {
        model.libraryWork.end(.indexing)
    }
    let window = try messageWindow(model)
    defer { window.close() }
    let aboutFolder = window.spokenNames(.staticText).filter { $0.contains("folder took") || $0.contains("Indexing is in progress") }
    #expect(aboutFolder == ["Problem: " + LibrarySummaryText.failureNotice(.timedOut, showsItems: true, chance: chance)])
    #expect(window.spokenNames(.button).contains("Try Again to Read Photos") == !isIndexing)
}

/// Otherwise it would look like a folder that has no photos.
@MainActor
@Test func aFolderWithoutPhotosStillSaysWhyAfterDismissing() throws {
    let model = PreviewFixtures.makeFailedFoldersModel(selection: .archive, failure: .permissionDenied)
    let notice = try #require(model.openFolderNotice)
    let window = OffscreenWindow(FolderContentsView(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    #expect(!window.spokenNames(.staticText).contains(notice.text))
    #expect(window.pressButton("Dismiss Message about This Folder"))
    #expect(!window.spokenNames(.staticText).contains("Problem: \(notice.text)"))
    #expect(window.spokenNames(.staticText).contains(notice.text))
    #expect(window.spokenNames(.button).filter { $0.hasPrefix("Try Again to Read") }.count == 1)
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

    #expect(LibrarySummaryText.staleText(wasFinished: false, chance: .withoutVolume) == "Partly indexed.")
    #expect(LibrarySummaryText.staleText(wasFinished: true, chance: .withoutVolume)
        == "May have changed. The photos below were indexed earlier.")

    // A folder that couldn't be read. The count of all of them is in the toolbar.
    let failed = PreviewFixtures.makeFailedFoldersModel(failure: .timedOut)
    let dismiss = "Dismiss Message about This Folder"
    #expect(try messageWindow(failed).spokenNames(.button)
        == ["Try Again to Read Photos", dismiss])
    let snapshot = try #require(failed.currentSnapshot)
    let status = try #require(snapshot.volumeStatus)
    failed.currentSnapshot = LibrarySnapshot(
        rootFolder: snapshot.rootFolder, coverage: snapshot.coverage,
        volumeStatus: VolumeStatus(volumeID: status.volumeID, identity: status.identity, availability: .unavailable)
    )
    #expect(try messageWindow(failed).spokenNames(.button) == ["Connect", dismiss])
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

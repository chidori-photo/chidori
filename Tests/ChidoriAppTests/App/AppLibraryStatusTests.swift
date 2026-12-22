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
    job: IndexJobStatus? = nil
) throws -> IndexCoverage {
    try IndexCoverage(
        rootID: 1,
        indexedFolderCount: indexed,
        indexingFolderCount: 0,
        staleFolderCount: 0,
        notIndexedFolderCount: notIndexed,
        activeJob: job.map { IndexJob(id: 1, rootID: 1, scope: .everything, status: $0) }
    )
}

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
        isRescanning: isRescanning
    )
}

@Test func statusOffersWhatFitsTheMoment() throws {
    let idle = status(try coverage())
    #expect(idle.controls == [.start(.chooseFolders)])
    #expect(idle.more == [.checkForChanges, .indexRemaining, .reindexEverything])

    let running = status(try coverage(job: .running), isIndexing: true)
    #expect(running.controls == [.pause])
    #expect(running.more.isEmpty)
    #expect(running.text == "Partial coverage: 2 of 3 folders indexed, indexing in progress")
    // The job is saved a moment after indexing starts.
    let starting = status(try coverage(), isIndexing: true)
    #expect(starting.controls == [.pause])
    #expect(starting.text == running.text)

    let paused = status(try coverage(job: .interrupted))
    #expect(paused.controls == [.resume, .abandon])
    #expect(paused.more.isEmpty)
    #expect(paused.text == "Partial coverage: 2 of 3 folders indexed, indexing paused")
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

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

    let paused = status(try coverage(job: .interrupted))
    #expect(paused.controls == [.resume, .abandon])
    #expect(paused.more.isEmpty)

    let rescanning = status(try coverage(), isRescanning: true)
    #expect(rescanning.controls.isEmpty)
    #expect(rescanning.more.isEmpty)
    #expect(rescanning.text == "Checking folders for changes")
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
    // One more line for a problem.
    #expect(try barHeight(PreviewFixtures.makeDisconnectedModel()) <= 112)
    #expect(try barHeight(PreviewFixtures.makeFailedFoldersModel(
        nameConflicts: PreviewFixtures.nameConflicts()
    )) <= 112)
}
#endif

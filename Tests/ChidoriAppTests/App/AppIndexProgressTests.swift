// Covers the job's progress in features/indexing/indexing-flow.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let rootPath = "/Volumes/Test/Library"

@MainActor
private func openLibrary(in directory: URL, decoder: any ImageDecoder) async throws -> AppModel {
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem([
            rootPath: [
                FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            ],
        ]),
        decoder: decoder
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    return model
}

@MainActor
@Test func finishedJobIsReportedUntilDismissedOrAnotherStarts() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let reads = HeldReads()
    defer { reads.release() }
    let model = try await openLibrary(in: directory, decoder: reads.decoder)
    #expect(model.finishedIndexing == nil)

    await model.indexEverything()
    #expect(model.finishedIndexing?.processedFolderCount == 1)
    #expect(model.finishedIndexing?.indexed == IndexedFolders(
        names: ["Library"], left: .nothing, folderCount: 1, photoAndVideoCount: 1))
    #expect(model.indexProgress == nil)
    await model.refreshLibrary()
    #expect(model.finishedIndexing != nil)
    model.dismissFinishedIndexing()
    #expect(model.finishedIndexing == nil)

    await model.indexEverything()
    #expect(model.finishedIndexing != nil)
    reads.hold()
    let run = Task { await model.indexEverything() }
    // Progress shows up while the photo is still being read.
    await waitUntil { model.indexProgress != nil }
    #expect(model.finishedIndexing == nil)
    #expect(model.indexProgress?.foundFolderCount == 1)

    model.cancelIndexing()
    await run.value
    #expect(model.finishedIndexing == nil)
    #expect(model.indexProgress == nil)
    #expect(model.currentSnapshot?.coverage?.activeJob?.status == .interrupted)

    reads.release()
    await model.resumeIndexing()
    #expect(model.finishedIndexing?.indexed?.left == .nothing)
    // Both messages close with Escape, so an error replaces this one.
    model.indexingError = .failed
    #expect(model.finishedIndexing == nil)
}

import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

@MainActor
@Test func liveIndexingRefreshPreservesLazyLoadedPagesAndSelection() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var entries: [FileEntry] = []
    entries += (0..<200).map { index in
        FileEntry(
            name: String(format: "a%03d.jpg", index),
            kind: .regularFile,
            fileSize: 100,
            modifiedAt: 1_000
        )
    }
    entries += (0..<200).map { index in
        FileEntry(
            name: String(format: "b%03d.jpg", index),
            kind: .regularFile,
            fileSize: 100,
            modifiedAt: 1_000
        )
    }
    entries.append(FileEntry(name: "slow.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000))
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library": entries])
    let reads = BatchedReads()
    defer { reads.releaseAll() }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        decoder: reads.decoder,
        folderPageSize: 2
    )
    try addLibraryRoot(to: environment)
    let model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5))
    await model.start()
    let task = Task { await model.indexEverything() }
    await waitUntil {
        model.folderContents?.folder?.indexState == .indexing
            && model.folderContents?.snapshot.itemIDs.count == 200
    }
    let ids = try #require(model.folderContents?.snapshot.itemIDs)
    // Reading ids[5] below would otherwise crash all tests, not fail this one.
    try #require(ids.count == 200)
    #expect(model.folderContents?.items.count == 2)

    // A refresh drops a read that is still running, and cells then ask again.
    await waitUntil {
        model.loadItemsIfNeeded(ids: [ids[5]])
        return model.folderContents?.items.contains { $0.id == ids[5] } == true
    }
    let selected = ids[5]
    model.selectItem(selected)

    reads.releaseSecondBatch()
    await waitUntil { model.folderContents?.snapshot.itemIDs.count == 400 }
    #expect(model.folderContents?.snapshot.itemIDs.count == 400)
    #expect(model.selectedItemID == selected)
    #expect(model.folderContents?.items.map(\.id) == [ids[0], ids[1], selected])

    model.cancelIndexing()
    await task.value
    #expect(!model.isIndexing)
}

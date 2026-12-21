import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private func indexedFiveItemFolder() async throws -> (AppEnvironment, Folder, URL) {
    let directory = try makeTemporaryDirectory()
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let entries = ["a.jpg", "b.jpg", "c.jpg", "d.jpg", "e.jpg"].map {
        FileEntry(name: $0, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
    }
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library/Photos": entries])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem,
        folderPageSize: 2
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexSubtrees.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    _ = try await environment.indexer.runNextJob()
    let folder = try #require(
        try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Photos" }
    )
    return (environment, folder, directory)
}

@MainActor
@Test func appModelLoadsSnapshotAndLazilyMergesRequestedItems() async throws {
    let (environment, folder, directory) = try await indexedFiveItemFolder()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(openEnvironment: { environment })
    await model.start()
    await model.selectFolder(folder.id)

    let initial = try #require(model.folderContents)
    #expect(initial.snapshot.itemIDs.count == 5)
    #expect(initial.items.map(\.displayName) == ["a.jpg", "b.jpg"])

    let ids = initial.snapshot.itemIDs
    model.loadItemsIfNeeded(ids: [ids[2], ids[4]])
    await waitUntil { model.folderContents?.items.count == 4 }
    #expect(model.folderContents?.items.map(\.displayName) == ["a.jpg", "b.jpg", "c.jpg", "e.jpg"])

    let coordinator = ThumbnailGridView.Coordinator(model: model, isHorizontal: false)
    let collectionView = NSCollectionView()
    coordinator.collectionView = collectionView
    coordinator.update(
        folderID: folder.id,
        snapshot: initial.snapshot,
        items: initial.items,
        states: model.thumbnailStates,
        selectedItemID: nil,
        accessibilityLabel: "Grid"
    )
    #expect(coordinator.collectionView(collectionView, numberOfItemsInSection: 0) == 5)
    coordinator.tearDown()
}

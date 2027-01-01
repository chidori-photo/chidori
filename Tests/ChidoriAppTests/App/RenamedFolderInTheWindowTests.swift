// Covers "The open folder gets its new name in place" in features/indexing/missing-files-and-folders.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// Opening the folder only makes it wait. The window then has to start the check that compares it, show what that
/// found, and save the new path for the next launch.
@MainActor
@Test func theOpenFolderGetsItsNewNameInPlace() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = "/Volumes/Test/Library"
    func photo(_ name: String) -> FileEntry {
        FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
    }
    let photos = ["a.jpg", "b.jpg"].map(photo)
    let nas = FakeFileSystem([
        root: [photo("r.jpg"), FileEntry(name: "Trip", kind: .directory)], root + "/Trip": photos,
    ])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("catalog.sqlite"), fileSystem: nas, decoder: FakeDecoder())
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let trip = try #require(try environment.catalogStore.folders().first { $0.path.displayPath == "Library/Trip" })
    let item = try #require(try environment.catalogStore.mediaItems(inFolder: trip.id).first { $0.displayName == "b.jpg" })

    let store = BrowserStateStore.ephemeral()
    func start() async -> AppModel {
        let model = AppModel(
            openEnvironment: { environment }, browserStateStore: store, browserStateSaveDelay: .milliseconds(1))
        await model.start()
        return model
    }
    let model = await start()
    await model.selectFolder(trip.id)
    model.selectItem(item.id)
    model.recordScrollAnchor(BrowserScrollAnchor(itemID: item.id, offsetX: 0, offsetY: 7), for: .grid)

    nas.setListing([photo("r.jpg"), FileEntry(name: "Rome", kind: .directory)], at: root)
    nas.setListing(photos, at: root + "/Rome")
    nas.setFailure(.notFound, at: root + "/Trip")
    await model.selectFolder(trip.id)
    await waitUntil { model.openName == "Rome" }

    #expect(model.openName == "Rome")
    #expect(model.selectedFolderID == trip.id)
    #expect(model.selectedItemID == item.id)
    #expect(model.folderContents?.items.map(\.isMissing) == [false, false])
    #expect(model.folderRows.map(\.folder.displayName) == ["Library", "Rome"])
    #expect(model.rescanError == nil)
    await waitUntil { store.load()?.folderCanonicalKey == "library/rome" }

    let next = await start()
    #expect(next.openName == "Rome")
    #expect(next.selectedItemID == item.id)
    #expect(next.gridScrollRestore?.anchor.offsetY == 7)
}

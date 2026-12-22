import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

// Steps for "Folder tree follows changes while the user browses" in
// features/browsing/library-browser.feature.

/// Where the array keeps its elements in memory. Two arrays share an address
/// only while one is an unmodified copy of the other, so this tells a reused
/// tree from an equal one that was built again.
private func storageAddress(of nodes: [OutlineNodeSnapshot<Int64>]) -> UnsafeRawPointer? {
    nodes.withUnsafeBytes { $0.baseAddress }
}

@MainActor
@Test func selectingAFolderReusesTheFolderTree() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let photos = FileEntry(name: "Photos", kind: .directory, fileSize: nil, modifiedAt: 1_000)
    let zebras = FileEntry(name: "Zebras", kind: .directory, fileSize: nil, modifiedAt: 1_000)
    let fileSystem = FakeFileSystem(["/Volumes/Test/Library": [photos, zebras]])
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: fileSystem
    )
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let model = AppModel(openEnvironment: { environment }, scheduledRescansEnabled: false)
    await model.start()

    let before = model.folderNodes
    #expect(before.first?.children.map(\.title) == ["Photos", "Zebras"])
    let photosID = try #require(before.first?.children.first?.id)

    await model.selectFolder(photosID)
    #expect(model.selectedFolderID == photosID)
    #expect(storageAddress(of: model.folderNodes) == storageAddress(of: before))

    // A tree that is kept must still follow every change to the folders.
    await model.setFolderLabel(.red, for: photosID)
    #expect(model.folderNodes.first?.children.first?.detail == "Indexed · Red label")

    let added = FileEntry(name: "Added", kind: .directory, fileSize: nil, modifiedAt: 1_000)
    fileSystem.setListing([added, photos, zebras], at: "/Volumes/Test/Library")
    let rootID = try #require(before.first?.id)
    await model.selectFolder(rootID)
    #expect(model.folderNodes.first?.children.map(\.title) == ["Added", "Photos", "Zebras"])
    #expect(model.folderNodes.first?.children.first?.detail == "Not indexed")

    let addedID = try #require(model.folderNodes.first?.children.first?.id)
    await model.indexFolder(addedID)
    #expect(model.folderNodes.first?.children.first?.detail == "Indexed")
}

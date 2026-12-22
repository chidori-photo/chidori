// Covers the folder choice in features/indexing/indexing-flow.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let rootPath = "/Volumes/Test/Library"

private func photo(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

/// A library with a root folder, where the picker returns `names` inside it.
@MainActor
private func openLibrary(
    in directory: URL,
    choosing names: [String],
    mountPath: String? = "/Volumes/Test"
) async throws -> (model: AppModel, picker: FakeFolderPicker) {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    var outcomes: [String: Result<FolderLocation, FolderLocationError>] = [:]
    var listing: [String: [FileEntry]] = [:]
    for name in names {
        let path = "\(rootPath)/\(name)"
        outcomes[path] = .success(FolderLocation(
            volumeIdentity: identity,
            relativePath: try RelativePath("Library/\(name)")
        ))
        listing[path] = [photo("\(name).jpg")]
    }
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem(listing),
        mountResolver: FakeMountResolver(path: mountPath),
        folderLocationResolver: FakeFolderLocationResolver(outcomes: outcomes)
    )
    try addLibraryRoot(to: environment)
    let picker = FakeFolderPicker(multiple: [
        names.map { URL(fileURLWithPath: "\(rootPath)/\($0)", isDirectory: true) },
    ])
    let model = AppModel(
        openEnvironment: { environment },
        folderPicker: picker,
        pollInterval: .milliseconds(5)
    )
    await model.start()
    return (model, picker)
}

@MainActor
@Test func choosingFoldersStartsInTheRootFolder() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (model, picker) = try await openLibrary(in: directory, choosing: ["Trip"])

    await model.chooseFoldersToIndex()
    #expect(picker.rootURLs.map(\.path) == [rootPath])
}

@MainActor
@Test func choosingFoldersWithoutTheVolumeExplainsItInstead() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let (model, picker) = try await openLibrary(in: directory, choosing: ["Trip"], mountPath: nil)

    await model.chooseFoldersToIndex()
    #expect(picker.multipleCallCount == 0)
    #expect(model.indexingError == .volumeUnavailable)
    #expect(!model.isChoosingIndexFolders)
}

@MainActor
@Test func firstChosenFolderOpensSoItsPhotosAppear() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    // Not in alphabetical order: the first one chosen is indexed first.
    let (model, _) = try await openLibrary(in: directory, choosing: ["Trip", "Archive"])
    #expect(model.folderContents?.folder.displayName == "Library")

    await model.chooseFoldersToIndex()
    #expect(model.indexingError == nil)
    #expect(model.folderContents?.folder.displayName == "Trip")
    #expect(model.folderContents?.items.map(\.displayName) == ["Trip.jpg"])
}

@Test func onlyFoldersInsideTheRootCanBeChosen() {
    func position(_ path: String) -> IndexFolderPosition {
        IndexFolderPosition(
            of: URL(fileURLWithPath: path, isDirectory: true),
            root: URL(fileURLWithPath: rootPath, isDirectory: true)
        )
    }
    #expect(position("/Volumes/Test/Library/Trip/Day 1") == .inside)
    #expect(position("/volumes/test/library/Trip") == .inside)
    #expect(position("/Volumes/Test/Library") == .root)
    #expect(position("/Volumes/Test") == .above)
    #expect(position("/Volumes/Test/Library 2") == .outside)
    #expect(position("/Volumes/Other/Library/Trip") == .outside)
}

private func coverage(indexed: Int, stale: Int = 0, notIndexed: Int = 0) throws -> IndexCoverage {
    try IndexCoverage(
        rootID: 1,
        indexedFolderCount: indexed,
        indexingFolderCount: 0,
        staleFolderCount: stale,
        notIndexedFolderCount: notIndexed,
        activeJob: nil
    )
}

@Test func choosingFoldersIsSuggestedUntilEverythingIsIndexed() throws {
    let fresh = LibraryIndexActions(coverage: try coverage(indexed: 0, notIndexed: 1))
    #expect(fresh.primary == .chooseFolders)
    #expect(fresh.more == [.indexEverything])

    let partial = LibraryIndexActions(coverage: try coverage(indexed: 3, stale: 1, notIndexed: 1))
    #expect(partial.primary == .chooseFolders)
    #expect(partial.more == [.checkForChanges, .indexRemaining, .reindexEverything])

    let complete = LibraryIndexActions(coverage: try coverage(indexed: 5))
    #expect(complete.primary == .checkForChanges)
    #expect(complete.more == [.chooseFolders, .reindexEverything])
}

@Test func onlyActionsThatMayReadTheWholeLibraryAskFirst() {
    #expect(LibraryIndexAction.indexEverything.needsConfirmation)
    #expect(LibraryIndexAction.reindexEverything.needsConfirmation)
    #expect(LibraryIndexAction.indexRemaining.needsConfirmation)
    #expect(!LibraryIndexAction.chooseFolders.needsConfirmation)
    #expect(!LibraryIndexAction.checkForChanges.needsConfirmation)
}

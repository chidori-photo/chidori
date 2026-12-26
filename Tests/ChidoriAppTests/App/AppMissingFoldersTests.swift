// Covers the folder tree in features/indexing/missing-files-and-folders.feature
// and missing folders in features/app/scheduled-rescans.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let libraryPath = "/Volumes/Test/Library"

private func file(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

private func directory(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .directory)
}

/// An indexed library with an empty folder, one with a photo and a subfolder,
/// and one that comes after them.
@MainActor
private struct IndexedLibrary {
    let directoryURL: URL
    let fileSystem = FakeFileSystem([
        libraryPath: [directory("Empty"), directory("Trip"), directory("Zoo")],
        libraryPath + "/Trip": [directory("Day"), file("a.jpg")],
        libraryPath + "/Trip/Day": [file("b.jpg")],
        libraryPath + "/Zoo": [file("z.jpg")],
    ])
    let environment: AppEnvironment
    let model: AppModel

    init() async throws {
        directoryURL = try makeTemporaryDirectory()
        // The folder that the dialog for indexing returns.
        let pickedURL = URL(fileURLWithPath: libraryPath + "/Trip", isDirectory: true)
        let environment = try makeTestEnvironment(
            databaseURL: directoryURL.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            folderLocationResolver: FakeFolderLocationResolver(outcomes: [
                pickedURL.path: .success(FolderLocation(
                    volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
                    relativePath: try RelativePath("Library/Trip")
                )),
            ])
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        model = AppModel(
            openEnvironment: { environment },
            folderPicker: FakeFolderPicker(multiple: [[pickedURL]]),
            scheduledRescansEnabled: false
        )
        await model.start()
    }

    func remove() {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// Deletes `Empty` and `Trip` on the NAS.
    func deleteFolders() {
        fileSystem.setListing([directory("Zoo")], at: libraryPath)
        for name in ["Empty", "Trip", "Trip/Day"] {
            fileSystem.setFailure(.notFound, at: libraryPath + "/" + name)
        }
    }

    func restoreFolders() {
        fileSystem.setListing([directory("Empty"), directory("Trip"), directory("Zoo")], at: libraryPath)
        for name in ["Empty", "Trip", "Trip/Day"] {
            fileSystem.setFailure(nil, at: libraryPath + "/" + name)
        }
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try environment.catalogStore.folders().first { $0.path.displayPath == path })
    }

    /// What VoiceOver reads for the folders below the root folder.
    var tree: [String] {
        func texts(_ nodes: [OutlineNodeSnapshot<Int64>]) -> [String] {
            nodes.flatMap { [$0.accessibilityLabel] + texts($0.children) }
        }
        return texts(model.folderNodes.first?.children ?? [])
    }
}

@MainActor
@Test func scheduledRescanShowsDeletedFoldersAsMissingUntilTheyAreBack() async throws {
    let library = try await IndexedLibrary()
    defer { library.remove() }
    #expect(library.tree == ["Empty, Indexed", "Trip, Indexed", "Day, Indexed", "Zoo, Indexed"])

    library.deleteFolders()
    library.fileSystem.setListing([file("new.jpg"), file("z.jpg")], at: libraryPath + "/Zoo")
    #expect(await library.model.rescanIndexedFolders())

    // `Empty` had nothing to keep. The folders after the missing ones were
    // checked too.
    #expect(library.model.rescanError == nil)
    #expect(library.tree == ["Trip, Missing", "Day, Missing", "Zoo, Indexed"])
    let zoo = try library.folder("Library/Zoo")
    #expect(try library.environment.catalogStore.mediaItems(inFolder: zoo.id).count == 2)

    library.restoreFolders()
    #expect(await library.model.rescanIndexedFolders())
    #expect(library.tree == ["Empty, Indexed", "Trip, Indexed", "Day, Indexed", "Zoo, Indexed"])
    let trip = try library.folder("Library/Trip")
    #expect(try library.environment.catalogStore.mediaItems(inFolder: trip.id).map(\.isMissing) == [false])
}

/// The folder is found before the root folder is listed, which would bring it back too.
@MainActor
@Test func scheduledRescanLooksForMissingFoldersByItself() async throws {
    let library = try await IndexedLibrary()
    defer { library.remove() }
    library.deleteFolders()
    await library.model.rescanIndexedFolders()

    library.restoreFolders()
    let catalog = library.environment.catalogStore
    let tripID = try library.folder("Library/Trip").id
    let foundBefore = OpenCounter()
    library.fileSystem.setBeforeListing { path in
        if path == libraryPath, (try? catalog.folder(id: tripID))?.isMissing == false {
            foundBefore.increment()
        }
    }
    #expect(await library.model.rescanIndexedFolders())

    #expect(foundBefore.value == 1)
    #expect(library.tree.contains("Trip, Indexed"))
    #expect(library.tree.contains("Day, Indexed"))
}

@MainActor
@Test func missingFolderShowsItsItemsButIsNeitherCheckedNorIndexed() async throws {
    let library = try await IndexedLibrary()
    defer { library.remove() }
    library.deleteFolders()
    await library.model.rescanIndexedFolders()
    library.fileSystem.resetCalls()

    let trip = try library.folder("Library/Trip")
    await library.model.selectFolder(trip.id)

    #expect(library.fileSystem.listedPaths.isEmpty)
    #expect(library.model.rescanError == nil)
    let contents = try #require(library.model.folderContents)
    #expect(contents.folder.id == trip.id)
    #expect(contents.items.map(\.isMissing) == [true])
    #expect(library.model.openFolderMark?.text == "Missing")
    #expect(library.model.folderList.indexAction(for: [contents.folder.id]) == nil)
    #expect(FolderContentsView.showsItems(of: contents))

    let zoo = try library.folder("Library/Zoo")
    #expect(library.model.folderList.indexAction(for: [zoo.id]) != nil)
}

@MainActor
@Test func openingADeletedFolderShowsItAsMissing() async throws {
    let library = try await IndexedLibrary()
    defer { library.remove() }
    library.deleteFolders()

    await library.model.selectFolder(try library.folder("Library/Trip").id)
    #expect(library.model.rescanError == nil)
    #expect(library.tree == ["Empty, Indexed", "Trip, Missing", "Day, Missing", "Zoo, Indexed"])
    #expect(library.model.folderContents?.folder.isMissing == true)
    #expect(library.model.folderContents?.items.map(\.isMissing) == [true])

    // This one disappears from the tree, so the root folder is shown instead.
    await library.model.selectFolder(try library.folder("Library/Empty").id)
    #expect(library.tree == ["Trip, Missing", "Day, Missing", "Zoo, Indexed"])
    #expect(library.model.selectedFolderID == 1)
    #expect(library.model.folderContents?.folder.id == 1)
}

@MainActor
@Test func missingFolderPickedForIndexingExplainsWhatToDo() async throws {
    let library = try await IndexedLibrary()
    defer { library.remove() }
    library.deleteFolders()
    await library.model.rescanIndexedFolders()
    library.fileSystem.resetCalls()

    await library.model.chooseFoldersToIndex()
    #expect(library.model.indexingError == .folderMissing)
    #expect(library.model.indexingError?.userMessage.contains("Check for Changes") == true)
    #expect(library.fileSystem.listedPaths.isEmpty)
    #expect(try library.environment.catalogStore.activeIndexJob() == nil)
}

@MainActor
@Test func onlyIndexedFolderCanBeCheckedForAfterItWentMissing() async throws {
    let library = try await IndexedLibrary()
    defer { library.remove() }
    let catalog = try #require(library.environment.catalogStore as? any CatalogWriter)
    for path in ["Library", "Library/Empty", "Library/Trip/Day", "Library/Zoo"] {
        _ = try catalog.markFolderStale(folderID: library.folder(path).id)
    }
    library.deleteFolders()
    await library.model.selectFolder(try library.folder("Library/Trip").id)
    let coverage = try #require(library.model.currentSnapshot?.coverage)
    #expect(coverage.indexedFolderCount == 0)
    #expect(LibraryIndexActions(coverage: coverage).primary == .checkForChanges)

    library.restoreFolders()
    #expect(await library.model.rescanIndexedFolders())
    #expect(library.tree.contains("Trip, Indexed"))
}

@Test func missingFolderNamesItsColorLabelInTheTree() throws {
    let folder = try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/Trip"),
        indexState: .stale,
        colorLabel: .red,
        isMissing: true
    )
    let nodes = FolderList(rows: [LibraryFolderRow(folder: folder, depth: 0)]).nodes
    #expect(nodes.first?.accessibilityLabel == "Trip, Missing, Red label")
}

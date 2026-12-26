// Covers what is left to index in features/indexing/indexing-flow.feature.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let root = "/Volumes/Test/Library"
private let othersAreLeft = " Other folders aren't indexed yet."

private func folder(_ name: String) -> FileEntry { FileEntry(name: name, kind: .directory) }
private func file(_ name: String) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
}

/// The folders Travel, with a photo and one more in Rome, and Work, with one photo. Nothing is
/// indexed.
@MainActor
private struct Library {
    let directory: URL
    let fileSystem = FakeFileSystem([
        root: [folder("Travel"), folder("Work")],
        root + "/Travel": [folder("Rome"), file("a.jpg"), file("notes.txt")],
        root + "/Travel/Rome": [file("r.jpg")],
        root + "/Work": [file("w.jpg")],
    ])
    let environment: AppEnvironment
    let model: AppModel

    init() async throws {
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"), fileSystem: fileSystem)
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = AppModel(
            openEnvironment: { environment }, pollInterval: .milliseconds(5), folderListInterval: .zero,
            scheduledRescansEnabled: false, pauseBetweenPhotoCounts: {})
        await model.start()
    }

    var writer: any CatalogWriter {
        get throws { try #require(environment.catalogStore as? any CatalogWriter) }
    }

    func known(_ path: String) throws -> Folder {
        try #require(try environment.catalogStore.folders().first { $0.path.displayPath == path })
    }

    /// As when the user expands the top folder, which finds those in it.
    func expandTopFolder() async throws {
        #expect(await model.listSubfolders(of: try known("Library").id))
    }

    func index(_ name: String) async throws {
        await model.indexFolders([try known("Library/" + name).id])
    }

    /// The catalog has a photo that is directly in this folder.
    func storePhoto(in folder: Folder) throws {
        try writer.upsertMediaItems([MediaItemDraft(
            volumeID: folder.volumeID, folderID: folder.id, kind: .photo,
            path: try RelativePath(folder.path.displayPath + "/early.jpg"),
            metadata: .photo(try PhotoMetadata()), fileSize: 100, modifiedAt: 1_000, dateAdded: 1)])
    }

    var message: String? { model.finishedIndexing.map(LibrarySummaryText.finishedText) }
    var suggested: LibraryStatusControl? { model.libraryStatus?.controls.first }

    /// What the message lets the user do.
    func messageButtons() throws -> [String] {
        let window = OffscreenWindow(
            LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
        defer { window.close() }
        return window.spokenNames(.button)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The user never chooses the top folder itself, and it has no photos of its own.
@MainActor
@Test func theWholeLibraryIsIndexedOnceAllFoldersInTheTopFolderAre() async throws {
    let library = try await Library()
    defer { library.remove() }
    try await library.expandTopFolder()
    try await library.index("Travel")
    #expect(library.message
        == "“Travel” and its subfolders are indexed: 2 folders with 2 photos and videos." + othersAreLeft)
    #expect(library.suggested == .start(.chooseFolders))
    #expect(try library.messageButtons() == ["Choose Folders…", "Dismiss Indexing Message"])

    try await library.index("Work")
    #expect(library.message == "Your whole library is indexed: 3 folders with 3 photos and videos.")
    #expect(library.suggested == .start(.checkForChanges))
    #expect(library.model.libraryStatus?.highlightedControl == nil)
    #expect(try library.messageButtons() == ["Dismiss Indexing Message"])
    // The details say the same.
    #expect(library.model.libraryStatus?.text == "Your whole library is indexed (3 folders)")
    let coverage = try #require(library.model.currentSnapshot?.coverage)
    #expect(LibrarySummaryText.coverageDetails(coverage)
        == "Indexed 3 · Indexing or waiting 0 · Stale 0 · Not indexed 0 · Remaining 0")
}

/// An earlier job got only a part of them.
@MainActor
@Test func onlyThePhotosInTheTopFolderCanBeLeft() async throws {
    let library = try await Library()
    defer { library.remove() }
    try await library.expandTopFolder()
    try library.storePhoto(in: library.known("Library"))
    library.fileSystem.setListing([folder("Travel"), folder("Work"), file("early.jpg")], at: root)
    try await library.index("Travel")
    try await library.index("Work")
    #expect(library.message == "“Work” is indexed: 1 photo or video."
        + " Only the photos directly in “Library” aren't indexed yet.")
    #expect(library.suggested == .start(.checkForChanges))
    #expect(try library.messageButtons() == ["Index Remaining…", "Dismiss Indexing Message"])
    #expect(library.model.canPerform(.start(.indexRemaining)))
    #expect(library.model.libraryStatus?.text == "Everything you chose is indexed (3 folders)")

    await library.model.indexRemaining()
    #expect(library.message == "Your whole library is indexed: 4 folders with 4 photos and videos.")
    #expect(library.suggested == .start(.checkForChanges))
}

/// The user chose Travel in the file dialog and never expanded the top folder. So chidori
/// doesn't know Work, and can't know that nothing is left.
@MainActor
@Test func foldersCanBeLeftThatNobodyHasSeenYet() async throws {
    let library = try await Library()
    defer { library.remove() }
    let top = try library.known("Library")
    _ = try library.writer.upsertFolder(
        volumeID: top.volumeID, parentID: top.id, path: try RelativePath("Library/Travel"), indexState: .notIndexed)
    try await library.index("Travel")
    #expect(library.message
        == "“Travel” and its subfolders are indexed: 2 folders with 2 photos and videos." + othersAreLeft)
    #expect(library.suggested == .start(.chooseFolders))
}

/// It has some photos, so it is `stale`, but it was never completely indexed.
@MainActor
@Test func anAbandonedFolderIsLeftInTheMessageAndInTheToolbar() async throws {
    let library = try await Library()
    defer { library.remove() }
    library.fileSystem.setListing([folder("Travel")], at: root)
    await library.model.indexEverything()
    #expect(library.suggested == .start(.checkForChanges))

    let top = try library.known("Library")
    let work = try library.writer.upsertFolder(
        volumeID: top.volumeID, parentID: top.id, path: try RelativePath("Library/Work"), indexState: .notIndexed)
    _ = try library.environment.chooseIndexScope.execute(.folders([work.id]))
    _ = try library.writer.startNextIndexJob()
    try library.storePhoto(in: work)
    _ = try library.writer.interruptActiveIndexJob()
    await library.model.abandonIndexing()
    #expect(try library.known("Library/Work").indexState == .stale)
    #expect(library.suggested == .start(.chooseFolders))

    await library.model.indexFolders([try library.known("Library/Travel").id], again: true)
    #expect(library.message
        == "“Travel” and its subfolders are indexed: 2 folders with 2 photos and videos." + othersAreLeft)
    #expect(library.suggested == .start(.chooseFolders))
}

/// Unsupported files don't count in either.
@MainActor
@Test func theMessageHasTheNumberOfTheSidebar() async throws {
    let library = try await Library()
    defer { library.remove() }
    try await library.expandTopFolder()
    try await library.index("Travel")
    await waitUntil { library.model.photoCountTask == nil }
    let travel = try library.known("Library/Travel").id
    #expect(library.model.finishedIndexing?.indexed?.photoAndVideoCount == 2)
    #expect(library.model.photoCounts[travel] == 2)

    try await library.index("Work")
    await waitUntil { library.model.photoCountTask == nil }
    #expect(library.model.finishedIndexing?.indexed?.photoAndVideoCount == 3)
    #expect(library.model.photoCounts[try library.known("Library").id] == 3)
}

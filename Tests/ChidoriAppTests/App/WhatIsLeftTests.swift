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

    func details() throws -> String {
        LibrarySummaryText.coverageDetails(try #require(model.currentSnapshot?.coverage))
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The user never chooses the top folder itself. So chidori can't know whether photos are directly
/// in it until Index Remaining has read it.
@MainActor
@Test(arguments: [false, true])
func theWholeLibraryIsIndexedOnceAllFoldersInTheTopFolderAre(hasOwnPhoto: Bool) async throws {
    let library = try await Library()
    defer { library.remove() }
    if hasOwnPhoto {
        library.fileSystem.setListing([folder("Travel"), folder("Work"), file("own.jpg")], at: root)
    }
    // The top folder is open and has a message of its own until it is indexed.
    let aboutTopFolder = "Dismiss Message about This Folder"
    try await library.expandTopFolder()
    try await library.index("Travel")
    #expect(library.message
        == "“Travel” and its subfolders are indexed: 2 folders with 2 photos and videos." + othersAreLeft)
    #expect(library.suggested == .start(.chooseFolders))
    #expect(try library.messageButtons() == [aboutTopFolder, "Choose Folders…", "Dismiss Indexing Message"])

    try await library.index("Work")
    #expect(library.message == "“Work” is indexed: 1 photo or video."
        + " Photos directly in “Library”, if there are any, aren't indexed yet.")
    #expect(library.suggested == .start(.checkForChanges))
    #expect(library.model.libraryStatus?.highlightedControl == nil)
    #expect(try library.messageButtons() == [aboutTopFolder, "Index Remaining…", "Dismiss Indexing Message"])
    #expect(library.model.canPerform(.start(.indexRemaining)))
    // The details don't say more than that.
    #expect(library.model.libraryStatus?.text == "Everything you chose is indexed (3 folders)")
    #expect(try library.details()
        == "Indexed 3 · Indexing or waiting 0 · Stale 0 · Not indexed 1 · Remaining 1")

    await library.model.indexRemaining()
    #expect(library.message
        == "Your whole library is indexed: 4 folders with \(hasOwnPhoto ? 4 : 3) photos and videos.")
    #expect(library.suggested == .start(.checkForChanges))
    #expect(try library.messageButtons() == ["Dismiss Indexing Message"])
    #expect(library.model.libraryStatus?.text == "Your whole library is indexed (4 folders)")
    #expect(try library.details()
        == "Indexed 4 · Indexing or waiting 0 · Stale 0 · Not indexed 0 · Remaining 0")
}

/// The user chose Travel in the file dialog and never expanded the top folder. So chidori
/// doesn't know Work, and can't know that nothing is left.
@MainActor
@Test func foldersCanBeLeftThatNobodyHasSeenYet() async throws {
    let library = try await Library()
    defer { library.remove() }
    let top = try library.known("Library")
    _ = try library.writer.upsertFolder(
        volumeID: top.volumeID, parentID: top.id, path: try RelativePath("Library/Travel"), foundBy: .other)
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
        volumeID: top.volumeID, parentID: top.id, path: try RelativePath("Library/Work"), foundBy: .other)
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
    await waitUntil { library.model.folderCounting.task == nil }
    let travel = try library.known("Library/Travel").id
    #expect(library.model.finishedIndexing?.indexed?.photoAndVideoCount == 2)
    #expect(library.model.photoCounts[travel] == 2)

    await library.model.indexRemaining()
    await waitUntil { library.model.folderCounting.task == nil }
    #expect(library.model.finishedIndexing?.indexed?.photoAndVideoCount == 3)
    #expect(library.model.photoCounts[try library.known("Library").id] == 3)
}

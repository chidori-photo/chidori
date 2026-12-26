// Rule: A folder without photos of its own says where they are, in
// features/browsing/subfolders.feature.
#if DEBUG
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let library = "/Volumes/Test/Library"
private let inSubfolders = "The photos are in the subfolders."
private let nothingHere = "No photos or videos in this folder."

private func folder(_ name: String) -> FileEntry { FileEntry(name: name, kind: .directory) }
private func file(_ name: String, size: Int64 = 100) -> FileEntry {
    FileEntry(name: name, kind: .regularFile, fileSize: size, modifiedAt: 1_000)
}

/// Deep has a photo two folders down, Docs only a text file in Sub, and Plain nothing. Photos
/// has a photo of its own and one in Sub. All of it is indexed.
@MainActor
private struct EmptyFolders {
    let directory: URL
    let fileSystem = FakeFileSystem([
        library: [folder("Deep"), folder("Docs"), folder("Photos"), folder("Plain")],
        library + "/Deep": [folder("Sub")],
        library + "/Deep/Sub": [folder("Rome")],
        library + "/Deep/Sub/Rome": [file("a.jpg")],
        library + "/Docs": [folder("Sub")],
        library + "/Docs/Sub": [file("notes.txt")],
        library + "/Photos": [folder("Sub"), file("p.jpg", size: 200)],
        library + "/Photos/Sub": [file("s.jpg")],
        library + "/Plain": [],
    ])
    let environment: AppEnvironment
    let model: AppModel
    /// What the window reads goes through this one.
    let probe: BrowserReadProbe

    init(order: FolderSortOrder = .filename, showsSubfolders: Bool = false) async throws {
        directory = try makeTemporaryDirectory()
        let base = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"), fileSystem: fileSystem)
        try addLibraryRoot(to: base)
        let probe = BrowserReadProbe(base: base.catalogStore)
        self.probe = probe
        // `var` makes a copy that can be changed.
        var environment = base
        environment.catalogStore = probe
        environment.getFolderContentsPage = GetFolderContentsPage(store: probe)
        self.environment = environment
        _ = try environment.chooseIndexScope.execute(.everything)
        _ = try await environment.indexer.runNextJob()
        model = AppModel(
            openEnvironment: { [environment] in environment }, pollInterval: .milliseconds(5),
            folderListInterval: .zero, scheduledRescansEnabled: false,
            sortPreferenceStore: .ephemeral(initial: order, showsSubfolders: showsSubfolders))
        await model.start()
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    func id(_ path: String) throws -> Int64 {
        try #require(try probe.base.folders().first { $0.path.displayPath == "Library/" + path }).id
    }

    func open(_ path: String) async throws {
        await model.selectFolder(try id(path))
    }

    /// The text of the open folder.
    var text: String? {
        model.openContents.map { EmptyFolder($0, in: model).text }
    }

    /// Adds the folder New with a photo inside this one. The user gave up indexing it, so
    /// chidori doesn't do it by itself.
    func addUnindexed(in path: String) async throws {
        let parent = try #require(
            try environment.catalogStore.folders().first { $0.path.displayPath == "Library/" + path })
        let listing = fileSystem.listing(at: "\(library)/\(path)")
        fileSystem.setListing(listing + [folder("New")], at: "\(library)/\(path)")
        fileSystem.setListing([file("n.jpg")], at: "\(library)/\(path)/New")
        let writer = try #require(probe.base as? any CatalogWriter)
        let new = try writer.upsertFolder(
            volumeID: parent.volumeID, parentID: parent.id,
            path: try RelativePath("Library/\(path)/New"), foundBy: .other)
        _ = try environment.chooseIndexScope.execute(.folders([new.id]))
        _ = try await environment.indexer.abandonJob()
        await model.refreshLibrary()
    }
}

@MainActor
private extension HostedApp {
    /// What stands in place of the photos, and the names of the buttons there.
    func emptyText() throws -> (text: String?, buttons: [String]) {
        let texts = try texts().filter { text in
            text.hasPrefix(nothingHere.dropLast()) || text == inSubfolders || text.hasPrefix("No items")
        }
        try #require(texts.count <= 1)
        let names = [FolderSortText.showsSubfolders, "Index Folder"]
        // Beside those in the window's toolbar.
        let area = try #require(window.contentView)
        let buttons = try controls(["AXButton"], in: [area]).keys.filter(names.contains)
        return (texts.first, buttons.sorted())
    }
}

/// The refresh began while the folder was opening, so that it knew only the folder from before.
/// It ends when the new one is open already.
@MainActor
@Test(arguments: [FolderSortOrder.filename, .random], [BrowserRefresh.folderList, .everything])
func aRefreshFromBeforeAFolderOpenedKeepsItsText(order: FolderSortOrder, refresh: BrowserRefresh) async throws {
    let folders = try await EmptyFolders(order: order)
    defer { folders.remove() }
    let model = folders.model
    try await folders.open("Photos")
    let loaded = try await LibraryWorkspaceLoader.load(
        using: folders.environment, preferredSelection: .folder(try folders.id("Deep")),
        previousFolderList: model.folderList, folderListSnapshot: model.folderListSnapshot,
        postponingFolderList: false, previousContents: model.folderContents, plainOrder: nil,
        refreshing: refresh)
    try await folders.open("Deep")
    #expect(folders.text == inSubfolders)
    guard case .inSession(let folder, let hasPhotosInSubfolders) = loaded.contents else {
        Issue.record("The refresh didn't leave the photos to the request that opens the folder.")
        return
    }
    // Even if it is right, it can be older than what the folder has read itself.
    #expect(hasPhotosInSubfolders == nil)
    await model.showFolderInSession(folder, hasPhotosInSubfolders: hasPhotosInSubfolders, refreshing: refresh)
    #expect(folders.text == inSubfolders)
}

/// Its only photo moved, and only the refresh can say where the photos are now.
@MainActor
@Test(arguments: [FolderSortOrder.filename, .random])
func aFolderThatLosesItsPhotosSaysWhereTheOthersAre(order: FolderSortOrder) async throws {
    let folders = try await EmptyFolders(order: order)
    defer { folders.remove() }
    try await folders.open("Photos")
    #expect(folders.model.openContents?.snapshot.count == 1)
    folders.fileSystem.setListing([folder("Sub")], at: library + "/Photos")
    folders.fileSystem.setListing([file("s.jpg"), file("p.jpg", size: 200)], at: library + "/Photos/Sub")
    let writer = try #require(folders.probe.base as? any CatalogWriter)
    let photo = try #require(try folders.probe.base.mediaItems(inFolder: folders.id("Photos")).first)
    _ = try writer.applyRenameMoveAdoptions(markingMissingIDs: [photo.id], adoptions: [
        RenameMoveAdoption(item: try MediaItem(
            id: photo.id, volumeID: photo.volumeID, folderID: folders.id("Photos/Sub"), kind: photo.kind,
            path: try RelativePath("Library/Photos/Sub/p.jpg"), metadata: photo.metadata, fileSize: photo.fileSize,
            modifiedAt: photo.modifiedAt, dateAdded: photo.dateAdded, contentFingerprint: nil)),
    ])
    let environment = folders.environment
    await folders.model.loadLibrary(using: environment, refreshing: .contents)
    await waitUntil { folders.model.openContents?.snapshot.isEmpty == true }
    #expect(folders.text == inSubfolders)
}

@MainActor
@Test func aColorLabelDoesNotChangeTheText() async throws {
    let folders = try await EmptyFolders()
    defer { folders.remove() }
    try await folders.open("Deep")
    await folders.model.setFolderLabel(.red, for: [try folders.id("Deep")])
    #expect(folders.model.openContents?.folder?.colorLabel == .red)
    #expect(folders.text == inSubfolders)
}

/// As when the order of the open folder could be worked out, but its first page couldn't be read.
@MainActor
@Test(arguments: [false, true])
func whatNobodyReadReplacesNothing(isFiltered: Bool) async throws {
    let folders = try await EmptyFolders()
    defer { folders.remove() }
    try await folders.open("Deep")
    if isFiltered {
        await folders.model.filter(labels: [.red])
    }
    let contents = try #require(folders.model.openContents)
    folders.model.showFolderContents(
        FolderContents(folder: try #require(contents.folder), snapshot: contents.allItems, items: []))
    #expect(folders.text == inSubfolders)
}

/// The window asks several times per second while the open folder is being indexed. Its photos
/// would be shown anew each time.
@MainActor
@Test(arguments: [StoredSortOrder.filename, nil])
func aFolderWithPhotosIsNotChangedByWhatNobodyRead(plainOrder: StoredSortOrder?) async throws {
    let folders = try await EmptyFolders()
    defer { folders.remove() }
    try await folders.open("Photos")
    _ = try folders.environment.chooseIndexScope.execute(.folders([folders.id("Photos")]))
    let contents = try #require(folders.model.openContents)
    let openID = try #require(contents.folder).id
    let folder = try #require(try folders.probe.base.folder(id: openID))
    try #require(folder.indexState == .indexing)
    let loaded = try await LibraryWorkspaceLoader.load(
        using: folders.environment, preferredSelection: .folder(folder.id), previousFolderList: folders.model.folderList,
        folderListSnapshot: try await folders.environment.getLibrarySnapshot.execute(),
        // It had none of its own when it was opened.
        postponingFolderList: false, previousContents: contents.with(folder, hasPhotosInSubfolders: true),
        plainOrder: plainOrder, refreshing: [])
    guard case .unchanged = loaded.contents else {
        Issue.record("The folder is read again.")
        return
    }
}

/// The answer for the folder on its own must not be shown for the folder with its subfolders.
@MainActor
@Test func withSubfoldersShownThePhotosAreNeverInThem() async throws {
    let folders = try await EmptyFolders()
    defer { folders.remove() }
    try await folders.open("Deep")
    let contents = try #require(folders.model.openContents)
    #expect(EmptyFolder(contents, in: folders.model).text == inSubfolders)
    let all = OpenFolderContents(
        folder: try #require(contents.folder),
        snapshot: try MediaIDSnapshot(
            population: Population(folderID: try #require(contents.folder).id, includesSubfolders: true), itemIDs: []),
        loadedItems: contents.loadedItems, hasPhotosInSubfolders: true)
    #expect(EmptyFolder(all, in: folders.model).text
        == "No photos or videos in this folder or its indexed subfolders.")
}

/// A job that waits for Resume may wait forever.
@MainActor
@Test func aPausedJobIsNotSaidToBeIndexing() async throws {
    let folders = try await EmptyFolders()
    defer { folders.remove() }
    for name in ["Plain", "Docs"] {
        try await folders.addUnindexed(in: name)
    }
    _ = try folders.environment.chooseIndexScope.execute(
        .folders([folders.id("Plain/New"), folders.id("Docs/New")]))
    await folders.model.refreshLibrary()
    #expect(folders.model.libraryStatus?.controls.first == .resume)
    try await folders.open("Plain")
    #expect(folders.text == "\(nothingHere) Its subfolders aren't indexed yet.")
    try await folders.open("Docs")
    #expect(folders.text == "\(nothingHere) Some of its subfolders aren't indexed yet.")
}

/// In a large library, that can take a moment.
@MainActor
@Test(arguments: [FolderSortOrder.filename, .random])
func photosAreLookedForInSubfoldersOnlyIfTheTextNeedsIt(order: FolderSortOrder) async throws {
    let folders = try await EmptyFolders(order: order)
    defer { folders.remove() }
    try await folders.open("Photos")
    folders.probe.resetSearches()
    await folders.model.refreshLibrary()
    #expect(folders.probe.searchedFolderIDs == [])
    // Its text says only that it isn't indexed.
    try await folders.addUnindexed(in: "Plain")
    try await folders.open("Plain/New")
    await folders.model.refreshLibrary()
    #expect(folders.text == "No items indexed yet.")
    #expect(folders.probe.searchedFolderIDs == [])

    try await folders.open("Deep")
    #expect(try folders.probe.searchedFolderIDs == [folders.id("Deep")])
}

extension WindowTests {
    /// Random order comes from another read than the others.
    @Test(arguments: [FolderSortOrder.filename, .random])
    func aFolderSaysThatItsPhotosAreInTheSubfoldersAndShowsThem(order: FolderSortOrder) async throws {
        let folders = try await EmptyFolders(order: order)
        defer { folders.remove() }
        try await folders.open("Deep")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        #expect(try app.emptyText() == (inSubfolders, [FolderSortText.showsSubfolders]))

        let button = try #require(try app.element("AXButton", FolderSortText.showsSubfolders))
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await waitUntil { folders.model.openContents?.snapshot.count == 1 }
        await app.settle()
        #expect(try app.emptyText() == (nil, []))
        #expect(folders.model.showsSubfolders)
        try await folders.open("Photos")
        #expect(folders.model.openContents?.snapshot.count == 2)
    }

    @Test(arguments: [FolderSortOrder.filename, .random])
    func aFolderSaysThatItsSubfoldersAreNotIndexedAndIndexesThem(order: FolderSortOrder) async throws {
        let folders = try await EmptyFolders(order: order)
        defer { folders.remove() }
        try await folders.addUnindexed(in: "Plain")
        try await folders.addUnindexed(in: "Docs")
        try await folders.open("Plain")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        #expect(try app.emptyText() == ("\(nothingHere) Its subfolders aren't indexed yet.", ["Index Folder"]))
        try await folders.open("Docs")
        await app.settle()
        #expect(try app.emptyText()
            == ("\(nothingHere) Some of its subfolders aren't indexed yet.", ["Index Folder"]))

        let gate = AppTestGate()
        defer { gate.open() }
        folders.fileSystem.setBeforeListing { if $0.hasSuffix("/Docs/New") { gate.blockUntilOpen() } }
        let button = try #require(try app.element("AXButton", "Index Folder"))
        _ = button.perform(Selector(("accessibilityPerformPress")))
        await waitUntil { folders.model.indexProgress != nil }
        await waitUntil { (try? app.emptyText().buttons) == [] }
        #expect(try app.emptyText() == ("\(nothingHere) Some of its subfolders are still being indexed.", []))
        gate.open()
        await waitUntil { !folders.model.isIndexing }
        await app.settle()
        #expect(try app.emptyText() == (inSubfolders, [FolderSortText.showsSubfolders]))
    }

    /// The message above says what to do about the volume.
    @Test func withoutTheVolumeAnEmptyFolderOffersNoIndexing() async throws {
        let folders = try await EmptyFolders()
        defer { folders.remove() }
        try await folders.addUnindexed(in: "Plain")
        try await folders.open("Plain")
        let snapshot = try #require(folders.model.currentSnapshot)
        let status = try #require(snapshot.volumeStatus)
        folders.model.currentSnapshot = LibrarySnapshot(
            rootFolder: snapshot.rootFolder, coverage: snapshot.coverage,
            volumeStatus: VolumeStatus(
                volumeID: status.volumeID, identity: status.identity, availability: .unavailable))
        let app = await HostedApp(folders.model)
        defer { app.close() }
        #expect(try app.emptyText() == ("\(nothingHere) Its subfolders aren't indexed yet.", []))
    }

    @Test(arguments: [
        (false, nothingHere), (true, "No photos or videos in this folder or its indexed subfolders."),
    ])
    func anIndexedFolderWithoutPhotosSaysSo(showsSubfolders: Bool, text: String) async throws {
        let folders = try await EmptyFolders(showsSubfolders: showsSubfolders)
        defer { folders.remove() }
        try await folders.open("Plain")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        #expect(try app.emptyText() == (text, []))
        // An unsupported file is no photo, but it is shown.
        try await folders.open("Docs")
        await app.settle()
        #expect(try app.emptyText() == (showsSubfolders ? nil : nothingHere, []))
    }

    /// Both read it from the beginning, so it is never another one for a moment.
    @Test(arguments: [FolderSortOrder.filename, .random])
    func voiceOverReadsTheTextWhenTheFolderOpens(order: FolderSortOrder) async throws {
        let folders = try await EmptyFolders(order: order)
        defer { folders.remove() }
        try await folders.open("Photos")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        let announcements = RecordedAnnouncements()
        defer { announcements.stop() }
        _ = await announcements.said(in: app)
        try await folders.open("Deep")
        #expect(await announcements.said(in: app) == [inSubfolders])
        try await folders.open("Plain")
        #expect(await announcements.said(in: app) == [nothingHere])
        try await folders.open("Photos")
        #expect(await announcements.said(in: app) == [])
    }

    @Test(arguments: [FolderSortOrder.filename, .random])
    func theTextFollowsWhatACheckFindsInTheSubfolders(order: FolderSortOrder) async throws {
        let folders = try await EmptyFolders(order: order)
        defer { folders.remove() }
        try await folders.open("Docs")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        #expect(try app.emptyText() == (nothingHere, []))
        folders.fileSystem.setListing([file("notes.txt"), file("new.jpg")], at: library + "/Docs/Sub")
        #expect(await folders.model.rescanIndexedFolders())
        await app.settle()
        #expect(try app.emptyText() == (inSubfolders, [FolderSortText.showsSubfolders]))
        folders.fileSystem.setListing([file("notes.txt")], at: library + "/Docs/Sub")
        #expect(await folders.model.rescanIndexedFolders())
        await app.settle()
        #expect(try app.emptyText() == (nothingHere, []))
    }

    @Test func aFilterThatHidesEverythingKeepsItsOwnText() async throws {
        let folders = try await EmptyFolders()
        defer { folders.remove() }
        try await folders.open("Photos")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        await folders.model.filter(labels: [.red])
        await app.settle()
        #expect(try app.texts().contains(FilterText.nothingFound))
        #expect(try app.emptyText() == (nil, []))
    }

    /// The button goes away with the text, and the keyboard would go with it.
    @Test func thePhotosTakeTheKeyboardOfTheButton() async throws {
        // SwiftUI presses buttons with a key only in the window in front.
        try PretendApplication.install()
        PretendApplication.isInFront = true
        defer { PretendApplication.isInFront = false }
        let folders = try await EmptyFolders()
        defer { folders.remove() }
        try await folders.open("Deep")
        let app = await HostedApp(folders.model)
        defer { app.close() }
        app.window.isInFront = true
        try await app.focusButton(FolderSortText.showsSubfolders)
        try await app.press(.space)
        await waitUntil { folders.model.openContents?.snapshot.count == 1 }
        await app.settle()
        #expect(app.window.firstResponder === (try app.grid()))
    }
}
#endif

// Covers the Library menu and Index Folder in
// features/browsing/folder-tree.feature and
// features/indexing/indexing-flow.feature, and the shortcuts and labels for
// several folders in features/browsing/library-window.feature.
#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let libraryPath = "/Volumes/Test/Library"
private let newCollection = "New Smart Collection for This Folder…"

/// Library has A (with A/Sub inside), B, C and Gone. Nothing is indexed.
@MainActor
private struct TreeLibrary {
    let directory: URL
    let fileSystem: FakeFileSystem
    let mountResolver = FakeMountResolver(path: "/Volumes/Test")
    let environment: AppEnvironment
    let model: AppModel

    init() async throws {
        directory = try makeTemporaryDirectory()
        func folder(_ name: String) -> FileEntry { FileEntry(name: name, kind: .directory) }
        let photo = FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
        fileSystem = FakeFileSystem([
            libraryPath: [folder("A"), folder("B"), folder("C")],
            libraryPath + "/A": [folder("Sub"), photo],
            libraryPath + "/A/Sub": [photo],
            libraryPath + "/B": [photo],
            libraryPath + "/C": [photo],
        ])
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem,
            mountResolver: mountResolver
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            scheduledRescansEnabled: false
        )
        await model.start()
        _ = await model.listSubfolders(of: try id("Library"))
        _ = await model.listSubfolders(of: try id("Library/A"))
        fileSystem.resetCalls()
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The same library in an app that has just started. Listing folders refreshes the
    /// window of `model` afterwards, at any time. Here nothing is on its way anymore, so
    /// a test can count how often the folder list changes.
    func reopened() async -> AppModel {
        let model = AppModel(
            openEnvironment: { [environment] in environment },
            pollInterval: .milliseconds(5),
            scheduledRescansEnabled: false
        )
        await model.start()
        return model
    }

    func id(_ path: String) throws -> Int64 {
        try #require(model.folderRows.first { $0.folder.path.displayPath == path }?.folder.id)
    }

    func select(_ paths: String...) async throws {
        await model.selectFolders(try paths.map(id))
    }

    /// Runs what a menu item or button starts, until indexing is over.
    func perform(_ control: LibraryStatusControl?) async throws {
        let control = try #require(control)
        #expect(model.canPerform(control))
        model.perform(control)
        await waitUntil { model.isIndexing || model.finishedIndexing != nil }
        await waitUntil { !model.isIndexing }
    }

    var listed: [String] {
        fileSystem.listedPaths.map { String($0.dropFirst("/Volumes/Test/".count)) }
    }

    var indexed: [String] {
        model.folderRows.filter { $0.folder.indexState == .indexed }.map(\.folder.path.displayPath)
    }

    func item(_ title: String) -> LibraryMenuItem? {
        model.libraryMenu.joined().first { $0.title == title }
    }

    /// The titles of the menu items that can be chosen now.
    var enabledTitles: [String] {
        model.libraryMenu.joined()
            .filter { $0.control.map(model.canPerform) == true }
            .map(\.title)
    }
}

// MARK: - Indexing from the tree

@MainActor
@Test func folderIsIndexedWithEverythingInsideAndNothingElse() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    try await library.select("Library/A")
    let item = try #require(library.item("Index Folder"))
    try await library.perform(item.control)
    #expect(library.listed == ["Library/A", "Library/A/Sub"])
    #expect(library.indexed == ["Library/A", "Library/A/Sub"])
    #expect(library.model.selectedFolderIDs == [try library.id("Library/A")])
}

@MainActor
@Test func severalFoldersAreOneJob() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    try await library.select("Library/A", "Library/B", "Library/C")
    let item = try #require(library.item("Index 3 Folders"))
    let gate = AppTestGate()
    defer { gate.open() }
    library.fileSystem.setBeforeListing { _ in gate.blockUntilOpen() }
    library.model.perform(try #require(item.control))
    await waitUntil { library.model.currentSnapshot?.coverage?.activeJob?.status == .running }
    let ids = try ["A", "B", "C"].map { try library.id("Library/" + $0) }
    #expect(library.model.currentSnapshot?.coverage?.activeJob?.scope == (try .folders(ids)))
    gate.open()
    await waitUntil { library.model.finishedIndexing != nil && !library.model.isIndexing }
    #expect(library.model.finishedIndexing?.processedFolderCount == 4)
    #expect(library.indexed == ["Library/A", "Library/A/Sub", "Library/B", "Library/C"])
    #expect(library.model.selectedFolderIDs == ids)
}

@MainActor
@Test func indexFolderReadsOnlyWhatIsLeft() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    try await library.select("Library/A/Sub")
    try await library.perform(library.item("Index Folder")?.control)
    library.fileSystem.resetCalls()

    try await library.select("Library/A")
    library.model.dismissFinishedIndexing()
    try await library.perform(library.item("Index Folder")?.control)
    #expect(library.listed == ["Library/A"])

    library.fileSystem.resetCalls()
    library.model.dismissFinishedIndexing()
    try await library.perform(library.item("Reindex Folder")?.control)
    #expect(library.listed == ["Library/A", "Library/A/Sub"])
}

@MainActor
@Test func contextMenuIsAboutTheGivenFolders() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    try await library.select("Library/B", "Library/C")
    let single = try #require(library.model.folderMenu(for: [try library.id("Library/A")]).first)
    #expect(single.title == "Index Folder")
    #expect(single.isEnabled)
    let both = library.model.folderMenu(for: library.model.selectedFolderIDs)
    #expect(both.map(\.title) == ["Index 2 Folders", "Color Label for 2 Folders", newCollection])
    #expect(library.model.selectionLabelMenu.menuBarTitle == "Color Label for 2 Folders")

    single.action()
    await waitUntil { library.model.finishedIndexing != nil && !library.model.isIndexing }
    #expect(library.indexed == ["Library/A", "Library/A/Sub"])
    #expect(library.model.selectedFolderIDs == (try ["B", "C"].map { try library.id("Library/" + $0) }))
}

@MainActor
@Test func contextMenuHasIndexFolderOnlyWhileSomethingIsLeft() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = library.model
    let a = try library.id("Library/A")
    #expect(model.folderMenu(for: [a]).map(\.title) == ["Index Folder", "Color Label", "Reveal in Finder", newCollection])
    try await library.select("Library/A")
    try await library.perform(library.item("Index Folder")?.control)
    #expect(model.folderMenu(for: [a]).map(\.title) == ["Check Folder for Changes", "Color Label", "Reveal in Finder", newCollection])
    // It is still there to be indexed again, but only in the menu bar.
    #expect(library.enabledTitles.contains("Reindex Folder"))
    // The folder above it has others that are left.
    #expect(model.folderMenu(for: [try library.id("Library")]).first?.title == "Index Folder…")
}

@MainActor
@Test func contextMenuHasIndexFolderForAFolderThatMayHaveChanged() throws {
    let model = PreviewFixtures.makeModel()
    let stale = try #require(model.folderRows.map(\.folder).first { $0.indexState == .stale && !$0.isMissing })
    #expect(model.folderMenu(for: [stale.id]).first?.title == "Index Folder")
}

@MainActor
@Test func contextMenuSaysWhyIndexFolderIsOff() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = library.model
    let (a, b) = (try library.id("Library/A"), try library.id("Library/B"))
    func index() throws -> OutlineMenuItem {
        try #require(model.folderMenu(for: [b]).first { $0.title == "Index Folder" })
    }
    #expect(try index().isEnabled)
    #expect(try index().help == nil)

    let gate = AppTestGate()
    defer { gate.open() }
    library.fileSystem.setBeforeListing { _ in gate.blockUntilOpen() }
    await model.selectFolders([a])
    model.perform(try #require(library.item("Index Folder")?.control))
    await waitUntil { model.currentSnapshot?.coverage?.activeJob?.status == .running }
    #expect(try !index().isEnabled)
    #expect(try index().help == "chidori is indexing or checking for changes. Try again when it's done.")

    model.perform(.pause)
    await waitUntil { !model.isIndexing }
    #expect(try !index().isEnabled)
    #expect(try index().help == "Indexing is paused. First choose Resume Indexing or Abandon Indexing in the Library menu.")

    library.mountResolver.setPath(nil)
    await model.refreshLibrary()
    #expect(try !index().isEnabled)
    #expect(try index().help == "The volume isn't mounted. Mount it in Finder, then try again.")
}

@MainActor
@Test func rootFolderAsksFirst() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    try await library.select("Library")
    let item = try #require(library.item("Index Folder…"))
    #expect(library.model.folderMenu(for: [try library.id("Library")]).first?.title == "Index Folder…")
    library.model.perform(try #require(item.control))
    #expect(library.model.actionToConfirm == .indexEverything)
    #expect(!library.model.isIndexing)

    // Had indexing started without an answer, it would have come before this.
    library.model.actionToConfirm = nil
    try await library.select("Library/B")
    try await library.perform(library.item("Index Folder")?.control)
    #expect(library.listed == ["Library/B"])
    #expect(library.indexed == ["Library/B"])
}

@Test func rootFolderIsIndexedAsFarAsNeeded() throws {
    func list(_ rootState: IndexState, _ insideState: IndexState) throws -> FolderList {
        func folder(_ id: Int64, _ path: String, in parentID: Int64?, _ state: IndexState) throws -> Folder {
            try Folder(
                id: id, volumeID: 1, parentID: parentID, path: try RelativePath(path),
                indexState: state, lastCheckedAt: state == .indexed ? 1_000 : nil
            )
        }
        return FolderList(rows: [
            LibraryFolderRow(folder: try folder(1, "Library", in: nil, rootState), depth: 0),
            LibraryFolderRow(folder: try folder(2, "Library/A", in: 1, insideState), depth: 1),
        ])
    }
    // The folder inside it makes no difference if it is selected as well.
    let fresh = try list(.notIndexed, .notIndexed).indexAction(for: [1, 2])
    #expect(fresh == .indexEverything)
    #expect(fresh?.folderTitle == "Index Folder…")
    let partial = try list(.notIndexed, .indexed).indexAction(for: [1])
    #expect(partial == .indexRemaining)
    #expect(partial?.folderTitle == "Index Folder…")
    let complete = try list(.indexed, .indexed).indexAction(for: [1])
    #expect(complete == .reindexEverything)
    #expect(complete?.folderTitle == "Reindex Folder…")
}

@MainActor
@Test func missingFolderCannotBeIndexedFromTheTree() throws {
    let model = PreviewFixtures.makeModel(selection: .missingFolder)
    let id = try #require(model.selectedFolderID)
    model.selectedFolderIDs = [id]
    #expect(model.selectionIndexAction == nil)
    let items = model.folderMenu(for: [id])
    // Its color label is kept in case it comes back, and can be changed.
    #expect(items.map(\.title) == ["Check Folder for Changes", "Color Label", newCollection])
    #expect(items.map(\.isEnabled) == [true, true, true])
    #expect(model.libraryMenu.first?.first?.title == "Index Folder")
}

// MARK: - Which folder is open

@MainActor
@Test func openFolderStaysWhileOthersAreSelected() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = library.model
    let (a, b, c) = (try library.id("Library/A"), try library.id("Library/B"), try library.id("Library/C"))
    await model.selectFolders([b])
    #expect(model.selectedFolderID == b)
    let revision = model.folderSnapshotRevision
    await model.selectFolders([a, b])
    await model.selectFolders([a, b, c])
    #expect(model.selectedFolderIDs == [a, b, c])
    #expect(model.selectedFolderID == b)
    #expect(model.folderSnapshotRevision == revision)

    await model.selectFolders([a, c])
    #expect(model.selectedFolderID == a)
    #expect(model.folderContents?.folder?.id == a)
    #expect(model.selectedFolderIDs == [a, c])

    // Opening a folder in another way selects only that one.
    await model.selectFolder(c)
    #expect(model.selectedFolderIDs == [c])
}

/// Otherwise Index Folder would have nothing to act on after launch.
@MainActor
@Test func folderOpenedAtLaunchIsSelected() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let open = try #require(library.model.selectedFolderID)
    #expect(library.model.selectedFolderIDs == [open])
}

@MainActor
@Test func folderThatDisappearsLeavesTheSelection() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    try await library.select("Library/A")
    try await library.perform(library.item("Index Folder")?.control)
    try await library.select("Library/A", "Library/B")
    let a = try library.id("Library/A")
    library.fileSystem.setListing(
        [FileEntry(name: "A", kind: .directory), FileEntry(name: "C", kind: .directory)],
        at: libraryPath
    )
    _ = await library.model.listSubfolders(of: try library.id("Library"))
    await waitUntil { library.model.selectedFolderIDs == [a] }
    #expect(library.model.selectedFolderIDs == [a])
}

@MainActor
@Test func openFolderThatDisappearsLeavesNothingSelectedBesideIt() async throws {
    let model = PreviewFixtures.makeModel()
    let folders = model.folderRows.map(\.folder.id)
    model.selectedFolderIDs = [folders[1], folders[2]]
    model.selectedSource = .folder(folders[2])
    #expect(model.selectedFolderIDs == [folders[1], folders[2]])
    // Index Folder must not act on a folder other than the one the grid shows.
    // Loading the library, which follows, opens another one.
    model.folderList = FolderList(rows: model.folderRows.filter { $0.folder.id != folders[2] })
    #expect(model.selectedFolderIDs.isEmpty)
}

/// A rescan can start while a menu or a question is open.
@MainActor
@Test func choiceThatCameTooLateSaysWhy() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.select("Library/A")
    let action = try #require(library.item("Index Folder")?.control)
    model.libraryWork.begin(.rescanningFolder)
    model.perform(action)
    #expect(model.indexingError == .busy)

    model.dismissIndexingError()
    model.perform(.start(.indexEverything), isConfirmed: true)
    #expect(model.indexingError == .busy)
    #expect(!model.isIndexing)
    model.libraryWork.end(.rescanningFolder)
    model.dismissIndexingError()
    model.perform(.start(.indexEverything), isConfirmed: true)
    await waitUntil { model.finishedIndexing != nil && !model.isIndexing }
    #expect(library.indexed.count == 5)
}

// MARK: - The Library menu

@MainActor
@Test func menuOffersWhatTheWindowOffers() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.select("Library/A")
    #expect(library.enabledTitles == ["Index Folder", "Choose Folders…", "Index Everything…"])

    try await library.perform(library.item("Index Folder")?.control)
    try await library.select("Library/B")
    #expect(library.enabledTitles == [
        "Index Folder", "Choose Folders…", "Index Remaining…", "Reindex Everything…", "Check for Changes",
    ])

    let gate = AppTestGate()
    defer { gate.open() }
    library.fileSystem.setBeforeListing { _ in gate.blockUntilOpen() }
    model.perform(try #require(library.item("Index Folder")?.control))
    await waitUntil { model.currentSnapshot?.coverage?.activeJob?.status == .running }
    #expect(library.enabledTitles == ["Pause Indexing"])
    model.perform(.pause)
    await waitUntil { !model.isIndexing }
    #expect(library.enabledTitles == ["Resume Indexing", "Abandon Indexing…"])

    library.mountResolver.setPath(nil)
    await model.refreshLibrary()
    #expect(library.enabledTitles == ["Abandon Indexing…", "Check Volume Again"])
    model.perform(.abandon)
    #expect(model.isConfirmingAbandon)
    #expect(model.currentSnapshot?.coverage?.activeJob != nil)
    gate.open()
}

@MainActor
@Test func failedFoldersCanBeRetriedFromTheMenu() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    library.fileSystem.setFailure(.permissionDenied, at: libraryPath + "/B")
    try await library.select("Library/B", "Library/C")
    #expect(!library.enabledTitles.contains("Try Failed Folders Again"))
    try await library.perform(library.item("Index 2 Folders")?.control)
    #expect(library.enabledTitles.contains("Try Failed Folders Again"))

    library.fileSystem.setFailure(nil, at: libraryPath + "/B")
    library.model.dismissFinishedIndexing()
    try await library.perform(library.item("Try Failed Folders Again")?.control)
    #expect(library.indexed == ["Library/B", "Library/C"])
    #expect(!library.enabledTitles.contains("Try Failed Folders Again"))
}

@MainActor
@Test func nothingCanBeStartedWhileSomethingElseIsGoingOn() {
    let model = PreviewFixtures.makeModel()
    // A check of chosen folders comes right after whatever goes on (`CheckFolderTests`).
    let all = model.libraryMenu.joined().compactMap(\.control).filter { $0 != model.selectionCheckAction.map { .start($0) } }
    #expect(all.contains(where: model.canPerform))
    model.libraryWork.begin(.rescanningFolder)
    #expect(!all.contains(where: model.canPerform))
    model.libraryWork.end(.rescanningFolder)
    model.libraryWork.begin(.choosingIndexFolders)
    #expect(!all.contains(where: model.canPerform))
    model.libraryWork.end(.choosingIndexFolders)
    model.libraryWork.begin(.addingRootFolder)
    #expect(!all.contains(where: model.canPerform))

    let empty = PreviewFixtures.makeNoRootModel()
    #expect(!empty.libraryMenu.isEmpty)
    #expect(!empty.libraryMenu.joined().compactMap(\.control).contains(where: empty.canPerform))
}

@MainActor
@Test func failedFoldersCannotBeRetriedWhileBusyOrWithoutTheVolume() throws {
    let model = PreviewFixtures.makeFailedFoldersModel()
    #expect(model.canPerform(.retryFailed))
    model.libraryWork.begin(.rescanningFolder)
    #expect(!model.canPerform(.retryFailed))
    model.libraryWork.end(.rescanningFolder)

    let snapshot = try #require(model.currentSnapshot)
    let status = try #require(snapshot.volumeStatus)
    model.currentSnapshot = LibrarySnapshot(
        rootFolder: snapshot.rootFolder,
        coverage: snapshot.coverage,
        volumeStatus: VolumeStatus(
            volumeID: status.volumeID, identity: status.identity, availability: .unavailable
        )
    )
    #expect(!model.canPerform(.retryFailed))
}

/// Every button of the bar has a menu item that does the same.
@MainActor
@Test(arguments: [nil, IndexJobStatus.interrupted, .queued])
func everyButtonIsInTheMenu(job: IndexJobStatus?) throws {
    for isAutomatic in [true, false] {
        let model = PreviewFixtures.makeNotIndexedModel(job: job, isAutomatic: isAutomatic)
        let status = try #require(model.libraryStatus)
        let buttons = status.controls + status.more.map { .start($0) }
        let menu = model.libraryMenu.joined().compactMap(\.control)
        #expect(!buttons.isEmpty)
        for button in buttons {
            #expect(menu.contains(button))
            #expect(model.canPerform(button))
        }
    }
}

// MARK: - Color labels of folders (features/browsing/library-window.feature)

@MainActor
@Test func aFolderIsLabeledInItsContextMenu() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let (a, b, c) = (try library.id("Library/A"), try library.id("Library/B"), try library.id("Library/C"))
    func labels() -> [ChidoriDomain.Label?] {
        library.model.folderList.known([a, b, c]).map(\.colorLabel)
    }
    func menu(_ ids: [Int64]) throws -> OutlineMenuItem {
        try #require(library.model.folderMenu(for: ids).first { $0.title.hasPrefix("Color Label") })
    }
    func item(_ title: String, _ ids: [Int64]) throws -> OutlineMenuItem {
        try #require(try menu(ids).submenu.first { $0.title == title })
    }
    #expect(try menu([a]).submenu.map(\.title)
        == ["No label", "Red label", "Yellow label", "Green label", "Blue label", "Purple label"])
    #expect(try item("No label", [a]).isChecked)

    try item("Green label", [a]).action()
    await waitUntil { labels() == [.green, nil, nil] && !library.model.isUpdatingLabel }
    #expect(labels() == [.green, nil, nil])
    #expect(try menu([a]).submenu.filter(\.isChecked).map(\.title) == ["Green label"])
    // Only a label that all of them have is checked.
    #expect(try menu([a, b]).submenu.allSatisfy { !$0.isChecked })

    try item("Blue label", [a, b]).action()
    await waitUntil { labels() == [.blue, .blue, nil] && !library.model.isUpdatingLabel }
    #expect(labels() == [.blue, .blue, nil])
    try item("No label", [b]).action()
    await waitUntil { labels() == [.blue, nil, nil] && !library.model.isUpdatingLabel }
    #expect(labels() == [.blue, nil, nil])
}

@MainActor
@Test func theLibraryMenuLabelsTheSelectedFolders() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = library.model
    try await library.select("Library/B", "Library/C")
    let menu = model.selectionLabelMenu
    #expect(menu.title == "Color Label for 2 Folders")
    #expect(model.canLabelFolders(menu))
    await model.setFolderLabel(.red, for: menu)
    #expect(model.folderList.known(menu.folderIDs).map(\.colorLabel) == [.red, .red])
    #expect(model.selectionLabelMenu.isChecked(.red))

    // The first failure stops it, so its message isn't replaced.
    let gone = try Folder(id: 999, volumeID: 1, parentID: 1, path: try RelativePath("Gone"), indexState: .notIndexed)
    let known = model.folderList.known([try library.id("Library/B")])
    await model.setFolderLabel(.green, for: FolderLabelMenu(folders: [gone] + known))
    #expect(model.folderLabelError == .notFound)
    #expect(model.folderList.known([try library.id("Library/B")]).map(\.colorLabel) == [.red])
}

/// Building the list goes through all folders, so it must not happen for each labeled one.
@MainActor
@Test func labelingSeveralFoldersBuildsTheListOnce() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = await library.reopened()
    let ids = try ["Library/A", "Library/B", "Library/C"].map(library.id)
    await model.selectFolder(ids[1])
    func folders() -> [Folder] { model.folderList.known(ids) }
    let before = model.folderList.buildCount

    await model.setFolderLabel(.red, for: FolderLabelMenu(folders: folders()))
    #expect(folders().map(\.colorLabel) == [.red, .red, .red])
    #expect(model.folderContents?.folder?.colorLabel == .red)
    #expect(model.folderList.buildCount == before + 1)
    #expect(model.folderLabelError == nil)
    #expect(model.folderList.settingColorLabel(.blue, of: [999]) === model.folderList, "not in the list")
}

@MainActor
@Test func theFoldersBeforeTheOneThatFailsShowTheirLabel() async throws {
    let library = try await TreeLibrary()
    defer { library.remove() }
    let model = await library.reopened()
    let ids = try ["Library/A", "Library/B", "Library/C"].map(library.id)
    await model.selectFolder(ids[1])
    func labels() -> [ChidoriDomain.Label?] { model.folderList.known(ids).map(\.colorLabel) }
    let gone = try Folder(id: 999, volumeID: 1, parentID: 1, path: try RelativePath("Gone"), indexState: .notIndexed)
    var folders = model.folderList.known(ids)
    folders.insert(gone, at: 2)
    let before = model.folderList.buildCount

    await model.setFolderLabel(.red, for: FolderLabelMenu(folders: folders))
    #expect(labels() == [.red, .red, nil])
    #expect(try ids.map { try library.environment.catalogStore.folder(id: $0)?.colorLabel } == [.red, .red, nil])
    #expect(model.folderContents?.folder?.colorLabel == .red)
    #expect(model.folderLabelError == .notFound)
    #expect(model.spokenText?.text.contains("2 of 4 folders") == true)
    #expect(model.folderList.buildCount == before + 1)

    // Nothing was saved, so there is nothing new to show.
    await model.setFolderLabel(.blue, for: FolderLabelMenu(folders: folders.reversed().suffix(3)))
    #expect(labels() == [.red, .red, nil])
    #expect(model.folderLabelError == .notFound)
    #expect(model.folderList.buildCount == before + 1)
}

@MainActor
@Test func shortcutsAreUnique() async {
    let model = PreviewFixtures.makeModel()
    var shortcuts = Array(MediaItemCommands.shortcuts.values)
    #expect(shortcuts.count == MediaItemBrowserAction.allCases.count)
    let library = shortcutsInMenu(LibraryMenuItems(model: model))
    #expect(library.count >= 7)
    shortcuts += library
    // macOS has these in the View menu: Hide Sidebar and Enter Full Screen.
    shortcuts += ["s", "f"].map { KeyboardShortcut($0, modifiers: [.command, .control]) }
    let view = shortcutsInMenu(GridMenuItems(model: model))
    #expect(view.count >= 2)
    shortcuts += view
    let selection = shortcutsInMenu(SelectionMenuItems(model: model))
    #expect(selection.count == 3)
    shortcuts += selection
    shortcuts += shortcutsInMenu(RepeatMenuItem(model: model))
    #expect(shortcuts.contains(KeyboardShortcut("y")))
    let photo = shortcutsInMenu(PhotoMenuItems(model: model))
    let withoutCommand = photo.filter { !$0.modifiers.contains(.command) }
    #expect(withoutCommand.count == 26, "0 to 9, X, P and U, each also with Shift")
    #expect(Set(photo) == Set(MediaItemCommands.shortcuts.values).union(withoutCommand))
    shortcuts += withoutCommand
    // Delete has a key only then.
    await model.readKeywordTree()
    _ = model.moveInKeywordList(forward: true)
    let keywords = shortcutsInMenu(KeywordMenuItems(model: model))
    #expect(keywords.contains(KeyboardShortcut("\u{8}")))
    shortcuts += keywords
    // Cut, Copy, Paste, Undo, Redo and Select All.
    shortcuts += ["x", "c", "v", "z", "a"].map { KeyboardShortcut($0) }
    shortcuts.append(KeyboardShortcut("z", modifiers: [.command, .shift]))
    for (index, shortcut) in shortcuts.enumerated() {
        #expect(!shortcuts[..<index].contains(shortcut), "\(shortcut)")
    }
}

/// features/browsing/library-window.feature: The View menu starts with what I use most.
@MainActor
@Test func theViewMenuStartsWithGridAndLoupeAndHasGroups() {
    let titles = menuTitles(GridMenuItems(model: PreviewFixtures.makeModel()))
    #expect(titles.split(separator: "-").map(Array.init) == [
        ["Grid", "Loupe", "Zoom to 100%", "Zoom In", "Zoom Out", "Enlarge Small Photos"],
        ["Previous Photo", "Next Photo", "First Photo", "Last Photo"],
        ["Show Photos in Subfolders", "Update Photos", "Sort By", "Larger Thumbnails", "Smaller Thumbnails"],
        ["Show Filter Bar", "Filter by Keyword…", "Filter by Color Label", "Filter by Rating", "Clear Filter",
         "Save Filter as Smart Collection…"],
        ["Hide Sidebar", "Hide Filmstrip", "Show Right Panel", "Panel Sizes"],
    ])
    #expect(titles.first == "Grid", "nothing comes before it, not even a line")
}

/// features/browsing/loupe-view.feature: The View menu says what I see.
@MainActor
@Test func theViewMenuChecksGridOrLoupe() async throws {
    let model = PreviewFixtures.makeModel()
    // The same menu all the time, as in the menu bar.
    let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
    func checked() -> [String] {
        menu.update()
        return menu.items.filter { ["Grid", "Loupe"].contains($0.title) && $0.state == .on }.map(\.title)
    }
    #expect(checked() == ["Grid"])
    model.openLoupe()
    try #require(model.loupe != nil)
    // SwiftUI looks for changes only after this function has paused.
    await waitUntilMainThreadIsIdle()
    #expect(checked() == ["Loupe"])
    model.closeLoupe()
    await waitUntilMainThreadIsIdle()
    #expect(checked() == ["Grid"])
}

/// macOS doesn't open the submenu of a gray item.
@MainActor
@Test func aSubmenuCanBeReadWhenNothingInItCanBeChosen() throws {
    let model = PreviewFixtures.makeModel()
    model.selection = MediaSelection()
    model.selectedFolderIDs = []
    model.folderContents = nil
    try #require(model.openContents == nil)
    let menus: [NSMenu] = [
        NSHostingMenu(rootView: PhotoMenuItems(model: model)), NSHostingMenu(rootView: GridMenuItems(model: model)),
        NSHostingMenu(rootView: LibraryMenuItems(model: model)),
    ]
    menus.forEach { $0.update() }
    let withSubmenu = menus.flatMap(\.items).filter { $0.submenu != nil }
    #expect(withSubmenu.map(\.title) == [
        "Color Label", "Rating", "Sort By", "Filter by Color Label", "Filter by Rating", "Panel Sizes",
        "Folder Color Label", "Move Smart Collection to",
    ])
    // These two have keys without ⌘, which a menu takes even while its items are gray.
    for item in withSubmenu where !["Color Label", "Rating"].contains(item.title) {
        #expect(item.isEnabled, "\(item.title) opens")
        let submenu = try #require(item.submenu)
        submenu.update()
        // Without a collection folder, there is only one place to move to.
        #expect(submenu.items.count > (item.title == "Move Smart Collection to" ? 0 : 1))
        #expect(!submenu.items.contains { $0.isEnabled && !$0.isSectionHeader }, "\(item.title)")
    }
}

/// The shortcut in a tooltip is a text, so nothing else keeps it true.
@MainActor
@Test func tooltipsNameTheShortcutOfTheirMenuItem() {
    func text(_ shortcut: KeyboardShortcut) -> String {
        let modifiers: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let key = shortcut.key == .delete ? "⌫" : String(shortcut.key.character).uppercased()
        return modifiers.filter { shortcut.modifiers.contains($0.0) }.map(\.1).joined() + key
    }
    var named = 0
    for model in [PreviewFixtures.makeModel(), PreviewFixtures.makeNotIndexedModel(job: .interrupted)] {
        for item in model.libraryMenu.joined() {
            guard let help = item.control?.help, help.hasSuffix(")"), let start = help.lastIndex(of: "(") else {
                continue
            }
            named += 1
            let shortcut = String(help[help.index(after: start)...].dropLast())
            #expect(shortcut == item.shortcut.map(text), "\(item.title)")
        }
    }
    #expect(named >= 4)
}

/// The shortcuts of what chidori adds to a menu, from the menu that macOS shows.
@MainActor
private func shortcutsInMenu(_ items: some View) -> [KeyboardShortcut] {
    func shortcuts(_ menu: NSMenu) -> [KeyboardShortcut] {
        menu.update()
        return menu.items.flatMap { item -> [KeyboardShortcut] in
            let inside = item.submenu.map(shortcuts) ?? []
            guard item.submenu == nil, let key = item.keyEquivalent.first else {
                return inside
            }
            let names: [(NSEvent.ModifierFlags, EventModifiers)] = [
                (.command, .command), (.shift, .shift), (.option, .option), (.control, .control),
            ]
            let modifiers = names.filter { item.keyEquivalentModifierMask.contains($0.0) }.map(\.1)
            return inside + [KeyboardShortcut(KeyEquivalent(key), modifiers: EventModifiers(modifiers))]
        }
    }
    return shortcuts(NSHostingMenu(rootView: items))
}

/// Without Shift, as in other Mac apps.
@MainActor
@Test func theKeysWithPlusAndMinusChangeTheThumbnailSize() throws {
    let model = PreviewFixtures.makeModel()
    // As beside the sidebar of a window with 1440 points.
    model.gridWidth = 1_180
    let menu = NSHostingMenu(rootView: GridMenuItems(model: model))
    menu.update()
    func press(_ key: String, _ code: UInt16) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
        ))
        return menu.performKeyEquivalent(with: event)
    }
    #expect(try press("=", 24))
    #expect(try press("-", 27))
    let titles = menu.items.filter { $0.keyEquivalentModifierMask == .command && $0.title.hasSuffix("Thumbnails") }.map { "\($0.title) ⌘\($0.keyEquivalent)" }
    #expect(titles == ["Larger Thumbnails ⌘=", "Smaller Thumbnails ⌘-"])
}

/// The popover needs the button in the toolbar, which can be hidden.
/// Then nothing says that it didn't open.
@MainActor
@Test func theDetailsCanBeAskedForAgainWhenTheyDidNotOpen() throws {
    let model = PreviewFixtures.makeModel()
    model.problems.showDetails()
    let first = try #require(model.problems.detailsRequest)
    model.problems.showDetails()
    let second = try #require(model.problems.detailsRequest)
    // SwiftUI only acts on a change.
    #expect(second != first)
}
#endif

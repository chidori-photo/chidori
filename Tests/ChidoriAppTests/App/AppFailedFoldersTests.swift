// Covers failed folders and abandoning in features/indexing/indexing-flow.feature, and what
// dismissing a message about a folder does in features/browsing/library-window.feature.
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let rootPath = "/Volumes/Test/Library"

/// An opened library with the folders `Bad1` to `Bad5` and `Good`.
@MainActor
private struct OpenedLibrary {
    let model: AppModel
    let fileSystem: FakeFileSystem
    let environment: AppEnvironment

    init(
        directory: URL, failing names: [String], error: FileSystemError, defaults: UserDefaults? = nil
    ) async throws {
        let folders = (1...5).map { "Bad\($0)" } + ["Good"]
        var listing = [
            rootPath: folders.map { FileEntry(name: $0, kind: .directory, modifiedAt: 1_000) },
        ]
        for name in folders {
            listing[rootPath + "/" + name] = [
                FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            ]
        }
        fileSystem = FakeFileSystem(listing)
        for name in names {
            fileSystem.setFailure(error, at: rootPath + "/" + name)
        }
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem
        )
        self.environment = environment
        try addLibraryRoot(to: environment)
        model = AppModel(openEnvironment: { environment }, pollInterval: .milliseconds(5), loupeDefaults: defaults)
        await model.start()
    }

    var coverage: IndexCoverage? {
        guard case .ready(let snapshot) = model.libraryState else {
            return nil
        }
        return snapshot.coverage
    }

    var failedNames: [String]? { coverage?.failedFolders.map(\.displayName) }
}

@MainActor
@Test func failedFoldersAreShownAndCanBeRetried() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(
        directory: directory,
        failing: ["Bad2"],
        error: .permissionDenied
    )

    await library.model.indexEverything()
    #expect(library.model.indexingError == nil)
    #expect(library.coverage?.activeJob == nil)
    #expect(library.failedNames == ["Bad2"])
    #expect(library.coverage?.failedFolders.first?.failure == .permissionDenied)
    #expect(library.coverage?.indexedFolderCount == 6)

    library.fileSystem.setFailure(nil, at: rootPath + "/Bad2")
    library.fileSystem.resetCalls()
    await library.model.retryFailedFolders()
    #expect(library.fileSystem.listedPaths == [rootPath + "/Bad2"])
    #expect(library.failedNames == [])
    #expect(library.coverage?.isComplete == true)
}

@MainActor
@Test func oneFolderCanBeTriedAgainWhereItIsShown() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(
        directory: directory,
        failing: ["Bad2", "Bad4"],
        error: .permissionDenied
    )
    await library.model.indexEverything()
    let failed = try #require(library.coverage?.failedFolders.first)
    await library.model.selectFolder(failed.id)
    let shown = try #require(library.model.folderContents)
    #expect(library.model.openFolderMark?.text == "Couldn't be read")
    #expect(!FolderContentsView.showsItems(of: shown))

    library.fileSystem.setFailure(nil, at: rootPath + "/Bad2")
    library.fileSystem.resetCalls()
    await library.model.retryFolder(failed.id)
    #expect(library.fileSystem.listedPaths == [rootPath + "/Bad2"])
    #expect(library.failedNames == ["Bad4"])
    #expect(library.model.folderContents?.folder?.indexState == .indexed)

    // The window can be a moment behind. This must not run a job that waits.
    let paused = try #require(library.coverage?.failedFolders.first)
    _ = try library.environment.chooseIndexScope.execute(.folders([paused.id]))
    await library.model.retryFolder(failed.id)
    #expect(library.coverage?.activeJob?.status == .queued)
    #expect(!library.model.isIndexing)
}

@MainActor
@Test func aDismissedFailureComesBackOnlyIfTheFolderFailsAgain() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let name = "chidori-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let library = try await OpenedLibrary(
        directory: directory, failing: ["Bad2", "Bad4"], error: .permissionDenied, defaults: defaults)
    let model = library.model
    await model.indexEverything()
    let folders = try #require(library.coverage?.failedFolders)
    await model.selectFolder(folders[0].id)
    let notice = try #require(model.shownFolderNotice)
    #expect(notice.message == .permissionDenied)
    model.problems.dismiss(notice.message, of: notice.folderID)
    #expect(model.shownFolderNotice == nil)

    await model.selectFolder(folders[1].id)
    #expect(model.shownFolderNotice?.message == .permissionDenied, "that one wasn't dismissed")
    await model.selectFolder(folders[0].id)
    await model.checkVolume()
    #expect(model.shownFolderNotice == nil)

    let environment = library.environment
    let reopened = AppModel(
        openEnvironment: { environment }, pollInterval: .milliseconds(5), loupeDefaults: defaults)
    await reopened.start()
    await reopened.selectFolder(folders[0].id)
    #expect(reopened.openFolderNotice != nil)
    #expect(reopened.shownFolderNotice == nil)
    // Only the other one is tried again.
    await reopened.retryFolder(folders[1].id)
    #expect(reopened.shownFolderNotice == nil)
    await reopened.retryFolder(folders[0].id)
    #expect(reopened.shownFolderNotice?.message == .permissionDenied)
}

/// Each text is all that the window says about the folder, so it has the reason and what to do.
@Test func oneLineSaysWhatCanBeDoneNow() {
    func text(_ failure: FolderFailure, _ chance: IndexChance) -> String {
        LibrarySummaryText.failureNotice(failure, showsItems: false, chance: chance)
    }
    #expect(text(.timedOut, .now)
        == "This folder took too long to answer. Wait until the NAS is less busy, then try again.")
    #expect(text(.timedOut, .afterIndexing)
        == "This folder took too long to answer. You can try again once indexing is done.")
    #expect(text(.permissionDenied, .afterIndexing)
        == "chidori has no permission to open this folder. Change its permissions on the NAS, then try again once indexing is done.")
    #expect(text(.timedOut, .afterUnfinishedJob)
        == "This folder took too long to answer. Wait until the NAS is less busy, then finish or abandon the paused index job and try again.")
    #expect(text(.timedOut, .withoutVolume) == "This folder took too long to answer.")

    #expect(LibrarySummaryText.notIndexedText(isRoot: false, chance: .afterIndexing)
        == "Not indexed yet. You can index this folder once indexing is done.")
    #expect(LibrarySummaryText.notIndexedText(isRoot: true, chance: .afterUnfinishedJob)
        == "Not indexed yet. To choose folders to index, first finish or abandon the paused index job.")
    #expect(LibrarySummaryText.notIndexedText(isRoot: false, showsSubfolders: true, chance: .afterIndexing)
        == "This folder isn't indexed yet. You see the photos of its indexed subfolders. You can index this folder once indexing is done.")
    #expect(LibrarySummaryText.staleText(wasFinished: false, chance: .afterIndexing)
        == "Partly indexed. You can index the folder again once indexing is done.")
}

@Test(arguments: [
    (FolderFailure.permissionDenied, "permission"),
    (.unreadable, "moved, renamed or damaged"),
    (.timedOut, "too long"),
])
func failedFolderSaysWhyAndWhatToDo(failure: FolderFailure, reason: String) {
    let text = LibrarySummaryText.failureNotice(failure, showsItems: false)
    #expect(text.contains(reason))
    #expect(text.contains("try again"))
    #expect(!text.contains("earlier"))
    // Photos from an earlier time stay visible, so the notice explains them.
    #expect(LibrarySummaryText.failureNotice(failure, showsItems: true).contains("earlier"))
}

@MainActor
@Test func pausedJobCanBeAbandonedToIndexAnotherFolder() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(
        directory: directory,
        failing: (1...5).map { "Bad\($0)" },
        error: .permissionDenied
    )
    let model = library.model
    await model.indexEverything()
    #expect(model.indexingError == .tooManyFolderFailures)
    #expect(library.coverage?.activeJob?.status == .interrupted)
    #expect(library.failedNames?.count == 5)

    await model.abandonIndexing()
    #expect(model.indexingError == nil)
    #expect(library.coverage?.activeJob == nil)
    #expect(library.coverage?.indexedFolderCount == 1)

    let good = try #require(model.folderRows.first { $0.folder.displayName == "Good" })
    #expect(good.folder.indexState == .notIndexed)
    await model.indexFolders([good.folder.id])
    #expect(model.indexingError == nil)
    #expect(library.coverage?.indexedFolderCount == 2)
}

@Test func failedFolderTextNamesTheFolderAndTheReason() throws {
    #expect(LibrarySummaryText.failedFoldersText(count: 1) == "1 folder couldn't be read")
    #expect(LibrarySummaryText.failedFoldersText(count: 2) == "2 folders couldn't be read")
    let reasons = FolderFailure.allCases.map(LibrarySummaryText.failureText)
    #expect(Set(reasons).count == FolderFailure.allCases.count)

    let folder = try Folder(
        id: 2,
        volumeID: 1,
        parentID: 1,
        path: try RelativePath("Library/A"),
        indexState: .notIndexed,
        failure: .permissionDenied
    )
    #expect(LibrarySummaryText.failedFolderLabel(folder) == "Library/A. No permission to open it.")
}

#if DEBUG
@MainActor
@Test func aFolderTriedAgainInTheDetailsGoesOnceItCanBeRead() async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = try await OpenedLibrary(directory: directory, failing: ["Bad2", "Bad4"], error: .permissionDenied)
    await library.model.indexEverything()
    let folder = try #require(library.coverage?.failedFolders.last)
    try #require(folder.displayName == "Bad4")
    library.fileSystem.setFailure(nil, at: rootPath + "/Bad4")
    library.fileSystem.resetCalls()
    let details = OffscreenRows(
        LibraryDetails(model: library.model, snapshot: try #require(library.model.currentSnapshot)) { _ in })
    defer { details.close() }
    await waitUntilMainThreadIsIdle()
    try details.window.perform("Try Again", inRow: 1, named: LibrarySummaryText.failedFolderLabel(folder))
    // It leaves the list as soon as it is asked for, before it was read.
    await waitUntil { library.coverage?.indexedFolderCount == 6 && !library.model.isIndexing }
    #expect(library.failedNames == ["Bad2"])
    #expect(library.fileSystem.listedPaths == [rootPath + "/Bad4"], "only this one")
}

extension WindowTests {
    @Test func showFolderClosesTheDetailsAndOpensTheFolder() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = try await OpenedLibrary(directory: directory, failing: ["Bad2", "Bad4"], error: .permissionDenied)
        let model = library.model
        await model.indexEverything()
        let folder = try #require(library.coverage?.failedFolders.last)
        try #require(model.folderContents?.folder?.id != folder.id)
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        model.showDetails()
        await waitUntil { app.window.childWindows?.isEmpty == false }
        await app.settle()
        let popover = try #require(app.window.childWindows?.first)
        try popover.perform("Show Folder", inRow: 1, named: LibrarySummaryText.failedFolderLabel(folder))
        await waitUntil { model.folderContents?.folder?.id == folder.id }
        #expect(model.problems.detailsRequest == nil)
        #expect(model.shownFolderNotice?.message == .permissionDenied)
    }
}

/// Finds AppKit's table behind a SwiftUI `List`.
@MainActor
private func table(in view: NSView) -> NSTableView? {
    view as? NSTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first
}

@MainActor
@Test func returnShowsTheSelectedFolder() async throws {
    let folders = PreviewFixtures.failedFolders()
    var shown: [Int64] = []
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 560, height: 200),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    // Otherwise closing it would release it a second time.
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: FailedFoldersView(
        folders: folders, chance: .now, canRetry: true, onShow: { shown.append($0) }, onRetry: { _ in }, onRetryAll: {}))
    window.contentView = host
    window.layoutIfNeeded()
    let list = try #require(table(in: host))
    window.makeFirstResponder(list)
    func pressReturn() throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))
        window.sendEvent(event)
    }
    try pressReturn()
    #expect(shown.isEmpty)
    list.selectRowIndexes([1], byExtendingSelection: false)
    // SwiftUI needs a moment to notice the selection. Until then, Return does nothing.
    await waitUntil {
        try? pressReturn()
        return !shown.isEmpty
    }
    #expect(shown == [folders[1].id])
}
#endif

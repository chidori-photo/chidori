#if DEBUG
// Rule: I can dismiss every message in features/browsing/library-window.feature, for messages
// about the open folder.
import AppKit
import SwiftUI
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private let dismiss = "Dismiss Message about This Folder"

@MainActor
private extension HostedApp {
    /// What nearly every folder of a library that is partly indexed has.
    func showFolderMessage() async throws {
        let contents = try #require(model.folderContents)
        let folder = try #require(contents.folder)
        model.setFolderContents(OpenFolderContents(
            folder: try Folder(
                id: folder.id, volumeID: folder.volumeID, parentID: folder.parentID, path: folder.path,
                indexState: .stale, lastCheckedAt: 1),
            snapshot: contents.snapshot, loadedItems: contents.loadedItems))
        await settle()
        try #require(model.shownFolderNotice?.message == .mayHaveChanged)
        try #require(try element("AXButton", dismiss) != nil)
    }

    /// As macOS does it: the buttons of the window come before what has the keyboard.
    func pressEscape(in window: NSWindow? = nil) async throws {
        let (window, escape) = (window ?? self.window, try keyEvent(.escape))
        if !window.performKeyEquivalent(with: escape) {
            window.sendEvent(escape)
        }
        await settle()
    }

    func expectFolderMessage(_ sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(model.shownFolderNotice != nil, sourceLocation: sourceLocation)
        #expect(try element("AXButton", dismiss) != nil, sourceLocation: sourceLocation)
    }
}

extension WindowTests {
    @Test func escapeClearsTheSelectionBesideAFolderMessage() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try await app.showPhotos(20)
        try await app.showFolderMessage()
        app.model.selectItem(10_002)
        app.window.makeFirstResponder(try app.grid())
        await app.settle()
        try await app.pressEscape()
        #expect(app.model.selection.isEmpty)
        try app.expectFolderMessage()
    }

    @Test func escapeLeavesTheKeywordFieldBesideAFolderMessage() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.showFolderMessage()
        model.goToKeywordField()
        await waitUntil { app.isInKeywordField }
        try await app.pressEscape()
        #expect(app.window.firstResponder === (try app.grid()))
        try app.expectFolderMessage()
    }

    @Test func escapeEmptiesTheFieldAboveTheKeywordListBesideAFolderMessage() async throws {
        let (model, _) = try makeKeywordModel()
        let app = await HostedApp(model, size: NSSize(width: 1_200, height: 800))
        defer { app.close() }
        try await app.showFolderMessage()
        model.goToKeywordList()
        await waitUntil { app.isInKeywordList }
        model.keywordList.text = "rome"
        await app.settle()
        try await app.pressEscape()
        #expect(model.keywordList.text == "")
        #expect(app.isInKeywordList)
        try app.expectFolderMessage()
    }

    @Test func escapeClosesTheKeywordsOfTheFilterBarBesideAFolderMessage() async throws {
        let app = await HostedApp(PreviewFixtures.makeModel(), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        app.window.openForSheets()
        try await app.showFolderMessage()
        app.model.chooseFilterKeywords()
        await waitUntil { app.window.childWindows?.isEmpty == false }
        await app.settle()
        try await app.pressEscape(in: try #require(app.window.childWindows?.first))
        #expect(!app.model.filtering.isChoosingKeywords)
        try app.expectFolderMessage()
    }

    @Test func escapeLeavesLoupeViewBesideAFolderMessage() async throws {
        let app = await HostedApp(try makeLoupeModel(NumberedPhotoLoader()), size: NSSize(width: 1_200, height: 850))
        defer { app.close() }
        try await app.showNumberedPhotos(20)
        try await app.showFolderMessage()
        app.model.selectItem(10_002)
        app.model.openLoupe()
        await waitUntil { app.largePhoto != nil }
        await app.settle()
        try await app.pressEscape()
        await waitUntil { app.largePhoto == nil }
        #expect(app.model.loupe == nil)
        try app.expectFolderMessage()
        // Back in the grid, it is for the photos too.
        try await app.pressEscape()
        #expect(app.model.selection.isEmpty)
        try app.expectFolderMessage()
    }
}

/// Neither message about a folder has the key, and no tooltip promises it.
@MainActor
@Test func messagesAboutAFolderHaveNoKey() throws {
    let model = PreviewFixtures.makeModel(selection: .videos)
    model.filtering.chosen = MediaFilter(labels: [.red])
    try #require(model.shownFolderNotice != nil && model.folderWithFilterWarning != nil)
    let window = OffscreenWindow(LibraryMessages(model: model, snapshot: try #require(model.currentSnapshot)))
    defer { window.close() }
    try #require(window.spokenNames(.button).contains("Dismiss Message about Lacking Photos"))
    #expect(!window.press(.escape))
    #expect(!window.tooltips().contains { $0.contains("Esc") })

    // The result of what I just did still has it.
    model.sortError = .notChanged(.sorting)
    #expect(window.press(.escape))
    #expect(model.sortError == nil)
    #expect(model.shownFolderNotice != nil && model.folderWithFilterWarning != nil)
}

/// For the keyboard, because Tab reaches Dismiss only with a setting of macOS.
@MainActor
@Test func theLibraryMenuDismissesTheMessagesAboutTheFolder() throws {
    let model = PreviewFixtures.makeModel(selection: .videos)
    model.filtering.chosen = MediaFilter(labels: [.red])
    let title = dismiss
    func isGray() -> Bool { grayItems(NSHostingMenu(rootView: LibraryMenuItems(model: model))).keys.contains(title) }
    try #require(!isGray())
    chooseItem(title, in: LibraryMenuItems(model: model))
    #expect(model.shownFolderNotice == nil && model.openFolderNotice != nil)
    #expect(model.folderWithFilterWarning != nil, "one at a time")
    chooseItem(title, in: LibraryMenuItems(model: model))
    #expect(model.folderWithFilterWarning == nil)
    #expect(isGray())
}

// MARK: - In a real catalog

private let rootPath = "/Volumes/Test/Library"

/// A library with the folders `A` and `Other`, whose dismissals outlast chidori.
@MainActor
private final class Library {
    let directory: URL
    let defaults: UserDefaults
    private let suite = "chidori-test-\(UUID().uuidString)"
    let fileSystem: FakeFileSystem
    private(set) var environment: AppEnvironment
    private(set) var model: AppModel

    init() async throws {
        directory = try makeTemporaryDirectory()
        defaults = try #require(UserDefaults(suiteName: suite))
        let photo = FileEntry(name: "photo.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000)
        fileSystem = FakeFileSystem([
            rootPath: Self.folders(["A", "Other"]), rootPath + "/A": [photo], rootPath + "/Other": [photo],
        ])
        environment = try Self.environment(directory, "Chidori", fileSystem)
        try addLibraryRoot(to: environment)
        model = Self.model(environment, defaults)
        await model.start()
    }

    static func folders(_ names: [String]) -> [FileEntry] {
        names.map { FileEntry(name: $0, kind: .directory, modifiedAt: 1_000) }
    }

    private static func environment(_ directory: URL, _ name: String, _ files: FakeFileSystem) throws -> AppEnvironment {
        try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("\(name)/catalog.sqlite"), fileSystem: files)
    }

    private static func model(_ environment: AppEnvironment, _ defaults: UserDefaults) -> AppModel {
        AppModel(
            openEnvironment: { environment }, pollInterval: .milliseconds(5), scheduledRescansEnabled: false,
            loupeDefaults: defaults)
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    func relaunch() async {
        model = Self.model(environment, defaults)
        await model.start()
    }

    /// Opens another catalog: a new one with the same folders, or a copy of this one.
    func openCatalog(_ name: String, isCopy: Bool) async throws {
        if isCopy {
            let copy = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            _ = try #require(environment.catalogStore as? any CatalogCopier)
                .copyCatalog(toFileAtPath: copy.appendingPathComponent("catalog.sqlite").path)
        }
        environment = try Self.environment(directory, name, fileSystem)
        if !isCopy {
            try addLibraryRoot(to: environment)
        }
        await relaunch()
    }

    func folder(_ name: String) throws -> Folder {
        try #require(try environment.catalogStore.folders().first { $0.displayName == name })
    }

    func open(_ name: String) async throws { await model.selectFolder(try folder(name).id) }

    /// Orders an index job that waits.
    func order(_ name: String) async throws {
        _ = try environment.chooseIndexScope.execute(.folders([try folder(name).id]))
        await model.refreshLibrary()
    }

    /// Begins that job and stops it before it read anything.
    func beginAndStop() async throws {
        let writer = try #require(environment.catalogStore as? any CatalogWriter)
        _ = try writer.startNextIndexJob()
        _ = try writer.interruptActiveIndexJob()
        await model.refreshLibrary()
    }

    func delete(_ isGone: Bool) async {
        fileSystem.setListing(Self.folders(isGone ? ["Other"] : ["A", "Other"]), at: rootPath)
        fileSystem.setFailure(isGone ? .notFound : nil, at: rootPath + "/A")
        await model.rescanIndexedFolders()
    }

    /// Makes this so for the folder `A`. The second time it was over in between.
    func happen(_ message: FolderMessage, isFirst: Bool) async throws {
        switch message {
        case .permissionDenied, .unreadable, .timedOut:
            let error: FileSystemError = switch message {
            case .permissionDenied: .permissionDenied
            case .timedOut: .timedOut
            default: .ioFailure(5)
            }
            fileSystem.setFailure(error, at: rootPath + "/A")
            if isFirst { await model.indexEverything() } else { await model.retryFolder(try folder("A").id) }
        case .missing:
            if isFirst { await model.indexEverything() } else { await delete(false) }
            await delete(true)
        case .notIndexed:
            if isFirst {
                // Finds the folders and reads none of them.
                _ = try await environment.listSubfolders.execute(folderID: try folder("Library").id)
            }
            try await order("A")
            await model.abandonIndexing()
        case .mayHaveChanged:
            if isFirst { await model.indexEverything() } else { await model.resumeIndexing() }
            try await order("A")
            try await beginAndStop()
        case .indexing:
            if isFirst { await model.indexEverything() } else { await model.resumeIndexing() }
            try await order("A")
        }
    }
}

@MainActor
@Test(arguments: [
    FolderMessage.missing, .permissionDenied, .unreadable, .timedOut, .notIndexed, .mayHaveChanged, .indexing,
])
func aDismissedMessageComesBackOnlyIfThatHappensAgain(message: FolderMessage) async throws {
    let library = try await Library()
    defer { library.remove() }
    try await library.happen(message, isFirst: true)
    try await library.open("A")
    try #require(library.model.shownFolderNotice?.message == message)

    library.model.dismissFolderMessage()
    #expect(library.model.shownFolderNotice == nil)
    #expect(library.model.openFolderNotice?.message == message, "it is still so")
    try await library.open("Other")
    try await library.open("A")
    await library.model.refreshLibrary()
    #expect(library.model.shownFolderNotice == nil)

    await library.relaunch()
    try await library.open("A")
    #expect(library.model.openFolderNotice?.message == message)
    #expect(library.model.shownFolderNotice == nil, "after opening chidori again")

    try await library.happen(message, isFirst: false)
    #expect(library.model.shownFolderNotice?.message == message, "it happened again")
}

/// Its folders have the same numbers, and can be others.
@MainActor
@Test(arguments: [false, true])
func dismissalsBelongToOneCatalog(isRestored: Bool) async throws {
    let library = try await Library()
    defer { library.remove() }
    // A new catalog knows only the root folder at first, and has the same number for it.
    let (name, message): (String, FolderMessage) = isRestored ? ("A", .permissionDenied) : ("Library", .notIndexed)
    if isRestored { try await library.happen(message, isFirst: true) }
    try await library.open(name)
    let id = try library.folder(name).id
    try #require(library.model.shownFolderNotice?.message == message)
    library.model.dismissFolderMessage()
    #expect(library.model.shownFolderNotice == nil)

    try await library.openCatalog("Next", isCopy: isRestored)
    try #require(try library.folder(name).id == id)
    try await library.open(name)
    #expect(library.model.shownFolderNotice?.message == message)
}
#endif

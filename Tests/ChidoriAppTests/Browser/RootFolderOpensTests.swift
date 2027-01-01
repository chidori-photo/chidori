// Scenarios: "The root folder opens when its first subfolders are found", "The root folder
// stays closed if I closed it before anything was found" and "The root folder also opens
// after it couldn't be listed" in features/browsing/folder-tree.feature.
#if DEBUG
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

/// A window with a root folder that was just added, so none of its subfolders are known.
@MainActor
private final class NewLibraryWindow {
    nonisolated static let root = "/Volumes/Test/Library"

    let app: HostedApp
    let directory: URL
    let fileSystem = FakeFileSystem([root: ["First", "Second"].map(folder)])
    private let gate = AppTestGate()

    var model: AppModel { app.model }

    nonisolated static func folder(_ name: String) -> FileEntry {
        FileEntry(name: name, kind: .directory, fileSize: nil, modifiedAt: 1_000)
    }

    init() async throws {
        directory = try makeTemporaryDirectory()
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem
        )
        try addLibraryRoot(to: environment)
        let model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            folderListInterval: .milliseconds(20),
            scheduledRescansEnabled: false
        )
        await model.start()
        app = await HostedApp(model)
        try #require(try rows == ["Library"])
    }

    /// The names in the folder tree from top to bottom.
    var rows: [String] {
        get throws {
            let tree = try app.folderTree()
            return (0..<tree.numberOfRows).compactMap {
                (tree.view(atColumn: 0, row: $0, makeIfNecessary: true) as? OutlineRowCellView)?.titleText
            }
        }
    }

    var isRootOpen: Bool {
        guard let tree = try? app.folderTree() else {
            return false
        }
        return tree.isItemExpanded(tree.item(atRow: 0))
    }

    /// Clicks the triangle of the root folder. AppKit calls the same methods for the arrow
    /// keys and VoiceOver.
    func clickRoot() throws {
        let tree = try app.folderTree()
        let item = try #require(tree.item(atRow: 0))
        if tree.isItemExpanded(item) {
            tree.collapseItem(item)
        } else {
            tree.expandItem(item)
        }
    }

    /// From now on, listing this folder waits for `release`. The counter tells how often
    /// that began.
    func hold(_ path: String) -> OpenCounter {
        let begun = OpenCounter()
        let gate = gate
        fileSystem.setBeforeListing {
            if $0 == path {
                begun.increment()
                gate.blockUntilOpen()
            }
        }
        return begun
    }

    func release() {
        gate.open()
    }

    // Also after a failure, so that no thread waits forever.
    deinit {
        gate.open()
        try? FileManager.default.removeItem(at: directory)
    }
}

extension WindowTests {
    @Test func rootFolderOpensOnceWhenIndexingFindsItsFirstSubfolders() async throws {
        let library = try await NewLibraryWindow()
        let (app, model) = (library.app, library.model)
        defer { app.close() }
        // The job is still running when the tree shows what it found.
        _ = library.hold(NewLibraryWindow.root + "/First")
        let job = Task { await model.indexEverything() }
        await waitUntil { model.folderNodes.first?.children.count == 2 }
        await app.settle()
        #expect(model.isIndexing)
        #expect(try library.rows == ["Library", "First", "Second"])
        library.release()
        await job.value

        if library.isRootOpen {
            try library.clickRoot()
        }
        library.fileSystem.setListing(
            ["First", "Second", "Third"].map(NewLibraryWindow.folder), at: NewLibraryWindow.root)
        // Opening an indexed folder looks for changes in it.
        await model.selectFolder(try #require(model.folderNodes.first?.id))
        try #require(model.folderNodes.first?.children.count == 3)
        await app.settle()
        #expect(try library.rows == ["Library"])
    }

    /// Whether the listing fails in the end makes no difference.
    @Test(arguments: [false, true])
    func rootFolderThatIClosedWhileItWasListedStaysClosed(fails: Bool) async throws {
        let library = try await NewLibraryWindow()
        let (app, model) = (library.app, library.model)
        defer { app.close() }
        let begun = library.hold(NewLibraryWindow.root)
        library.fileSystem.setFailure(fails ? .timedOut : nil, at: NewLibraryWindow.root)
        try library.clickRoot()
        await waitUntil { begun.value == 1 }
        try #require(library.isRootOpen)
        try library.clickRoot()
        library.release()
        await waitUntil {
            fails ? model.folderListingError != nil : model.folderNodes.first?.children.count == 2
        }
        await app.settle()

        library.fileSystem.setFailure(nil, at: NewLibraryWindow.root)
        await model.indexEverything()
        try #require(model.folderNodes.first?.children.count == 2)
        await app.settle()
        #expect(try library.rows == ["Library"])
    }

    /// chidori closed it then, and not the user.
    @Test func rootFolderOpensAfterItCouldNotBeListed() async throws {
        let library = try await NewLibraryWindow()
        let (app, model) = (library.app, library.model)
        defer { app.close() }
        library.fileSystem.setFailure(.timedOut, at: NewLibraryWindow.root)
        try library.clickRoot()
        await waitUntil { model.folderListingError != nil && !library.isRootOpen }
        await app.settle()

        library.fileSystem.setFailure(nil, at: NewLibraryWindow.root)
        await model.indexEverything()
        try #require(model.folderNodes.first?.children.count == 2)
        await app.settle()
        #expect(try library.rows == ["Library", "First", "Second"])
    }
}
#endif

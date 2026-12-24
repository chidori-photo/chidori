// Scenarios: "The marks follow while indexing runs", "A folder that is done never looks
// as if it still waited" and "Nothing moves after a pause" in
// features/browsing/folder-tree.feature.
#if DEBUG
import AppKit
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

/// A window with the folders 00 to 39. "20" contains "New" and "Other", and "New"
/// contains "Deep". After `hold`, each folder is listed only after `release`.
@MainActor
private final class SlowLibrary {
    let app: HostedApp
    let directory: URL
    let fileSystem: FakeFileSystem
    private let gates: [String: AppTestGate]
    private nonisolated static let root = "/Volumes/Test/Library"

    var model: AppModel { app.model }

    init(folderListInterval: Duration = .milliseconds(20)) async throws {
        directory = try makeTemporaryDirectory()
        func folders(_ names: [String]) -> [FileEntry] {
            names.map { FileEntry(name: $0, kind: .directory, fileSize: nil, modifiedAt: 1_000) }
        }
        fileSystem = FakeFileSystem([
            Self.root: folders((0..<40).map { String(format: "%02d", $0) }),
            Self.root + "/20": folders(["New", "Other"]),
            Self.root + "/20/New": folders(["Deep"]),
        ])
        gates = Dictionary(uniqueKeysWithValues: ["20", "20/New", "20/New/Deep", "20/Other"].map { ($0, AppTestGate()) })
        let environment = try makeTestEnvironment(
            databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
            fileSystem: fileSystem
        )
        try addLibraryRoot(to: environment)
        let model = AppModel(
            openEnvironment: { environment },
            pollInterval: .milliseconds(5),
            folderListInterval: folderListInterval,
            scheduledRescansEnabled: false
        )
        await model.start()
        app = await HostedApp(model)
        for name in ["Library", "20", "New"] {
            try await expand(name)
        }
    }

    func expand(_ name: String) async throws {
        let tree = try app.folderTree()
        await waitUntil { self.row(name) != nil }
        tree.expandItem(tree.item(atRow: try #require(row(name))))
        await waitUntil { (self.box(name)?.children.isEmpty) == false }
        await app.settle()
    }

    func row(_ name: String) -> Int? {
        guard let tree = try? app.folderTree() else {
            return nil
        }
        return (0..<tree.numberOfRows).first { (tree.item(atRow: $0) as? OutlineNodeBox<Int64>)?.title == name }
    }

    func box(_ name: String) -> OutlineNodeBox<Int64>? {
        row(name).flatMap { try? app.folderTree().item(atRow: $0) as? OutlineNodeBox<Int64> }
    }

    /// The cell that is in the window now. Asking for a new one would show the newest
    /// mark also if the window didn't.
    func cell(_ name: String) -> OutlineRowCellView? {
        row(name).flatMap {
            try? app.folderTree().view(atColumn: 0, row: $0, makeIfNecessary: false) as? OutlineRowCellView
        }
    }

    static let names = ["20", "New", "Deep", "Other"]

    /// What VoiceOver reads for these folders after their names.
    var words: [String] {
        Self.names.map { name in
            String(cell(name)?.accessibilityLabel()?.dropFirst(name.count + 2) ?? "not in view")
        }
    }

    /// The folders in view whose mark moves.
    var moving: [String] {
        guard let tree = try? app.folderTree() else {
            return []
        }
        return (0..<tree.numberOfRows).compactMap { row in
            (tree.view(atColumn: 0, row: row, makeIfNecessary: false) as? OutlineRowCellView)
                .flatMap { $0.accessibilityLabel()?.hasSuffix(", Indexing") == true ? $0.titleText : nil }
        }
    }

    func hold() {
        let gates = gates
        fileSystem.setBeforeListing { path in
            gates[String(path.dropFirst(Self.root.count + 1))]?.blockUntilOpen()
        }
    }

    func release(_ path: String) {
        gates[path]?.open()
    }

    /// Waits until the job reads a folder and the window has shown it.
    func waitUntilReading() async {
        await waitUntil { self.model.indexProgress != nil }
        // One poll may have begun before that.
        await waitForPolls()
    }

    /// Waits until the job is done with so many folders and the tree shows which one it
    /// reads now. That takes another poll after the list was read.
    func waitUntilTreeShows(indexed count: Int) async {
        await waitUntil {
            self.model.currentSnapshot?.coverage?.indexedFolderCount == count
                && self.model.folderListSnapshot == self.model.currentSnapshot
        }
        await waitForPolls()
    }

    func waitForPolls() async {
        let polls = model.loadGeneration
        await waitUntil { self.model.loadGeneration >= polls + 2 }
        await app.settle()
    }

    func finish(_ job: Task<Void, Never>) async {
        gates.values.forEach { $0.open() }
        await job.value
        app.close()
    }

    // Also after a failure, so that no thread waits forever.
    deinit {
        gates.values.forEach { $0.open() }
        try? FileManager.default.removeItem(at: directory)
    }
}

/// The list can be newer than what is known of the folder being read.
@MainActor
@Test func aFolderThatIsDoneInTheListDoesNotMove() throws {
    let model = PreviewFixtures.makeFolderMarksModel()
    let root = try #require(model.folderNodes.first)
    func id(_ title: String) throws -> Int64 {
        try #require(root.children.first { $0.title == title }).id
    }
    model.readingFolderIDs = [try id("Trips"), root.id]
    #expect(Set(model.movingMarks.keys) == [try id("Trips"), root.id])
    model.readingFolderIDs = [try id("Zoo and more"), root.id]
    #expect(Array(model.movingMarks.keys) == [root.id])
}

/// The next folder is known a moment before the window has read that this one is done.
@MainActor
@Test func theOpenFolderDoesNotWaitAgainWhenItIsDone() throws {
    let model = PreviewFixtures.makeIndexingModel()
    #expect(model.isReadingOpenFolder)
    model.indexProgress = IndexProgress(
        finishedFolderCount: 3, foundFolderCount: 5, mediaCount: 8_200, readingFolderIDs: [99, 1]
    )
    #expect(model.isReadingOpenFolder)
    #expect(model.openFolderMark == .indexing)
    model.readingFolderIDs = [99, 1]
    #expect(!model.isReadingOpenFolder)
    #expect(model.openFolderMark == .waiting(.some))
}

private extension HostedApp {
    /// Whether a text beside the sidebar starts like this.
    func says(_ start: String) -> Bool {
        let texts = try? controls(["AXStaticText"]) { $0.value(forKey: "accessibilityValue") as? String ?? "" }
        return texts?.keys.contains { $0.hasPrefix(start) } == true
    }
}

extension WindowTests {
    @Test func marksFollowWhileIndexingRuns() async throws {
        let library = try await SlowLibrary()
        let (app, model) = (library.app, library.model)
        let tree = try app.folderTree()
        let folder = try #require(library.box("20")?.id)
        await model.selectFolder(folder)
        let clip = try #require(tree.enclosingScrollView).contentView
        clip.scroll(to: NSPoint(x: 0, y: 15 * tree.rowHeight + 7))
        tree.enclosingScrollView?.reflectScrolledClipView(clip)
        await app.settle()
        #expect(library.words == Array(repeating: "Not indexed", count: 4))
        let position = clip.bounds.origin
        let rows = tree.numberOfRows

        library.hold()
        let job = Task { await model.indexFolders([folder]) }
        let waits = "Waiting to be indexed"
        await library.waitUntilReading()
        try #require(library.words == ["Indexing", waits, waits, waits])
        #expect(library.moving == ["20"])
        let above = try #require(library.cell("20"))
        let spinner = try #require(app.views(NSProgressIndicator.self, in: above).first)

        library.release("20")
        await waitUntil { library.words == ["Indexing", "Indexing", waits, waits] }
        #expect(library.moving == ["20", "New"])

        library.release("20/New")
        await library.waitUntilTreeShows(indexed: 2)
        try #require(library.words == ["Indexing", "Indexing", "Indexing", waits])
        // New is done with everything inside it before the next folder begins.
        library.release("20/New/Deep")
        await waitUntil { library.words == ["Indexing", "Indexed", "Indexed", "Indexing"] }
        // It was never taken away, so it turned all the time.
        #expect(library.cell("20") === above)
        #expect(app.views(NSProgressIndicator.self, in: above).first === spinner)
        #expect(above.showsProgress)
        #expect(tree.selectedRowIndexes == IndexSet(integer: try #require(library.row("20"))))
        #expect(clip.bounds.origin == position)
        #expect(tree.numberOfRows == rows)

        library.release("20/Other")
        await waitUntil { library.words == Array(repeating: "Indexed", count: 4) }
        #expect(library.moving.isEmpty)
        #expect(model.openFolderMark == .indexed)
        #expect(library.cell("20")?.symbolName == "circle.fill")
        #expect(clip.bounds.origin == position)
        await library.finish(job)
    }

    /// The list is read too rarely to see here that a folder is done. Its mark must not
    /// go back to waiting meanwhile, and the first one must not wait for the list.
    @Test func aFinishedFolderNeverLooksAsIfItStillWaited() async throws {
        let library = try await SlowLibrary(folderListInterval: .seconds(3_600))
        let (app, model) = (library.app, library.model)
        let tree = try app.folderTree()
        tree.scrollRowToVisible(try #require(library.row("Other")))
        await app.settle()
        let folder = try #require(library.box("20")?.id)
        let parts = try ["New", "Other"].map { try #require(library.box($0)?.id) }

        library.hold()
        let job = Task { await model.indexFolders(parts) }
        await library.waitUntilReading()
        try #require(library.moving == ["20", "New"])
        await model.selectFolder(parts[1])
        #expect(model.openFolderMark == .waiting(.nothing))
        #expect(!model.isReadingOpenFolder)
        await waitUntil { app.says("Waiting to be indexed.") }
        library.release("20/New")
        await waitUntil { model.currentSnapshot?.coverage?.indexedFolderCount == 1 }
        // The next poll knows of the next folder.
        await library.waitForPolls()
        #expect(library.moving == ["20", "New"])
        // What the window says about the open folder is ahead of the tree.
        library.release("20/New/Deep")
        await waitUntil { model.isReadingOpenFolder }
        #expect(model.openFolderMark == .indexing)
        await waitUntil { app.says("Indexing. Partial results") }
        library.release("20/Other")
        await job.value
        #expect(model.readingFolderIDs.isEmpty)
        #expect(!model.isReadingOpenFolder)
        await waitUntil { library.words == ["Partly indexed", "Indexed", "Indexed", "Indexed"] }
        #expect(model.folderList.known([folder]).first?.indexState == .notIndexed)
        await library.finish(job)
    }

    @Test func aFolderFoundInAWaitingOneWaitsToo() async throws {
        let library = try await SlowLibrary()
        let (app, model) = (library.app, library.model)
        let tree = try app.folderTree()
        // The catalog doesn't know it yet.
        library.fileSystem.setListing(
            [FileEntry(name: "Late", kind: .directory, fileSize: nil, modifiedAt: 1_000)],
            at: "/Volumes/Test/Library/20/Other"
        )
        tree.scrollRowToVisible(try #require(library.row("Other")) + 1)
        await app.settle()
        let folder = try #require(library.box("20")?.id)
        library.hold()
        // The job stays in 20 anyway.
        library.release("20/Other")
        let job = Task { await model.indexFolders([folder]) }
        await library.waitUntilReading()
        try await library.expand("Other")

        try #require(library.words == ["Indexing"] + Array(repeating: "Waiting to be indexed", count: 3))
        #expect(library.cell("Late")?.accessibilityLabel() == "Late, Waiting to be indexed")
        await model.selectFolder(try #require(library.box("Late")?.id))
        await waitUntil { app.says("Waiting to be indexed.") }
        #expect(!app.says("Not indexed yet.") && !app.says("Indexing is in progress."))

        await library.finish(job)
        #expect(model.folderNodes.first?.children[20].mark?.text == "Indexed")
    }

    @Test func nothingMovesAfterAPause() async throws {
        let library = try await SlowLibrary()
        let model = library.model
        try library.app.folderTree().scrollRowToVisible(try #require(library.row("Other")))
        await library.app.settle()
        let folder = try #require(library.box("20")?.id)
        library.hold()
        library.release("20")
        let job = Task { await model.indexFolders([folder]) }
        await library.waitUntilTreeShows(indexed: 1)
        try #require(library.moving == ["20", "New"])
        model.cancelIndexing()
        await job.value
        await waitUntil {
            library.words == ["Partly indexed", "Not indexed", "Not indexed", "Not indexed"]
        }
        #expect(library.moving.isEmpty)
        await library.finish(job)
    }
}
#endif

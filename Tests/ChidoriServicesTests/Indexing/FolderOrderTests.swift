// Covers "One folder is finished before the next begins" and "The order stays the same
// after a pause" in features/indexing/index-jobs.feature.
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

struct FolderOrderTests {
    private let catalog: TestCatalog
    private let fileSystem = TestFileSystem()
    private let decoder = FakeDecoder()
    private let indexer: CatalogIndexer

    init() throws {
        catalog = try makeCatalog()
        indexer = makeIndexer(catalog: catalog, fileSystem: fileSystem, decoder: decoder)
        // "A b" comes after what is inside "A", although a space is smaller than a slash.
        // Uppercase and lowercase count the same.
        try addFolders("Library", ["b", "C", "A b", "A"])
        try addFolders("Library/A", ["Two", "One"])
        try addFolders("Library/A/One", ["Deep"])
        try addFolders("Library/b", ["Inside"])
        try addFolders("Library/C", [])
    }

    private static let inOrder = [
        "Library", "Library/A", "Library/A/One", "Library/A/One/Deep", "Library/A/Two",
        "Library/A b", "Library/b", "Library/b/Inside", "Library/C",
    ]

    /// Each folder also has a photo, so that a job can be stopped in it.
    private func addFolders(_ path: String, _ names: [String]) throws {
        fileSystem.set(absolute(path), [file("photo.jpg")] + names.map { directory($0) })
        for name in names {
            fileSystem.set(absolute(path + "/" + name), [file("photo.jpg")])
        }
    }

    /// Adds a folder to the catalog, as if the user had expanded the one it is in.
    @discardableResult
    private func know(_ path: String, in parentID: Int64) throws -> Int64 {
        try catalog.database.upsertFolder(
            volumeID: catalog.root.volumeID, parentID: parentID,
            path: try RelativePath(path), foundBy: .other
        ).id
    }

    private var listed: [String] {
        fileSystem.listedPaths.map { String($0.dropFirst(testMountPath.count + 1)) }
    }

    @Test func eachFolderIsFinishedWithAllInsideItBeforeTheNext() async throws {
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(listed == Self.inOrder)
        // The window shows them in the same order.
        let shown = try GetLibraryFolders(store: catalog.database).execute()
        #expect(shown.map(\.folder.path.displayPath) == Self.inOrder)
    }

    /// Their IDs are in another order, and the job finds the others among them.
    @Test func foldersKnownBeforeAreReadInTheSameOrder() async throws {
        let c = try know("Library/C", in: catalog.root.id)
        let a = try know("Library/A", in: catalog.root.id)
        try know("Library/A/Two", in: a)
        let one = try know("Library/A/One", in: a)
        try know("Library/A/One/Deep", in: one)
        #expect(c < a)
        _ = try queueEverything(catalog)
        _ = try await indexer.runNextJob()
        #expect(listed == Self.inOrder)
    }

    @Test(arguments: inOrder.dropFirst())
    func theOrderStaysTheSameAfterAPause(pausedIn path: String) async throws {
        _ = try queueEverything(catalog)
        decoder.setBefore { if $0.hasSuffix(absolute(path + "/photo.jpg")) { throw CancellationError() } }
        await #expect(throws: CancellationError.self) { try await indexer.runNextJob() }
        let position = try #require(Self.inOrder.firstIndex(of: path))
        #expect(listed == Array(Self.inOrder[...position]))

        decoder.setBefore(nil)
        _ = try await indexer.runNextJob()
        // Only the folder it was paused in is read again.
        #expect(listed == Array(Self.inOrder[...position]) + Array(Self.inOrder[position...]))
        #expect(try catalog.database.folders().allSatisfy { $0.indexState == .indexed })
    }

    /// Only the chosen ones, also if one of them is inside a folder that isn't.
    @Test func chosenFoldersAreReadInTheSameOrder() async throws {
        let c = try know("Library/C", in: catalog.root.id)
        let b = try know("Library/b", in: catalog.root.id)
        let a = try know("Library/A", in: catalog.root.id)
        let one = try know("Library/A/One", in: a)
        _ = try queueFolders(catalog, [c, b, one])
        _ = try await indexer.runNextJob()
        #expect(listed == ["Library/A/One", "Library/A/One/Deep", "Library/b", "Library/b/Inside", "Library/C"])
    }
}

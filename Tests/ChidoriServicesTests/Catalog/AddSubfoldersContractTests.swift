// Covers how the catalog stores the subfolders found by expanding a folder, in
// features/browsing/folder-tree.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private struct Library {
    let catalog: any CatalogStore & CatalogWriter
    let root: RootFolder

    init(_ kind: CatalogKind) throws {
        switch kind {
        case .fake: catalog = FakeCatalog()
        case .grdb: catalog = try CatalogDatabase(path: ":memory:")
        }
        let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
        root = try catalog.addRootFolder(
            AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
        )
    }

    func add(_ paths: String..., to folderID: Int64? = nil) throws -> FolderWithSubfolders {
        try add(paths, to: folderID)
    }

    func add(_ paths: [String], to folderID: Int64? = nil) throws -> FolderWithSubfolders {
        try catalog.addSubfolders(
            paths.map { ListedSubfolder(path: try RelativePath($0)) },
            to: folderID ?? root.id
        )
    }

    func folder(_ path: String) throws -> Folder {
        try #require(try catalog.folders().first { $0.path.displayPath == path })
    }

    func index(_ folder: Folder) throws {
        _ = try ChooseIndexScope(store: catalog, writer: catalog).execute(.folders([folder.id]))
        _ = try catalog.startNextIndexJob()
        for folder in try catalog.folders() where folder.indexState == .indexing {
            _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
        }
        _ = try #require(try catalog.completeActiveIndexJob())
    }
}

@Test(arguments: CatalogKind.allCases)
func listedSubfoldersAreAddedAsNotIndexed(kind: CatalogKind) throws {
    let library = try Library(kind)
    #expect(try library.folder("Library").subfoldersKnown == false)

    let result = try library.catalog.addSubfolders(
        [
            ListedSubfolder(path: try RelativePath("Library/A"), otherName: "a"),
            ListedSubfolder(path: try RelativePath("Library/B")),
        ],
        to: library.root.id
    )
    #expect(result.folder == (try library.folder("Library")))
    #expect(result.folder.subfoldersKnown)
    #expect(result.folder.indexState == .notIndexed)
    #expect(result.subfolders.map(\.path.displayPath) == ["Library/A", "Library/B"])
    #expect(result.subfolders.map(\.otherName) == ["a", nil])
    #expect(result.subfolders == (try library.catalog.childFolders(parentID: library.root.id)))
    for subfolder in result.subfolders {
        #expect(subfolder.indexState == .notIndexed)
        #expect(!subfolder.subfoldersKnown)
        #expect(!subfolder.isChosen)
    }
}

@Test(arguments: CatalogKind.allCases)
func emptyListingIsRememberedToo(kind: CatalogKind) throws {
    let library = try Library(kind)
    let result = try library.add()
    #expect(result.subfolders.isEmpty)
    #expect(try library.folder("Library").subfoldersKnown)
}

@Test(arguments: CatalogKind.allCases)
func listingAgainKeepsWhatIsKnown(kind: CatalogKind) throws {
    let library = try Library(kind)
    _ = try library.add("Library/A", "Library/B")
    let a = try library.folder("Library/A")
    try library.index(a)
    _ = try library.catalog.setFolderColorLabel(folderID: a.id, label: .red)
    let indexed = try library.folder("Library/A")
    #expect(indexed.subfoldersKnown)

    // Another spelling of A, and B isn't listed. Neither changes here, because
    // an index job may be working on them.
    let result = try library.add("Library/a", "Library/C")

    #expect(result.subfolders.map(\.path.displayPath) == ["Library/A", "Library/B", "Library/C"])
    #expect(try library.folder("Library/A") == indexed)
}

@Test(arguments: CatalogKind.allCases)
func newSubfolderIsChosenIfItsFolderIs(kind: CatalogKind) throws {
    let library = try Library(kind)
    _ = try library.add("Library/A", "Library/B")
    let a = try library.folder("Library/A")
    try library.index(a)

    #expect(try library.add("Library/A/New", to: a.id).subfolders.map(\.isChosen) == [true])
    let b = try library.folder("Library/B")
    #expect(try library.add("Library/B/New", to: b.id).subfolders.map(\.isChosen) == [false])
    // It waits like any other new folder inside a chosen one.
    #expect(try library.catalog.activeIndexJob() == nil)
    let new = try library.folder("Library/A/New")
    #expect(try library.catalog.automaticIndexScope()?.selectedFolderIDs == [new.id])
}

/// Otherwise a folder that was empty once could never be expanded again, even if
/// it has subfolders by now.
@Test(arguments: CatalogKind.allCases)
func listingAFolderForgetsThatItsSubfoldersWereEmpty(kind: CatalogKind) throws {
    let library = try Library(kind)
    let paths = ["Library/Empty", "Library/Full", "Library/Emptied", "Library/Indexed"]
    _ = try library.add(paths)
    _ = try library.add([], to: library.folder("Library/Empty").id)
    _ = try library.add(["Library/Full/Day"], to: library.folder("Library/Full").id)
    _ = try library.add([], to: library.folder("Library/Full/Day").id)
    // All it had is missing now.
    _ = try library.add(["Library/Emptied/Day"], to: library.folder("Library/Emptied").id)
    _ = try library.catalog.markFolderMissing(folderID: library.folder("Library/Emptied/Day").id)
    // Rescans look after this one.
    try library.index(library.folder("Library/Indexed"))
    #expect(try library.catalog.childFolders(parentID: library.root.id).allSatisfy(\.subfoldersKnown))

    let result = try library.add(paths)

    #expect(result.subfolders.filter(\.subfoldersKnown).map(\.displayName) == ["Full", "Indexed"])
    #expect(result.subfolders == (try library.catalog.childFolders(parentID: library.root.id)))
    #expect(result.folder.subfoldersKnown)
    // Only the listed folder's own subfolders are concerned.
    #expect(try library.folder("Library/Full/Day").subfoldersKnown)
}

/// The listing may be older than the lookup that found the folder gone.
@Test(arguments: CatalogKind.allCases)
func missingSubfolderStaysMissing(kind: CatalogKind) throws {
    let library = try Library(kind)
    _ = try library.add("Library/A")
    _ = try library.catalog.markFolderMissing(folderID: library.folder("Library/A").id)
    let missing = try library.folder("Library/A")

    let result = try library.add("Library/a", "Library/B")

    #expect(result.subfolders.map(\.path.displayPath) == ["Library/B"])
    #expect(try library.folder("Library/A") == missing)
}

@Test(arguments: CatalogKind.allCases)
func subfoldersAreAddedTogetherOrNotAtAll(kind: CatalogKind) throws {
    let library = try Library(kind)
    _ = try library.add("Library/Empty")
    _ = try library.add([], to: library.folder("Library/Empty").id)
    let before = try library.catalog.folders()

    // The second one isn't directly inside the folder, which is noticed only
    // after the first one was added.
    #expect(throws: CatalogError.invalidFolder) {
        try library.add("Library/New", "Elsewhere/Trip")
    }
    #expect(try library.catalog.folders() == before)
}

@Test(arguments: CatalogKind.allCases)
func missingFolderTakesNoSubfolders(kind: CatalogKind) throws {
    let library = try Library(kind)
    _ = try library.add("Library/A")
    let a = try library.folder("Library/A")
    _ = try library.catalog.markFolderMissing(folderID: a.id)
    let before = try library.catalog.folders()

    #expect(throws: CatalogError.invalidFolder) { try library.add("Library/A/Day", to: a.id) }
    #expect(throws: CatalogError.folderNotFound(99)) { try library.add("Library/A/Day", to: 99) }
    #expect(try library.catalog.folders() == before)
}

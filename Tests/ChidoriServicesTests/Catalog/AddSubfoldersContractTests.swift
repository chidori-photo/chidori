// Covers how the catalog stores the subfolders found by expanding a folder, in
// features/browsing/folder-tree.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private struct Library {
    let catalog: CatalogDatabase
    let root: RootFolder

    init() throws {
        catalog = try CatalogDatabase(path: contractCatalogPath())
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

@Test func listedSubfoldersAreAddedAsNotIndexed() throws {
    let library = try Library()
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

@Test func emptyListingIsRememberedToo() throws {
    let library = try Library()
    let result = try library.add()
    #expect(result.subfolders.isEmpty)
    #expect(try library.folder("Library").subfoldersKnown)
}

@Test func listingAgainKeepsWhatIsKnown() throws {
    let library = try Library()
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

@Test func newSubfolderIsChosenIfItsFolderIs() throws {
    let library = try Library()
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
@Test func listingAFolderForgetsThatItsSubfoldersWereEmpty() throws {
    let library = try Library()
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
@Test func missingSubfolderStaysMissing() throws {
    let library = try Library()
    _ = try library.add("Library/A")
    _ = try library.catalog.markFolderMissing(folderID: library.folder("Library/A").id)
    let missing = try library.folder("Library/A")

    let result = try library.add("Library/a", "Library/B")

    #expect(result.subfolders.map(\.path.displayPath) == ["Library/B"])
    #expect(try library.folder("Library/A") == missing)
}

@Test func subfoldersAreAddedTogetherOrNotAtAll() throws {
    let library = try Library()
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

@Test func missingFolderTakesNoSubfolders() throws {
    let library = try Library()
    _ = try library.add("Library/A")
    let a = try library.folder("Library/A")
    _ = try library.catalog.markFolderMissing(folderID: a.id)
    let before = try library.catalog.folders()

    #expect(throws: CatalogError.invalidFolder) { try library.add("Library/A/Day", to: a.id) }
    let unknown = try Folder(
        id: 99, volumeID: a.volumeID, parentID: library.root.id, path: a.path, indexState: .notIndexed)
    #expect(throws: CatalogError.folderNotFound(99)) {
        try library.catalog.addSubfolders([], ifUnchanged: FolderWithSubfolders(folder: unknown, subfolders: []))
    }
    #expect(try library.catalog.folders() == before)
}

// MARK: - A listing that arrives late

/// What can be saved about a folder or its subfolders while it is listed.
enum SavedMeanwhile: CaseIterable, Sendable {
    case subfolderAdded, subfolderRespelled, subfolderGotASecondName, subfolderWentMissing, subfolderCameBack
    case subfolderReplaced, folderRespelled, folderChecked
}

@Test(arguments: SavedMeanwhile.allCases)
func listingIsRefusedIfSomethingWasSavedSinceItBegan(saved: SavedMeanwhile) throws {
    let library = try Library()
    _ = try library.add("Library/P")
    let p = try library.folder("Library/P")
    _ = try library.add(["Library/P/a", "Library/P/gone"], to: p.id)
    _ = try library.catalog.markFolderMissing(folderID: library.folder("Library/P/gone").id)
    try library.index(p)
    let earlier = try library.catalog.folderWithSubfolders(p.id)
    func upsert(_ path: String, in parent: Int64, otherName: String? = nil) throws {
        _ = try library.catalog.upsertFolder(
            volumeID: p.volumeID, parentID: parent, path: try RelativePath(path), otherName: otherName,
            foundBy: .other)
    }

    switch saved {
    case .subfolderAdded: try upsert("Library/P/b", in: p.id)
    case .subfolderRespelled: try upsert("Library/P/A", in: p.id)
    case .subfolderGotASecondName: try upsert("Library/P/a", in: p.id, otherName: "A")
    case .subfolderWentMissing:
        _ = try library.catalog.markFolderMissing(folderID: library.folder("Library/P/a").id)
    case .subfolderCameBack: try upsert("Library/P/gone", in: p.id)
    case .subfolderReplaced:
        // Another folder under the same name: the old one got a new name and is gone, and a new one took its place.
        let a = try library.folder("Library/P/a")
        _ = try library.catalog.renameFolder(
            a.id, from: a.path, to: try RelativePath("Library/P/old"), compared: [:], absent: [])
        _ = try library.catalog.markFolderMissing(folderID: a.id)
        try upsert("Library/P/a", in: p.id)
    case .folderRespelled: try upsert("Library/p", in: library.root.id)
    case .folderChecked:
        _ = try library.catalog.recordFolderCheck(folderID: p.id, checkedAt: 2_000, listedModifiedAt: nil)
    }
    let before = try library.catalog.folders()
    // In the folder's spelling of then, which by now may be the wrong one.
    let listed = [ListedSubfolder(path: try RelativePath("Library/P/late"))]

    #expect(try library.catalog.addSubfolders(listed, ifUnchanged: earlier) == nil)
    #expect(try library.catalog.folders() == before)
}

/// Opening a stale folder makes it indexed again and keeps the time of its last check.
@Test func listingOfAFolderFinishedSinceItBeganIsRefused() throws {
    let library = try Library()
    _ = try library.add("Library/P")
    let p = try library.folder("Library/P")
    try library.index(p)
    _ = try library.catalog.markFolderStale(folderID: p.id)
    let earlier = try library.catalog.folderWithSubfolders(p.id)
    let checkedAt = try #require(earlier.folder.lastCheckedAt)
    _ = try library.catalog.recordFolderCheck(folderID: p.id, checkedAt: checkedAt, listedModifiedAt: nil)
    let before = try library.catalog.folders()
    let listed = [ListedSubfolder(path: try RelativePath("Library/P/late"))]

    #expect(try library.catalog.addSubfolders(listed, ifUnchanged: earlier) == nil)
    #expect(try library.catalog.folders() == before)
}

/// Without subfolders, nothing but the folder itself shows that it is gone. That is no error: whoever
/// listed it just doesn't save anything.
@Test func listingOfAFolderThatWentMissingIsRefused() throws {
    let library = try Library()
    _ = try library.add("Library/P")
    let p = try library.folder("Library/P")
    let earlier = try library.catalog.folderWithSubfolders(p.id)
    _ = try library.catalog.markFolderMissing(folderID: p.id)
    let before = try library.catalog.folders()

    #expect(try library.catalog.addSubfolders([], ifUnchanged: earlier) == nil)
    #expect(try library.catalog.folders() == before)
}

/// Only its own path tells then. The listed paths are inside the path that it had, so saving them would fail.
@Test func listingOfAFolderWithAnotherPathByNowIsRefused() throws {
    let library = try Library()
    _ = try library.add("Library/P")
    let p = try library.folder("Library/P")
    let earlier = try library.catalog.folderWithSubfolders(p.id)
    _ = try library.catalog.upsertFolder(
        volumeID: p.volumeID, parentID: library.root.id, path: try RelativePath("Library/p"), otherName: nil,
        foundBy: .other)
    let before = try library.catalog.folders()
    let listed = [ListedSubfolder(path: try RelativePath("Library/P/late"))]

    #expect(try library.catalog.addSubfolders(listed, ifUnchanged: earlier) == nil)
    #expect(try library.catalog.folders() == before)
}

/// None of this changes which subfolders there are. A running job writes states all the time.
@Test func listingCountsThoughLabelsAndStatesChangedSinceItBegan() throws {
    let library = try Library()
    _ = try library.add("Library/P")
    let p = try library.folder("Library/P")
    _ = try library.add(["Library/P/a"], to: p.id)
    let a = try library.folder("Library/P/a")
    let earlier = try library.catalog.folderWithSubfolders(p.id)
    _ = try library.catalog.setFolderColorLabel(folderID: p.id, label: .red)
    _ = try library.catalog.setFolderColorLabel(folderID: a.id, label: .green)
    _ = try ChooseIndexScope(store: library.catalog, writer: library.catalog).execute(.folders([p.id]))
    let listed = [ListedSubfolder(path: a.path), ListedSubfolder(path: try RelativePath("Library/P/b"))]

    let result = try library.catalog.addSubfolders(listed, ifUnchanged: earlier)

    #expect(result?.subfolders.map(\.displayName) == ["a", "b"])
}

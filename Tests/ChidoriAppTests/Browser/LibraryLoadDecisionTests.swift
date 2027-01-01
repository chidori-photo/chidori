// No feature file: what a library load decides, without a window. What the user sees of it is in the
// scenarios of features/browsing.
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriApp

private func folder(
    _ id: Int64, _ state: IndexState = .indexed, path: String = "Library/Caf\u{E9}", checkedAt: Int64 = 1
) throws -> Folder {
    try Folder(
        id: id, volumeID: 1, parentID: id == 1 ? nil : 1, path: try RelativePath(id == 1 ? "Library" : path),
        indexState: state, lastCheckedAt: checkedAt)
}

struct SelectionAfterALoadTests {
    private typealias Match = LibraryWorkspaceLoader.SavedFolderMatch

    private func selection(_ saved: Match, _ requested: PhotoSource?) throws -> PhotoSource? {
        LibraryWorkspaceLoader.selection(saved: saved, requested: requested, in: FolderList(rows: [
            LibraryFolderRow(folder: try folder(1), depth: 0), LibraryFolderRow(folder: try folder(2), depth: 1),
        ]))
    }

    @Test func theFolderFromTheLastSessionComesFirst() throws {
        #expect(try selection(.found(2), nil) == .folder(2))
        #expect(try selection(.found(2), .collection(7)) == .folder(2))
    }

    @Test func whatWasRequestedStays() throws {
        #expect(try selection(.unknown, .folder(2)) == .folder(2))
        // Folder 7 isn't there, but a smart collection isn't in the list of folders.
        #expect(try selection(.gone, .collection(7)) == .collection(7))
    }

    @Test func theRootFolderOpensInPlaceOfOneThatIsGone() throws {
        #expect(try selection(.unknown, .folder(7)) == .folder(1))
        #expect(try selection(.gone, nil) == .folder(1))
    }
}

@MainActor
struct PhotosBeforeTests {
    private func before(
        _ folder: Folder, itemIDs: [Int64] = [5, 6], inSubfolders: Bool? = nil, mayHaveChanged: Bool = false
    ) throws -> PhotosBefore {
        PhotosBefore(
            contents: OpenFolderContents(
                folder: folder, snapshot: try MediaIDSnapshot(folderID: folder.id, itemIDs: itemIDs),
                loadedItems: LoadedMediaItems(), hasPhotosInSubfolders: inSubfolders),
            mayHaveChanged: mayHaveChanged)
    }

    @Test func aPollReadsOnlyAFolderThatIsBeingIndexed() throws {
        #expect(try !before(folder(2)).mayDiffer(inUnlisted: 2))
        #expect(try before(folder(2, .indexing)).mayDiffer(inUnlisted: 2))
        // While folder 3 opens, another one is still shown.
        #expect(try !before(folder(2, .indexing)).mayDiffer(inUnlisted: 3))
        #expect(try before(folder(2), mayHaveChanged: true).mayDiffer(inUnlisted: 2))
        #expect(!PhotosBefore(contents: nil, mayHaveChanged: false).mayDiffer(inUnlisted: 2))
    }

    @Test func anIndexedFolderIsNotReadAgainWhenAnotherOneChanged() throws {
        #expect(try !before(folder(2)).mayDiffer(inListed: folder(2)))
        #expect(try !before(folder(2)).mayDiffer(inListed: folder(2, checkedAt: 9)))
        #expect(try before(folder(2), mayHaveChanged: true).mayDiffer(inListed: folder(2)))
        #expect(try before(folder(2)).mayDiffer(inListed: folder(3)))
        #expect(try PhotosBefore(contents: nil, mayHaveChanged: false).mayDiffer(inListed: folder(2)))
    }

    @Test func aFolderIsReadAgainIfItsPhotosOrTheirPathsCanBeOthers() throws {
        #expect(try before(folder(2, .indexing)).mayDiffer(inListed: folder(2)))
        #expect(try before(folder(2)).mayDiffer(inListed: folder(2, .indexing)))
        #expect(try before(folder(2), itemIDs: []).mayDiffer(inListed: folder(2)))
        // The same name for the NAS, with the accent as a character of its own.
        #expect(try before(folder(2)).mayDiffer(inListed: folder(2, path: "Library/Cafe\u{301}")))
    }

    @Test func whatWasReadIsNewsOnlyIfItDiffers() throws {
        let shown = try before(folder(2), inSubfolders: true)
        #expect(try shown.isSame(folder(2), count: 2, hasPhotosInSubfolders: true))
        // Nobody counted or looked.
        #expect(try shown.isSame(folder(2), count: nil, hasPhotosInSubfolders: nil))
        #expect(try !shown.isSame(folder(2), count: 3, hasPhotosInSubfolders: true))
        #expect(try !shown.isSame(folder(2), count: 2, hasPhotosInSubfolders: false))
        #expect(try !shown.isSame(folder(2, checkedAt: 9), count: 2, hasPhotosInSubfolders: true))
        #expect(try !before(folder(2), mayHaveChanged: true).isSame(folder(2), count: 2, hasPhotosInSubfolders: nil))
        #expect(try !PhotosBefore(contents: nil, mayHaveChanged: false)
            .isSame(folder(2), count: 2, hasPhotosInSubfolders: nil))
    }
}

#if DEBUG
/// The list of folders counts as the same one then, because Swift finds both spellings equal. A check
/// that finds the new name asks only for the list.
@MainActor
@Test(arguments: [StoredSortOrder.filename, nil])
func photosAreReadAgainIfOnlyTheUnicodeFormOfTheirFolderChanged(plainOrder: StoredSortOrder?) async throws {
    let directory = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = "/Volumes/Test/Library"
    let environment = try makeTestEnvironment(
        databaseURL: directory.appendingPathComponent("Chidori/catalog.sqlite"),
        fileSystem: FakeFileSystem([
            library: [FileEntry(name: "Caf\u{E9}", kind: .directory)],
            library + "/Caf\u{E9}": [
                FileEntry(name: "a.jpg", kind: .regularFile, fileSize: 100, modifiedAt: 1_000),
            ],
        ]))
    try addLibraryRoot(to: environment)
    _ = try environment.chooseIndexScope.execute(.everything)
    _ = try await environment.indexer.runNextJob()
    let list = FolderList(rows: try environment.getLibraryFolders.execute())
    let cafe = try #require(list.rows.first { $0.depth == 1 }).folder
    let read = try environment.getFolderContentsPage.execute(folderID: cafe.id, sortOrder: .filename)
    let shown = OpenFolderContents(
        folder: read.folder, snapshot: read.snapshot, loadedItems: LoadedMediaItems(read.items),
        hasPhotosInSubfolders: read.hasPhotosInSubfolders)

    let newPath = try RelativePath("Library/Cafe\u{301}")
    let writer = try #require(environment.catalogStore as? any CatalogWriter)
    let parentID: Int64 = try #require(cafe.parentID)
    _ = try writer.upsertFolder(
        volumeID: cafe.volumeID, parentID: parentID, path: newPath, foundBy: .other)
    let loaded = try await LibraryWorkspaceLoader.load(
        using: environment, preferredSelection: .folder(cafe.id), previousFolderList: list,
        folderListSnapshot: nil, postponingFolderList: false, previousContents: shown, plainOrder: plainOrder,
        refreshing: .folderList)

    try #require(loaded.folderList === list)
    switch loaded.contents {
    case .loaded(let contents?):
        #expect(plainOrder != nil)
        let photo = try #require(contents.items.first)
        #expect(photo.path.hasSameDisplaySpelling(as: try RelativePath("Library/Cafe\u{301}/a.jpg")))
    case .inSession(let folder, _):
        #expect(plainOrder == nil)
        #expect(folder.path.hasSameDisplaySpelling(as: newPath))
    default:
        Issue.record("The photos keep their old paths.")
    }
}
#endif

struct LoadBasisTests {
    private static let list = FolderList()

    private func basis(
        load: Int = 1, _ requested: PhotoSource? = .folder(2), opened: Int = 1, order: Int = 1,
        list: FolderList = Self.list
    ) -> LoadBasis {
        LoadBasis(
            loadGeneration: load, requested: requested, selectionGeneration: opened, sortRevision: order,
            folderList: list)
    }

    @Test(arguments: [false, true])
    func theNewestLoadWins(hasFolderList: Bool) {
        #expect(basis().answer(now: basis(), hasFolderList: hasFolderList) == .all)
        // Whatever else is different: the newer one began with that.
        let later = basis(load: 2, .folder(3), opened: 2, order: 2, list: FolderList())
        #expect(basis().answer(now: later, hasFolderList: hasFolderList) == .nothing)
    }

    @Test func aLoadStartsOverIfItsOrderOrItsFolderListIsOld() {
        #expect(basis().answer(now: basis(order: 2), hasFolderList: false) == .startOver)
        // Also if the user opened something else: the rest of what it was to refresh isn't shown yet.
        #expect(basis().answer(now: basis(.folder(3), opened: 2, order: 2), hasFolderList: false) == .startOver)
        // A label that was set meanwhile makes another list of the same folders.
        #expect(basis().answer(now: basis(list: FolderList()), hasFolderList: true) == .startOver)
        #expect(basis().answer(now: basis(list: FolderList()), hasFolderList: false) == .all)
    }

    @Test(arguments: [false, true])
    func thePhotosOfAnotherFolderAreNotShown(hasFolderList: Bool) {
        #expect(basis().answer(now: basis(.folder(3), opened: 2), hasFolderList: hasFolderList) == .withoutPhotos)
        // The same folder, which was opened again meanwhile.
        #expect(basis().answer(now: basis(opened: 2), hasFolderList: hasFolderList) == .withoutPhotos)
        // An opening that failed or was canceled goes back without counting as another one.
        #expect(basis().answer(now: basis(.collection(2)), hasFolderList: hasFolderList) == .withoutPhotos)
        #expect(basis().answer(now: basis(nil), hasFolderList: hasFolderList) == .withoutPhotos)
    }
}

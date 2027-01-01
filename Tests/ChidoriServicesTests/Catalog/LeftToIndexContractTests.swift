// Scenario Outline: What is left to index, in features/indexing/indexing-flow.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// A library whose top folder was listed, with the indexed folder Travel.
private struct LeftLibrary {
    let catalog: CatalogDatabase
    let root: RootFolder
    let travel: Folder

    init(isListed: Bool = true) throws {
        catalog = try CatalogDatabase(path: contractCatalogPath())
        root = try catalog.addRootFolder(AddRootFolderCommand(
            volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
            rootPath: try RelativePath("Library")))
        travel = try catalog.upsertFolder(
            volumeID: root.volumeID, parentID: root.id, path: try RelativePath("Library/Travel"),
            foundBy: .other)
        if isListed {
            _ = try catalog.addSubfolders([ListedSubfolder(path: travel.path, otherName: nil)], to: root.id)
        }
        try finish(.folders([travel.id]))
    }

    var left: LeftToIndex? {
        get throws { try catalog.indexCoverage()?.left }
    }

    func begin(_ scope: IndexScope) throws {
        _ = try catalog.applyIndexScopePlan(
            scope.planRemaining(rootID: root.id, folders: catalog.folders()), scope: scope)
        _ = try #require(try catalog.startNextIndexJob())
    }

    func finish(_ scope: IndexScope) throws {
        try begin(scope)
        for folder in try catalog.folders() where folder.indexState == .indexing {
            _ = try catalog.markFolderIndexed(folderID: folder.id, checkedAt: 1_000)
        }
        _ = try #require(try catalog.completeActiveIndexJob())
    }

    func abandon() throws {
        _ = try catalog.interruptActiveIndexJob()
        _ = try catalog.abandonActiveIndexJob()
    }

    func add(_ name: String) throws -> Folder {
        try catalog.upsertFolder(
            volumeID: root.volumeID, parentID: root.id, path: try RelativePath("Library/" + name),
            foundBy: .other)
    }

    func storePhoto(in folderID: Int64, _ path: String) throws -> MediaItem {
        try catalog.upsertMediaItems([MediaItemDraft(
            volumeID: root.volumeID, folderID: folderID, kind: .photo, path: try RelativePath(path),
            metadata: .photo(try PhotoMetadata()), fileSize: 1, modifiedAt: 1, dateAdded: 1)])
        return try #require(try catalog.mediaItems(inFolder: folderID).first)
    }

    func state(of folder: Int64) throws -> IndexState? { try catalog.folder(id: folder)?.indexState }
}

/// Whether anything is directly in it is known only once it is indexed.
@Test func theTopFolderIsNeverLeftToChoose() throws {
    let library = try LeftLibrary()
    #expect(try library.left == .onlyDirectlyInRoot(name: "Library"))
    // An abandoned job stored a part of it.
    try library.begin(.everything)
    _ = try library.storePhoto(in: library.root.id, "Library/a.jpg")
    try library.abandon()
    #expect(try library.state(of: library.root.id) == .stale)
    #expect(try library.left == .onlyDirectlyInRoot(name: "Library"))
    try library.finish(.everything)
    #expect(try library.left == .nothing)
}

/// Only listing it shows which folders are in it.
@Test func beforeTheTopFolderIsListedFoldersMayBeLeft() throws {
    let library = try LeftLibrary(isListed: false)
    #expect(try library.left == .folders)
    try library.finish(.everything)
    #expect(try library.left == .nothing)
}

/// An abandoned one is `stale` if some of its photos were stored, or else `notIndexed`.
@Test func aFolderThatWasNeverFinishedIsLeftToChoose() throws {
    let library = try LeftLibrary()
    let work = try library.add("Work")
    #expect(try library.left == .folders)
    try library.begin(.folders([work.id]))
    // It waits for the job.
    #expect(try library.left != .folders)
    _ = try library.storePhoto(in: work.id, "Library/Work/w.jpg")
    try library.abandon()
    #expect(try library.state(of: work.id) == .stale)
    #expect(try library.left == .folders)
    _ = try library.catalog.markFolderMissing(folderID: work.id)
    #expect(try library.left == .onlyDirectlyInRoot(name: "Library"))
}

@Test func aFolderWithAProblemIsNotLeftToChoose() throws {
    let library = try LeftLibrary()
    // It may have changed since it was indexed.
    _ = try library.catalog.markFolderStale(folderID: library.travel.id)
    #expect(try library.left == .onlyProblems)
    try library.finish(.folders([library.travel.id]))
    #expect(try library.left == .onlyDirectlyInRoot(name: "Library"))

    let locked = try library.add("Locked")
    try library.begin(.folders([locked.id]))
    _ = try library.catalog.recordFolderFailure(folderID: locked.id, failure: .permissionDenied)
    _ = try library.catalog.completeActiveIndexJob()
    // It would be wrong to say that only the photos in the top folder are left.
    #expect(try library.left == .onlyProblems)
}

/// The top folder itself can have a problem too.
@Test func aTopFolderWithAProblemIsNotCalledIndexed() throws {
    let library = try LeftLibrary()
    try library.begin(.everything)
    _ = try library.catalog.recordFolderFailure(folderID: library.root.id, failure: .timedOut)
    _ = try library.catalog.completeActiveIndexJob()
    #expect(try library.left == .onlyProblems)
    try library.finish(.everything)
    #expect(try library.left == .nothing)
    // It was read completely, but may have changed.
    _ = try library.catalog.markFolderStale(folderID: library.root.id)
    #expect(try library.left == .onlyProblems)
}

@Test func aNewLibraryIsNotIndexed() throws {
    let catalog = try CatalogDatabase(path: contractCatalogPath())
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")))
    #expect(try catalog.indexCoverage()?.left == .folders)
    // No folder is in it.
    _ = try catalog.addSubfolders([], to: root.id)
    #expect(try catalog.indexCoverage()?.left == .onlyDirectlyInRoot(name: "Library"))
}

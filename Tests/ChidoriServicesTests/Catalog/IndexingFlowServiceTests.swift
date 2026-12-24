// Covers features/indexing/indexing-flow.feature.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private func makeRoot(
    _ catalog: CatalogDatabase,
    volume: String = "nas.local",
    share: String = "photos",
    path: String = "Library"
) throws -> RootFolder {
    let identity = try #require(VolumeIdentity(networkServer: volume, share: share))
    return try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath(path))
    )
}

private func seedFolder(
    _ catalog: CatalogDatabase,
    parentID: Int64,
    path: String,
    state: IndexState = .notIndexed
) throws -> Folder {
    let parent = try #require(try catalog.folder(id: parentID))
    let relative = try RelativePath(path)
    let occupied = try catalog.folders().first {
        $0.path.canonicalKey == relative.canonicalKey
    }
    if let occupied {
        return occupied
    }
    return try catalog.upsertFolder(
        volumeID: parent.volumeID,
        parentID: parentID,
        path: relative,
        indexState: state
    )
}

@Test func executeRemainingQueuesOnlyNotIndexedAndStaleFolders() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let indexed = try seedFolder(catalog, parentID: root.id, path: "Library/2024", state: .indexed)
    let stale = try seedFolder(catalog, parentID: root.id, path: "Library/Old", state: .stale)
    let queued = try seedFolder(catalog, parentID: root.id, path: "Library/New")
    let choose = ChooseIndexScope(store: catalog, writer: catalog)

    let plan = try #require(try choose.executeRemaining())
    #expect(plan.coveredFolderIDs == [root.id, indexed.id, stale.id, queued.id])
    #expect(plan.changes == [
        FolderIndexChange(folderID: root.id, from: .notIndexed, to: .indexing),
        FolderIndexChange(folderID: stale.id, from: .stale, to: .indexing),
        FolderIndexChange(folderID: queued.id, from: .notIndexed, to: .indexing),
    ])
    #expect(try catalog.folder(id: indexed.id)?.indexState == .indexed)
    #expect(try catalog.folder(id: stale.id)?.indexState == .indexing)
    #expect(try catalog.folder(id: queued.id)?.indexState == .indexing)
    let job = try #require(try catalog.activeIndexJob())
    #expect(job.status == .queued)
    #expect(job.scope == .everything)

    #expect(try choose.executeRemaining() == nil)
}

@Test func remainingFoldersOfASelectionLeaveTheOthersAlone() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let trip = try seedFolder(catalog, parentID: root.id, path: "Library/Trip", state: .indexed)
    let day = try seedFolder(catalog, parentID: trip.id, path: "Library/Trip/Day")
    let other = try seedFolder(catalog, parentID: root.id, path: "Library/Other")
    let choose = ChooseIndexScope(store: catalog, writer: catalog)

    let plan = try #require(try choose.executeRemaining(.folders([trip.id])))
    #expect(plan.changes.map(\.folderID) == [day.id])
    #expect(try catalog.activeIndexJob()?.scope == .folders([trip.id]))
    #expect(try catalog.folder(id: other.id)?.isChosen == false)
}

@Test func executeRemainingWithoutRootFailsAndWhenCompleteReturnsNil() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let choose = ChooseIndexScope(store: catalog, writer: catalog)
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try choose.executeRemaining()
    }
    _ = try makeRoot(catalog)
    _ = try choose.execute(.everything)
    _ = try catalog.startNextIndexJob()
    let root = try #require(try catalog.rootFolder())
    _ = try catalog.markFolderIndexed(folderID: root.id, checkedAt: 1_000)
    _ = try catalog.completeActiveIndexJob()
    #expect(try choose.executeRemaining() == nil)
}

@Test func chooseSubtreesRegistersAncestorsAndQueuesOnlyTheSelectedSubtree() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)

    let plan = try choose.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/2024/Trip")),
    ])
    let folders = try catalog.folders()
    let year = try #require(folders.first { $0.path.displayPath == "Library/2024" })
    let trip = try #require(folders.first { $0.path.displayPath == "Library/2024/Trip" })
    #expect(year.parentID == root.id)
    #expect(year.indexState == .notIndexed)
    #expect(trip.parentID == year.id)
    #expect(trip.indexState == .indexing)
    #expect(plan.coveredFolderIDs == [trip.id])
    #expect(plan.changes == [
        FolderIndexChange(folderID: trip.id, from: .notIndexed, to: .indexing),
    ])
    let job = try #require(try catalog.activeIndexJob())
    #expect(job.status == .queued)
    let expectedScope = try IndexScope.folders([trip.id])
    #expect(job.scope == expectedScope)
    #expect(try catalog.folder(id: root.id)?.indexState == .notIndexed)
}

@Test func chooseSubtreesValidatesEveryLocationBeforeWriting() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let other = try #require(VolumeIdentity(networkServer: "nas.local", share: "other"))
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)

    #expect(throws: IndexSubtreeError.noFoldersSelected) {
        _ = try choose.execute([])
    }
    #expect(throws: IndexSubtreeError.volumeMismatch) {
        _ = try choose.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/2024")),
            FolderLocation(volumeIdentity: other, relativePath: try RelativePath("Library/Other")),
        ])
    }
    #expect(throws: IndexSubtreeError.notUnderRoot) {
        _ = try choose.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/2024")),
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Elsewhere/Other")),
        ])
    }
    #expect(throws: IndexSubtreeError.notUnderRoot) {
        _ = try choose.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library2/Other")),
        ])
    }
    #expect(try catalog.folders().map(\.id) == [root.id])
    #expect(try catalog.activeIndexJob() == nil)
}

@Test func chooseSubtreesDeduplicatesOverlappingSelectionsAndUsesRootSpelling() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog, path: "Library")
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)

    let plan = try choose.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("library/2024/Trip")),
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/2024")),
    ])
    let folders = try catalog.folders()
    let year = try #require(folders.first { $0.path.displayPath == "Library/2024" })
    let trip = try #require(folders.first { $0.path.displayPath == "Library/2024/Trip" })
    #expect(year.indexState == .indexing)
    #expect(trip.indexState == .indexing)
    #expect(plan.coveredFolderIDs == [year.id, trip.id])
    #expect(try catalog.folder(id: root.id)?.indexState == .notIndexed)
}

@Test func chooseSubtreesLeavesTreeUnchangedWhenAJobIsAlreadyActive() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    _ = try ChooseIndexScope(store: catalog, writer: catalog).execute(.everything)
    let before = try catalog.folders()
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)
    #expect(throws: CatalogError.indexJobAlreadyActive) {
        _ = try choose.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/New/Sub")),
        ])
    }
    #expect(try catalog.folders() == before)
    #expect(try catalog.folder(id: root.id)?.indexState == before[0].indexState)
}

@Test func chooseSubtreesReusesStoredSpellingForExistingAncestorsInAnyOrder() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)
    let first = try choose.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library/Photos")),
    ])
    #expect(first.coveredFolderIDs.count == 1)
    let indexed = try #require(try catalog.folders().first { $0.path.displayPath == "Library/Photos" })
    _ = try catalog.startNextIndexJob()
    _ = try catalog.markFolderIndexed(folderID: indexed.id, checkedAt: 1_000)
    _ = try catalog.completeActiveIndexJob()

    let plan = try choose.execute([
        FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("library/photos/Trip")),
    ])
    let folders = try catalog.folders()
    let photos = try #require(folders.first { $0.path.canonicalKey == indexed.path.canonicalKey })
    let trip = try #require(folders.first { $0.path.displayPath == "Library/Photos/Trip" })
    #expect(photos.path.displayPath == "Library/Photos")
    #expect(trip.parentID == photos.id)
    #expect(plan.coveredFolderIDs == [trip.id])
    #expect(try catalog.folder(id: root.id)?.indexState == .notIndexed)
    let expectedScope = try IndexScope.folders([trip.id])
    #expect(try catalog.activeIndexJob()?.scope == expectedScope)
}

@Test func chooseSubtreesFindsAFolderWhoseNameBeginsWithACombiningMark() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let root = try makeRoot(catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    // As a `Character`, a slash and the accent after it are one, but not the separator.
    let path = try RelativePath("Library/\u{0301}album")

    let plan = try ChooseIndexSubtrees(store: catalog, writer: catalog).execute([
        FolderLocation(volumeIdentity: identity, relativePath: path),
    ])
    let album = try #require(try catalog.folders().first { $0.path == path })
    #expect(album.parentID == root.id)
    #expect(plan.coveredFolderIDs == [album.id])
}

@Test func chooseSubtreesRejectsSelectingTheRootItself() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    _ = try makeRoot(catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let choose = ChooseIndexSubtrees(store: catalog, writer: catalog)
    #expect(throws: IndexSubtreeError.rootFolderSelected) {
        _ = try choose.execute([
            FolderLocation(volumeIdentity: identity, relativePath: try RelativePath("Library")),
        ])
    }
    #expect(try catalog.activeIndexJob() == nil)
}

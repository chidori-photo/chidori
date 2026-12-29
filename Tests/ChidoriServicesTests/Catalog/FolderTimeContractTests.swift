// Covers what the catalog keeps for features/app/changed-folders.feature, in both catalogs.
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// Whatever makes a folder another one than indexed has the next check list it.
@Test(arguments: CatalogKind.allCases)
func aFolderKeepsItsTimeOnlyWhileItIsIndexed(kind: CatalogKind) throws {
    let catalog = try kind.make()
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")))
    func time(_ change: (Folder) throws -> Void) throws -> Int64? {
        let name = "F\(try catalog.folders().count)"
        let folder = try catalog.seedFolder(parentID: root.id, path: "Library/" + name, indexState: .indexed)
        let checked = try catalog.recordFolderCheck(folderID: folder.id, checkedAt: 5_000, listedModifiedAt: 4_000)
        #expect(checked.listedModifiedAt == 4_000 && checked.lastCheckedAt == 5_000)
        try change(checked)
        return try #require(try catalog.folder(id: folder.id)).listedModifiedAt
    }
    #expect(try time { _ in } == 4_000)
    #expect(try time { _ = try catalog.recordFolderCheck(folderID: $0.id, checkedAt: 6_000, listedModifiedAt: nil) } == nil)
    #expect(try time { _ = try catalog.markFolderStale(folderID: $0.id) } == nil)
    #expect(try time { _ = try catalog.markFolderMissing(folderID: $0.id) } == nil)
    // It is indexed again, and still has to be listed.
    #expect(try time {
        _ = try catalog.markFolderStale(folderID: $0.id)
        _ = try catalog.recordFolderCheck(folderID: $0.id, checkedAt: 6_000, listedModifiedAt: nil)
    } == nil)
    // A stale folder that is listed can have one at once.
    #expect(try time {
        _ = try catalog.markFolderStale(folderID: $0.id)
        _ = try catalog.recordFolderCheck(folderID: $0.id, checkedAt: 6_000, listedModifiedAt: 5_000)
    } == 5_000)
}

@Test(arguments: CatalogKind.allCases)
func theCatalogKnowsWhenTheLastCompleteCheckEnded(kind: CatalogKind) throws {
    let catalog = try kind.make()
    let root = try catalog.addRootFolder(AddRootFolderCommand(
        volumeIdentity: try #require(VolumeIdentity(networkServer: "nas.local", share: "photos")),
        rootPath: try RelativePath("Library")))
    #expect(try catalog.lastCompleteRescanAt(volumeID: root.volumeID) == nil)
    try catalog.recordScheduledRescan(volumeID: root.volumeID, at: 5, isComplete: true)
    // By the catalog's own clock, which the test can't choose.
    let time = try #require(try catalog.lastCompleteRescanAt(volumeID: root.volumeID))
    try catalog.recordScheduledRescan(volumeID: root.volumeID, at: 9, isComplete: false)
    #expect(try catalog.lastCompleteRescanAt(volumeID: root.volumeID) == time)
    #expect(try catalog.lastScheduledRescanAt(volumeID: root.volumeID) == 9)
}

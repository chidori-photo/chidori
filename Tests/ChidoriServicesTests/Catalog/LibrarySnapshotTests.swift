import Testing
import ChidoriDomain
import ChidoriServices
import TestSupport
@testable import ChidoriPersistence

@Test func librarySnapshotWithoutRootHasNoCoverageOrVolumeStatus() async throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let snapshot = try await GetLibrarySnapshot(
        store: catalog,
        mountResolver: FakeMountResolver(path: "/Volumes/Test")
    ).execute()
    #expect(snapshot == LibrarySnapshot(rootFolder: nil, coverage: nil, volumeStatus: nil))
}

@Test func librarySnapshotReportsRootCoverageAndVolumeAvailability() async throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try AddRootFolder(store: catalog, writer: catalog).execute(
        AddRootFolderCommand(volumeIdentity: identity, rootPath: try RelativePath("Library"))
    )

    let mounted = try await GetLibrarySnapshot(
        store: catalog,
        mountResolver: FakeMountResolver(path: "/Volumes/Test")
    ).execute()
    #expect(mounted.rootFolder == root)
    #expect(mounted.coverage?.rootID == root.id)
    #expect(mounted.coverage?.indexedFolderCount == 0)
    #expect(mounted.coverage?.notIndexedFolderCount == 1)
    #expect(mounted.coverage?.activeJob == nil)
    #expect(mounted.volumeStatus?.volumeID == root.volumeID)
    #expect(mounted.volumeStatus?.identity == identity)
    #expect(mounted.volumeStatus?.availability == .available)

    let unmounted = try await GetLibrarySnapshot(
        store: catalog,
        mountResolver: FakeMountResolver(path: nil)
    ).execute()
    #expect(unmounted.rootFolder == root)
    #expect(unmounted.volumeStatus?.availability == .unavailable)
}

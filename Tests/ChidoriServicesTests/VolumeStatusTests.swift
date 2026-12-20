import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private struct StubMountResolver: VolumeMountResolver {
    let path: String?

    func mountPath(for volume: Volume) -> String? {
        path
    }
}

private func addRoot(
    to database: CatalogDatabase
) throws -> (RootFolder, VolumeIdentity) {
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: identity,
            rootPath: try RelativePath("Library")
        )
    )
    return (root, identity)
}

@Test func volumeStatusReportsAvailableWhenMountPathResolves() throws {
    let database = try CatalogDatabase(path: ":memory:")
    let (root, identity) = try addRoot(to: database)
    let status = try GetVolumeStatus(
        store: database,
        mountResolver: StubMountResolver(path: "/Volumes/Share")
    ).execute()
    #expect(status.volumeID == root.volumeID)
    #expect(status.identity == identity)
    #expect(status.availability == .available)
}

@Test func volumeStatusReportsUnavailableForMissingOrEmptyMountPath() throws {
    let database = try CatalogDatabase(path: ":memory:")
    _ = try addRoot(to: database)
    let missing = try GetVolumeStatus(
        store: database,
        mountResolver: StubMountResolver(path: nil)
    ).execute()
    #expect(missing.availability == .unavailable)

    let empty = try GetVolumeStatus(
        store: database,
        mountResolver: StubMountResolver(path: "")
    ).execute()
    #expect(empty.availability == .unavailable)
}

@Test func volumeStatusRequiresRootFolder() throws {
    let database = try CatalogDatabase(path: ":memory:")
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try GetVolumeStatus(
            store: database,
            mountResolver: StubMountResolver(path: "/Volumes/Share")
        ).execute()
    }
}

private struct MissingVolumeStore: CatalogStore {
    func rootFolder() throws -> RootFolder? {
        RootFolder(
            id: 1,
            volumeID: 99,
            path: try RelativePath("Library"),
            indexState: .notIndexed
        )
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        nil
    }

    func volume(id: Int64) throws -> Volume? {
        nil
    }

    func folder(id: Int64) throws -> Folder? {
        nil
    }

    func folders() throws -> [Folder] {
        []
    }

    func folderIndexStateCounts() throws -> [IndexState: Int] {
        [:]
    }

    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        []
    }

    func activeIndexJob() throws -> IndexJob? {
        nil
    }
}

@Test func volumeStatusMapsMissingStoredVolumeToInvalidStoredData() {
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetVolumeStatus(
            store: MissingVolumeStore(),
            mountResolver: StubMountResolver(path: "/Volumes/Share")
        ).execute()
    }
}

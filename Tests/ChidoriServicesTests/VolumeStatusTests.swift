import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

private final class RecordingMountResolver: VolumeMountResolver, @unchecked Sendable {
    private let lock = NSLock()
    private let path: String?
    private var requestedVolumeIDs: [Int64] = []

    init(path: String?) {
        self.path = path
    }

    func mountPath(for volume: Volume) -> String? {
        lock.lock()
        requestedVolumeIDs.append(volume.id)
        lock.unlock()
        return path
    }

    var requestedIDs: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return requestedVolumeIDs
    }
}

private func addRoot(
    to database: CatalogDatabase
) throws -> (RootFolder, VolumeIdentity) {
    let input = try #require(VolumeIdentity(networkServer: "NAS.LOCAL", share: "Photos"))
    let root = try database.addRootFolder(
        AddRootFolderCommand(
            volumeIdentity: input,
            rootPath: try RelativePath("Library")
        )
    )
    return (root, input)
}

@Test func volumeStatusReportsAvailableWhenMountPathResolves() throws {
    let database = try CatalogDatabase(path: ":memory:")
    let (root, identity) = try addRoot(to: database)
    let resolver = RecordingMountResolver(path: "/Volumes/Share")
    let status = try GetVolumeStatus(store: database, mountResolver: resolver).execute()
    #expect(status.volumeID == root.volumeID)
    #expect(status.identity == identity)
    #expect(status.identity.canonicalKey == "nas.local/photos")
    #expect(status.availability == .available)
    #expect(resolver.requestedIDs == [root.volumeID])
}

@Test func volumeStatusReportsUnavailableForUnusableMountPaths() throws {
    let database = try CatalogDatabase(path: ":memory:")
    let (root, identity) = try addRoot(to: database)
    for path in [nil, "", "   ", "Volumes/Share"] as [String?] {
        let resolver = RecordingMountResolver(path: path)
        let status = try GetVolumeStatus(store: database, mountResolver: resolver).execute()
        #expect(status.volumeID == root.volumeID)
        #expect(status.identity == identity)
        #expect(status.availability == .unavailable)
        #expect(resolver.requestedIDs == [root.volumeID])
    }
}

@Test func volumeStatusRequiresRootFolder() throws {
    let database = try CatalogDatabase(path: ":memory:")
    #expect(throws: CatalogError.rootFolderNotFound) {
        _ = try GetVolumeStatus(
            store: database,
            mountResolver: RecordingMountResolver(path: "/Volumes/Share")
        ).execute()
    }
}

private final class MissingVolumeStore: CatalogStore, @unchecked Sendable {
    private let lock = NSLock()
    private var requestedVolumeIDs: [Int64] = []

    func rootFolder() throws -> RootFolder? {
        RootFolder(
            id: 7,
            volumeID: 99,
            path: try RelativePath("Library"),
            indexState: .notIndexed
        )
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        nil
    }

    func volume(id: Int64) throws -> Volume? {
        lock.lock()
        requestedVolumeIDs.append(id)
        lock.unlock()
        return nil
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

    var requestedIDs: [Int64] {
        lock.lock()
        defer { lock.unlock() }
        return requestedVolumeIDs
    }
}

@Test func volumeStatusMapsMissingStoredVolumeToInvalidStoredData() {
    let store = MissingVolumeStore()
    #expect(throws: CatalogError.invalidStoredData) {
        _ = try GetVolumeStatus(
            store: store,
            mountResolver: RecordingMountResolver(path: "/Volumes/Share")
        ).execute()
    }
    #expect(store.requestedIDs == [99])
}

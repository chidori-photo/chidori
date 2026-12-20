import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

// Test-only fake: single-threaded use in tests; the real adapter uses GRDB's
// serialized DatabaseQueue and the future CatalogWriter actor.
final class FakeCatalog: CatalogStore, CatalogWriter, @unchecked Sendable {
    private var root: RootFolder?
    private var volumes: [VolumeIdentity: Volume] = [:]
    private var nextVolumeID: Int64 = 1

    func rootFolder() throws -> RootFolder? {
        root
    }

    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        volumes[identity]
    }

    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder {
        throw CatalogError.storageFailure
    }
}

private func makeCommand(
    server: String = "NAS.LOCAL",
    share: String = "Photos",
    path: String = "Library"
) throws -> AddRootFolderCommand {
    let identity = try #require(VolumeIdentity(networkServer: server, share: share))
    let rootPath = try RelativePath(path)
    return AddRootFolderCommand(volumeIdentity: identity, rootPath: rootPath)
}

private func assertCatalogContract(_ catalog: any CatalogStore & CatalogWriter) throws {
    #expect(try catalog.rootFolder() == nil)
    let command = try makeCommand()
    #expect(try catalog.volume(matching: command.volumeIdentity) == nil)

    let root = try catalog.addRootFolder(command)
    #expect(root.id == 1)
    #expect(root.volumeID > 0)
    #expect(root.path == command.rootPath)
    #expect(root.indexState == .notIndexed)
    #expect(root.displayName == "Library")
    #expect(try catalog.rootFolder() == root)

    let volume = try #require(try catalog.volume(matching: command.volumeIdentity))
    #expect(volume.id == root.volumeID)
    #expect(volume.identity == command.volumeIdentity)

    let variant = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    #expect(try catalog.volume(matching: variant) == volume)

    #expect(throws: CatalogError.rootFolderAlreadyExists) {
        _ = try catalog.addRootFolder(try makeCommand(server: "other.local", share: "Other", path: "Other"))
    }
    #expect(try catalog.rootFolder() == root)
}

@Test func fakeCatalogSatisfiesContract() throws {
    try assertCatalogContract(FakeCatalog())
}

@Test func grdbCatalogSatisfiesContract() throws {
    try assertCatalogContract(try CatalogDatabase(path: ":memory:"))
}

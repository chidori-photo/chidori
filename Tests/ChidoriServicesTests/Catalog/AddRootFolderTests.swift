import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

@Test func addRootFolderUseCaseCreatesRootFolder() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let useCase = AddRootFolder(store: catalog, writer: catalog)
    let identity = try #require(VolumeIdentity(networkServer: "NAS.LOCAL", share: "Photos"))
    let command = AddRootFolderCommand(
        volumeIdentity: identity,
        rootPath: try RelativePath("Photos/2024")
    )

    let root = try useCase.execute(command)
    #expect(root.displayName == "2024")
    #expect(root.indexState == .notIndexed)
    #expect(try catalog.rootFolder() == root)
}

@Test func addRootFolderUseCaseRejectsSecondRoot() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let useCase = AddRootFolder(store: catalog, writer: catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let command = AddRootFolderCommand(
        volumeIdentity: identity,
        rootPath: try RelativePath("Library")
    )
    _ = try useCase.execute(command)

    #expect(throws: CatalogError.rootFolderAlreadyExists) {
        _ = try useCase.execute(command)
    }
}

@Test func grdbBackedAddRootFolderUseCaseCreatesRootFolder() throws {
    let catalog = try CatalogDatabase(path: ":memory:")
    let useCase = AddRootFolder(store: catalog, writer: catalog)
    let identity = try #require(VolumeIdentity(networkServer: "nas.local", share: "photos"))
    let command = AddRootFolderCommand(
        volumeIdentity: identity,
        rootPath: try RelativePath("Library")
    )

    let root = try useCase.execute(command)
    #expect(root.id == 1)
    #expect(try catalog.rootFolder() == root)
}

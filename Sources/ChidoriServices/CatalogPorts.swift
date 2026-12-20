// Stub entry points for the catalog ports; implementation follows failing tests.

import ChidoriDomain

public protocol CatalogStore: Sendable {
    func rootFolder() throws -> RootFolder?
    func volume(matching identity: VolumeIdentity) throws -> Volume?
}

public protocol CatalogWriter: Sendable {
    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder
}

public struct AddRootFolderCommand: Hashable, Sendable {
    public let volumeIdentity: VolumeIdentity
    public let rootPath: RelativePath

    public init(volumeIdentity: VolumeIdentity, rootPath: RelativePath) {
        self.volumeIdentity = volumeIdentity
        self.rootPath = rootPath
    }
}

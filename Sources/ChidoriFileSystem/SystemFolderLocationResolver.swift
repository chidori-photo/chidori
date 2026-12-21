import ChidoriDomain
import ChidoriServices

/// Resolves a selected folder path against macOS mounted volumes.
public struct SystemFolderLocationResolver: FolderLocationResolver, Sendable {
    private let mountedVolumesProvider: @Sendable () -> [SystemVolumeMountResolver.MountedVolumeInfo]

    public init() {
        self.mountedVolumesProvider = { SystemVolumeMountResolver.systemMountedVolumes() }
    }

    init(
        mountedVolumes: @escaping @Sendable () -> [SystemVolumeMountResolver.MountedVolumeInfo]
    ) {
        self.mountedVolumesProvider = mountedVolumes
    }

    public func location(forFolderAtPath path: String) throws -> FolderLocation {
        throw FolderLocationError.volumeNotMounted
    }
}

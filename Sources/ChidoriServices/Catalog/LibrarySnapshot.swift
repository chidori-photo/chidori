import ChidoriDomain

/// One read of the catalog's root folder, coverage and root-volume status.
public struct LibrarySnapshot: Equatable, Sendable {
    public let rootFolder: RootFolder?
    public let coverage: IndexCoverage?
    public let volumeStatus: VolumeStatus?

    public init(
        rootFolder: RootFolder?,
        coverage: IndexCoverage?,
        volumeStatus: VolumeStatus?
    ) {
        self.rootFolder = rootFolder
        self.coverage = coverage
        self.volumeStatus = volumeStatus
    }
}

/// Use case that loads the shell's root, coverage and volume status together.
public struct GetLibrarySnapshot: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver

    public init(store: any CatalogStore, mountResolver: any VolumeMountResolver) {
        self.store = store
        self.mountResolver = mountResolver
    }

    public func execute() throws -> LibrarySnapshot {
        guard let rootFolder = try store.rootFolder() else {
            return LibrarySnapshot(rootFolder: nil, coverage: nil, volumeStatus: nil)
        }
        let coverage = try GetIndexCoverage(store: store).execute()
        let volumeStatus = try GetVolumeStatus(
            store: store,
            mountResolver: mountResolver
        ).execute()
        return LibrarySnapshot(
            rootFolder: rootFolder,
            coverage: coverage,
            volumeStatus: volumeStatus
        )
    }
}

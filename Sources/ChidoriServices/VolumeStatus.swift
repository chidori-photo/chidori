import ChidoriDomain

/// Whether the catalog's root volume currently has a resolved mount path.
public enum VolumeAvailability: Equatable, Sendable {
    case available
    case unavailable
}

/// Status of the catalog's root volume as reported by the mount resolver.
public struct VolumeStatus: Equatable, Sendable {
    public let volumeID: Int64
    public let identity: VolumeIdentity
    public let availability: VolumeAvailability

    public init(volumeID: Int64, identity: VolumeIdentity, availability: VolumeAvailability) {
        self.volumeID = volumeID
        self.identity = identity
        self.availability = availability
    }
}

/// Use case: report whether the catalog's root volume is currently mounted.
public struct GetVolumeStatus: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver

    public init(store: any CatalogStore, mountResolver: any VolumeMountResolver) {
        self.store = store
        self.mountResolver = mountResolver
    }

    /// Returns the root volume's normalized identity and current availability.
    /// - Throws: `CatalogError.rootFolderNotFound` without a root,
    ///   `CatalogError.invalidStoredData` when the root's volume row is missing,
    ///   or a storage error from the adapter.
    public func execute() throws -> VolumeStatus {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        guard let volume = try store.volume(id: root.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        guard let mountPath = mountResolver.mountPath(for: volume),
              !mountPath.isEmpty else {
            return VolumeStatus(
                volumeID: volume.id,
                identity: volume.identity,
                availability: .unavailable
            )
        }
        return VolumeStatus(
            volumeID: volume.id,
            identity: volume.identity,
            availability: .available
        )
    }
}

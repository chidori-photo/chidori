import ChidoriDomain

// Stub entry points for volume status; implementation follows failing tests.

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

    public func execute() throws -> VolumeStatus {
        throw CatalogError.storageFailure
    }
}

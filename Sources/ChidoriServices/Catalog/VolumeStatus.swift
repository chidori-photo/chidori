import ChidoriDomain

/// Whether the catalog's root volume currently resolves to an absolute mount path.
public enum VolumeAvailability: Equatable, Sendable {
    case available
    case unavailable
}

/// Shared validation for a mount path returned by a `VolumeMountResolver`.
///
/// A usable mount path must be absolute; empty, whitespace-only and relative
/// strings are treated as unmounted so status and indexing agree on what
/// "available" means.
enum VolumeMountPath {
    static func resolve(
        _ volume: Volume,
        using resolver: any VolumeMountResolver
    ) -> String? {
        guard let raw = resolver.mountPath(for: volume), isUsable(raw) else {
            return nil
        }
        return raw
    }

    static func isUsable(_ path: String) -> Bool {
        path.unicodeScalars.first == Unicode.Scalar("/")
    }

    /// Joins a validated absolute mount path and a cataloged relative path
    /// without URL normalization, so NFC/NFD spelling survives.
    static func absolutePath(mountPath: String, relative: RelativePath) -> String {
        let scalars = Array(mountPath.unicodeScalars)
        var count = scalars.count
        while count > 1 && scalars[count - 1] == "/" {
            count -= 1
        }
        var base = ""
        for scalar in scalars[..<count] {
            base.unicodeScalars.append(scalar)
        }
        if base == "/" {
            return "/" + relative.displayPath
        }
        return base + "/" + relative.displayPath
    }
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

/// Use case: report whether the catalog's root volume currently resolves to
/// an absolute mount path.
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
        let availability: VolumeAvailability = VolumeMountPath.resolve(
            volume,
            using: mountResolver
        ) == nil ? .unavailable : .available
        return VolumeStatus(
            volumeID: volume.id,
            identity: volume.identity,
            availability: availability
        )
    }
}

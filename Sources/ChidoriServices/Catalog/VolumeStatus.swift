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

/// Looks up the mount path for the app's status display, which must stay usable
/// while the NAS is stalled.
///
/// The library is refreshed several times a second while indexing, and pausing
/// or opening folders waits for such a refresh. So a lookup that doesn't answer
/// quickly is given up, and the last answer counts instead. That is safe,
/// because only the connection check decides that a volume is disconnected
/// (decision 0016).
///
/// An `actor` so that overlapping refreshes can share the last answer.
actor MountPathLookup {
    /// One lookup at a time, with a thread of its own. If it gets stuck, later
    /// ones wait for it instead of using up more threads. Indexing has its own
    /// reader, so its blocked reads don't hold up this one.
    private let reader: NASReader
    /// Without a last answer, waiting a little longer is better than showing a
    /// slow volume as unavailable. With the limit below, that is 5 seconds.
    private static let maxAttempts = 10
    private var lastPath: (volume: Volume, path: String)?

    init(reader: NASReader = NASReader(
        maxReads: 1,
        maxThreads: 1,
        timeLimit: .milliseconds(500)
    )) {
        self.reader = reader
    }

    func mountPath(
        for volume: Volume,
        using resolver: any VolumeMountResolver
    ) async throws -> String? {
        for _ in 0..<Self.maxAttempts {
            do {
                let path = try await reader.read {
                    VolumeMountPath.resolve(volume, using: resolver)
                }
                lastPath = path.map { (volume, $0) }
                return path
            } catch NASReadError.timedOut {
                if let lastPath, lastPath.volume == volume {
                    return lastPath.path
                }
            }
        }
        return nil
    }
}

/// Use case: report whether the catalog's root volume currently resolves to
/// an absolute mount path.
public struct GetVolumeStatus: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver
    private let lookup: MountPathLookup

    public init(store: any CatalogStore, mountResolver: any VolumeMountResolver) {
        self.init(store: store, mountResolver: mountResolver, lookup: MountPathLookup())
    }

    init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver,
        lookup: MountPathLookup
    ) {
        self.store = store
        self.mountResolver = mountResolver
        self.lookup = lookup
    }

    /// Returns the root volume's normalized identity and current availability.
    /// - Throws: `CatalogError.rootFolderNotFound` without a root,
    ///   `CatalogError.invalidStoredData` when the root's volume row is missing,
    ///   or a storage error from the adapter.
    public func execute() async throws -> VolumeStatus {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        guard let volume = try store.volume(id: root.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        let mountPath = try await lookup.mountPath(for: volume, using: mountResolver)
        let availability: VolumeAvailability = mountPath == nil ? .unavailable : .available
        return VolumeStatus(
            volumeID: volume.id,
            identity: volume.identity,
            availability: availability
        )
    }
}

import Dispatch
import ChidoriDomain

/// Whether the catalog's root volume currently resolves to an absolute mount path.
public enum VolumeAvailability: Equatable, Sendable {
    case available
    case unavailable
    /// The NAS doesn't answer: nobody knows yet whether the volume is mounted, or it is.
    case noAnswer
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

/// Looks up the mount path of the catalog's root volume for the app's status
/// display and for thumbnails, which must stay usable while the NAS is stalled.
///
/// The library is refreshed several times a second while indexing, and pausing
/// or opening folders waits for such a refresh. So a refresh doesn't wait long
/// for a slow lookup and uses the last known path instead. That is safe,
/// because only the connection check decides that a volume is disconnected
/// (decision 0016).
///
/// The lookup itself goes on. Later refreshes wait for the same one, and its
/// answer counts however late it comes.
///
/// An `actor` so that overlapping refreshes can share the lookup.
actor MountPathLookup {
    /// How long a refresh waits if there is a last known path.
    static let shortWait = DispatchTimeInterval.milliseconds(500)
    /// How long it waits otherwise, because a slow volume would be shown as
    /// not answering.
    static let longWait = DispatchTimeInterval.seconds(5)

    /// Gives the lookup a thread of its own, without a time limit. Indexing has
    /// another reader, so its blocked reads don't hold up this one.
    private let reader = NASReader(maxReads: 1, maxThreads: 1, afterTimeLimit: { _ in })
    private let waitWithoutPath: DispatchTimeInterval
    private let after: Timer
    private var lastPath: String?
    /// What the last lookup that ended has found, or that none has.
    private(set) var lastAvailability = VolumeAvailability.noAnswer
    private(set) var isLookingUp = false
    private var lastWaiterID = 0
    // Suspended callers. Each is resumed once: whoever removes it resumes it.
    private(set) var waiters: [Int: CheckedContinuation<String?, any Error>] = [:]

    /// Runs a closure once a wait is over; tests decide when that is.
    typealias Timer = @Sendable (DispatchTimeInterval, @escaping @Sendable () -> Void) -> Void
    static let dispatchTimer: Timer = {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + $0, execute: $1)
    }

    init(
        waitWithoutPath: DispatchTimeInterval = MountPathLookup.longWait,
        after: @escaping Timer = MountPathLookup.dispatchTimer
    ) {
        self.waitWithoutPath = waitWithoutPath
        self.after = after
    }

    /// The mount path, or nil if the volume isn't mounted or a slow lookup doesn't
    /// tell in time and no path is known.
    func mountPath(for volume: Volume, using resolver: any VolumeMountResolver) async -> String? {
        try? await findMountPath(for: volume, using: resolver)
    }

    /// Like `mountPath`, but nil only means that the volume isn't mounted. Throws
    /// `NASReadError.timedOut` if a slow lookup doesn't tell in time and no path is known.
    func findMountPath(
        for volume: Volume, using resolver: any VolumeMountResolver
    ) async throws -> String? {
        startLookup(for: volume, using: resolver)
        return try await nextAnswer(within: lastPath == nil ? waitWithoutPath : Self.shortWait)
    }

    /// The mount path after something may have changed, or nil if the volume isn't mounted.
    /// Waits for the answer, however long it takes.
    ///
    /// A lookup that is running may have looked before the change, so the one after it counts.
    func findMountPathAgain(for volume: Volume, using resolver: any VolumeMountResolver) async -> String? {
        if isLookingUp {
            _ = try? await nextAnswer()
        }
        startLookup(for: volume, using: resolver)
        return try? await nextAnswer()
    }

    /// Does nothing while a lookup is running.
    private func startLookup(for volume: Volume, using resolver: any VolumeMountResolver) {
        guard !isLookingUp else {
            return
        }
        isLookingUp = true
        // A task of its own, so that no caller can cancel the lookup.
        Task {
            let path = try? await reader.read {
                VolumeMountPath.resolve(volume, using: resolver)
            }
            finishLookup(path)
        }
    }

    /// Waits for the lookup that is running. Only with a `limit`, it can give up
    /// (`stopWaiting`).
    private func nextAnswer(within limit: DispatchTimeInterval? = nil) async throws -> String? {
        lastWaiterID += 1
        let id = lastWaiterID
        return try await withCheckedThrowingContinuation { continuation in
            waiters[id] = continuation
            if let limit {
                after(limit) {
                    Task { await self.stopWaiting(id) }
                }
            }
        }
    }

    private func finishLookup(_ path: String?) {
        isLookingUp = false
        lastAvailability = path == nil ? .unavailable : .available
        lastPath = path
        for waiter in waiters.values {
            waiter.resume(returning: path)
        }
        waiters.removeAll()
    }

    private func stopWaiting(_ id: Int) {
        let waiter = waiters.removeValue(forKey: id)
        if let lastPath {
            waiter?.resume(returning: lastPath)
        } else {
            waiter?.resume(throwing: NASReadError.timedOut)
        }
    }
}

/// Use case: report whether the catalog's root volume currently resolves to
/// an absolute mount path.
public struct GetVolumeStatus: Sendable {
    private let store: any CatalogLookup
    private let mountResolver: any VolumeMountResolver
    private let lookup: MountPathLookup

    public init(store: any CatalogLookup, mountResolver: any VolumeMountResolver) {
        self.init(store: store, mountResolver: mountResolver, lookup: MountPathLookup())
    }

    init(
        store: any CatalogLookup,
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
        let (_, volume) = try rootFolderAndVolume()
        let availability: VolumeAvailability
        do {
            availability = Self.availability(at: try await lookup.findMountPath(for: volume, using: mountResolver))
        } catch NASReadError.timedOut {
            // What was last found holds while a lookup is slow, also if that came just now.
            availability = await lookup.lastAvailability
        }
        return VolumeStatus(volumeID: volume.id, identity: volume.identity, availability: availability)
    }

    /// Looks for the root volume after something may have changed. Unlike `execute()`, it
    /// waits for the answer, however long that takes, because nothing may happen later that
    /// would make anyone ask again. Throws the same errors.
    public func lookAgain() async throws -> VolumeAvailability {
        let (_, volume) = try rootFolderAndVolume()
        return Self.availability(at: await lookup.findMountPathAgain(for: volume, using: mountResolver))
    }

    private static func availability(at mountPath: String?) -> VolumeAvailability {
        mountPath == nil ? .unavailable : .available
    }

    /// Returns the root folder's absolute path, or nil while its volume isn't
    /// mounted. Throws the same errors as `execute()`, and `NASReadError.timedOut` if a
    /// slow lookup doesn't tell in time, because then nobody knows whether it is mounted.
    public func rootFolderPath() async throws -> String? {
        let (root, volume) = try rootFolderAndVolume()
        return try await lookup.findMountPath(for: volume, using: mountResolver).map {
            VolumeMountPath.absolutePath(mountPath: $0, relative: root.path)
        }
    }

    private func rootFolderAndVolume() throws -> (RootFolder, Volume) {
        guard let root = try store.rootFolder() else {
            throw CatalogError.rootFolderNotFound
        }
        guard let volume = try store.volume(id: root.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        return (root, volume)
    }
}

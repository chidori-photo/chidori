import Foundation
import ChidoriDomain
import ChidoriServices

/// A volume that is mounted while `mountResolver` finds it. Tests can also
/// mount it again, or choose how reads of known files end. A read says what the
/// test set for its path, or for all paths without their own result.
public final class FakeVolumeConnection: VolumeConnection, @unchecked Sendable {
    private let mountResolver: any VolumeMountResolver
    private let lock = NSLock()
    private var sessionID: UInt64 = 1
    private var defaultResult = UncachedReadResult.succeeded
    private var results: [String: UncachedReadResult] = [:]
    private var paths: [String] = []
    private var beforeMountLookup: (@Sendable () -> Void)?
    private var beforeRead: (@Sendable () -> Void)?

    public init(mountResolver: any VolumeMountResolver) {
        self.mountResolver = mountResolver
    }

    /// The files read by connection checks so far.
    public var readPaths: [String] { lock.withLock { paths } }

    /// Runs `action` at the start of every mount lookup, for example to block it.
    public func setBeforeMountLookup(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeMountLookup = action }
    }

    /// Runs `action` at the start of every read of a known file.
    public func setBeforeRead(_ action: @escaping @Sendable () -> Void) {
        lock.withLock { beforeRead = action }
    }

    /// Gives the volume a new mount, as after a disconnect that is over.
    public func remount() {
        lock.withLock { sessionID += 1 }
    }

    /// Sets how reads end, for one path or for all paths without their own result.
    public func setResult(_ result: UncachedReadResult, atPath path: String? = nil) {
        lock.withLock {
            if let path {
                results[path] = result
            } else {
                defaultResult = result
            }
        }
    }

    public func currentMount(of volume: Volume) -> VolumeMount? {
        lock.withLock { beforeMountLookup }?()
        return mountResolver.mountPath(for: volume).map { path in
            VolumeMount(path: path, sessionID: lock.withLock { sessionID })
        }
    }

    public func readFirstBytes(atPath path: String) -> UncachedReadResult {
        lock.withLock { beforeRead }?()
        return lock.withLock {
            paths.append(path)
            return results[path] ?? defaultResult
        }
    }
}

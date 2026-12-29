import Synchronization
import ChidoriDomain
import ChidoriServices

/// Finds a volume at the path that the test sets, or not at all while that is nil.
public final class FakeMountResolver: VolumeMountResolver {
    private struct State {
        var path: String?
        var beforeLookup: (@Sendable () -> Void)?
        var lookups: [Int64] = []
    }

    private let state: Mutex<State>
    private let identity: VolumeIdentity?

    /// - Parameter identity: The only volume it finds. Without one, it takes every volume for the
    ///   one at `path`.
    /// - Parameter beforeLookup: Runs at the start of every lookup, for example to block it.
    public init(path: String?, of identity: VolumeIdentity? = nil, beforeLookup: (@Sendable () -> Void)? = nil) {
        state = Mutex(State(path: path, beforeLookup: beforeLookup))
        self.identity = identity
    }

    /// The IDs of the volumes that it was asked for so far, also if it didn't find them.
    public var lookups: [Int64] { state.withLock { $0.lookups } }

    public func setPath(_ path: String?) {
        state.withLock { $0.path = path }
    }

    public func setBeforeLookup(_ action: (@Sendable () -> Void)?) {
        state.withLock { $0.beforeLookup = action }
    }

    public func mountPath(for volume: Volume) -> String? {
        let before = state.withLock {
            $0.lookups.append(volume.id)
            return $0.beforeLookup
        }
        // Not while the lock is held, because it may wait for the test.
        before?()
        if let identity, identity.canonicalKey != volume.identity.canonicalKey {
            return nil
        }
        return state.withLock { $0.path }
    }
}

import Dispatch
import Synchronization

/// Knows whether the user waits for something from the NAS: a thumbnail in view, or the photo
/// that Loupe view shows. What is only loaded ahead doesn't count.
///
/// Work in the background makes way meanwhile (`NASReader.init(makesWayFor:)`), because all
/// reads share one connection (decision 0016). It never asks what exactly is being waited for.
///
/// `Mutex` is a lock around a value, so views, services and the threads of `NASReader` can all
/// use this at once.
public final class UserWaits: Sendable {
    private struct State {
        var current: Set<ObjectIdentifier> = []
        var listeners: [@Sendable () -> Void] = []
    }

    /// Something the user may be waiting for. Say so with `isWaiting`, and that it is over
    /// in a `defer`, so that no error or cancellation can leave it behind.
    public final class Wait: Sendable {
        private let waits: UserWaits

        fileprivate init(_ waits: UserWaits) {
            self.waits = waits
        }

        func set(isWaiting: Bool) {
            waits.set(ObjectIdentifier(self), isWaiting: isWaiting)
        }
    }

    private let state = Mutex(State())
    private let queue: DispatchQueue
    /// Runs a closure once a read has made way for as long as one ever has to.
    let afterLongestDelay: @Sendable (@escaping @Sendable () -> Void) -> Void

    /// - Parameters:
    ///   - longestDelay: How long a read in the background makes way at most. Two
    ///     seconds are enough for a full window (docs/benchmarks/waiting-thumbnails.md).
    ///   - gracePeriod: How long the user may still count as waiting after the last wait.
    public convenience init(
        longestDelay: DispatchTimeInterval = .seconds(2),
        gracePeriod: DispatchTimeInterval = .milliseconds(200)
    ) {
        let queue = DispatchQueue(label: "chidori.user-waits", qos: .userInitiated)
        self.init(queue: queue) { action in
            queue.asyncAfter(deadline: .now() + longestDelay, execute: action)
        }
    }

    /// Internal test hook: a test decides when the longest delay and the grace period are over.
    /// Without the latter, there is none.
    init(
        queue: DispatchQueue = DispatchQueue(label: "chidori.user-waits", qos: .userInitiated),
        afterLongestDelay: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
        afterGracePeriod: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
    ) {
        self.queue = queue
        self.afterLongestDelay = afterLongestDelay
    }

    public var isWaiting: Bool { state.withLock { !$0.current.isEmpty } }

    /// Returns a wait that doesn't count yet.
    func makeWait() -> Wait { Wait(self) }

    /// Runs `action` whenever the user stops waiting. Not on the thread that says so, which can
    /// be the main thread.
    func whenOver(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.listeners.append(action) }
    }

    private func set(_ wait: ObjectIdentifier, isWaiting: Bool) {
        let listeners = state.withLock { state -> [@Sendable () -> Void] in
            if isWaiting {
                state.current.insert(wait)
                return []
            }
            return state.current.remove(wait) != nil && state.current.isEmpty ? state.listeners : []
        }
        guard !listeners.isEmpty else {
            return
        }
        queue.async {
            for listener in listeners {
                listener()
            }
        }
    }
}

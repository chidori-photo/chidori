import Synchronization
import ChidoriDomain
import ChidoriServices

/// Connects nothing. The test says what macOS answers, when it wants to.
public final class FakeVolumeMounter: VolumeMounter {
    private struct State {
        var requests: [VolumeIdentity] = []
        var waiting: [Int: CheckedContinuation<VolumeMountOutcome, Never>] = [:]
        var canceled: Set<Int> = []
        var answer: VolumeMountOutcome?
    }

    private let state: Mutex<State>

    /// - Parameter answer: What every request gets at once. Nil lets them wait for `answer`.
    public init(answer: VolumeMountOutcome? = nil) {
        state = Mutex(State(answer: answer))
    }

    /// The volumes that were asked for so far.
    public var requests: [VolumeIdentity] { state.withLock { $0.requests } }

    public var isWaiting: Bool { state.withLock { !$0.waiting.isEmpty } }

    /// Answers the requests that wait.
    public func answer(_ outcome: VolumeMountOutcome) {
        let waiting = state.withLock { state in
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        waiting.forEach { $0.resume(returning: outcome) }
    }

    public func mount(_ volume: VolumeIdentity) async -> VolumeMountOutcome {
        guard volume.kind == .network else {
            return .failed(.shareNotFound)
        }
        let request = state.withLock { state in
            state.requests.append(volume)
            return state.requests.count
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer: VolumeMountOutcome? = state.withLock { state in
                    if state.canceled.contains(request) {
                        return .canceled
                    }
                    if let answer = state.answer {
                        return answer
                    }
                    state.waiting[request] = continuation
                    return nil
                }
                if let answer {
                    continuation.resume(returning: answer)
                }
            }
        } onCancel: {
            let continuation = state.withLock { state in
                state.canceled.insert(request)
                return state.waiting.removeValue(forKey: request)
            }
            continuation?.resume(returning: .canceled)
        }
    }
}

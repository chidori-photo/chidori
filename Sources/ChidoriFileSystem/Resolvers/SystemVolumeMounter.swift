import Foundation
import NetFS
import Synchronization
import ChidoriDomain
import ChidoriServices

/// Lets macOS connect an SMB share with NetFS (decision 0035), as Finder's Connect to Server
/// does. macOS takes the password from the keychain or asks for it in a dialog of its own.
public struct SystemVolumeMounter: VolumeMounter {
    /// How a request to macOS began.
    enum Start {
        /// It runs, and `cancel` ends it. Then it doesn't answer anymore.
        case started(cancel: @Sendable () -> Void)
        /// It never ran. The number is an error number of macOS.
        case refused(Int32)
    }

    /// Starts a request, and calls the function once with macOS's answer.
    typealias Starter = @Sendable (URL, @escaping @Sendable (Int32) -> Void) -> Start

    private let start: Starter
    private let timeLimit: Duration

    public init() {
        self.init(start: Self.netFS(showsDialogs: true))
    }

    /// Never shows a dialog, for tests. It fails where macOS would ask.
    static func withoutDialogs() -> SystemVolumeMounter {
        SystemVolumeMounter(start: netFS(showsDialogs: false))
    }

    /// - Parameter timeLimit: When to give up a request that macOS doesn't answer. Long, because
    ///   the user may be typing a password. A server that doesn't answer ends after about a minute.
    init(start: @escaping Starter, timeLimit: Duration = .seconds(300)) {
        self.start = start
        self.timeLimit = timeLimit
    }

    /// The address of a network volume, or nil for a local one.
    ///
    /// It has the server and share as the catalog stores them, in lowercase, and no user name:
    /// macOS finds that in the keychain or asks for it.
    static func url(for volume: VolumeIdentity) -> URL? {
        let parts = volume.canonicalKey.split(separator: "/")
        guard volume.kind == .network, parts.count == 2 else {
            return nil
        }
        // Everything else is percent-encoded. `URLComponents` would refuse spaces and "@" in
        // a server name. An IPv6 address is written in brackets instead.
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-._~")
        let server = String(parts[0])
        guard let host = server.contains(":")
                ? "[\(server)]" : server.addingPercentEncoding(withAllowedCharacters: plain),
              let share = String(parts[1]).addingPercentEncoding(withAllowedCharacters: plain) else {
            return nil
        }
        return URL(string: "smb://\(host)/\(share)")
    }

    public func mount(_ volume: VolumeIdentity) async -> VolumeMountOutcome {
        guard let url = Self.url(for: volume) else {
            return .failed(.other(EINVAL))
        }
        let request = Request()
        return await withTaskCancellationHandler {
            // Turns the callback of macOS into a value that `await` returns.
            await withCheckedContinuation { continuation in
                request.wait(continuation)
                switch start(url, { request.end(Self.outcome(of: $0)) }) {
                case .refused(let status):
                    request.end(Self.outcome(of: status))
                case .started(let cancel):
                    request.began(cancel: cancel)
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeLimit / .seconds(1)) {
                        request.giveUp(.failed(.noAnswer))
                    }
                }
            }
        } onCancel: {
            request.giveUp(.canceled)
        }
    }

    /// What macOS's number means: 0 and positive ones are `errno`, negative ones its own.
    private static func outcome(of status: Int32) -> VolumeMountOutcome {
        switch status {
        case 0, EEXIST: .mounted
        // -128 is `userCanceledErr`.
        case ECANCELED, -128: .canceled
        case ETIMEDOUT, EHOSTDOWN: .failed(.noAnswer)
        case EHOSTUNREACH, ENETUNREACH, ENETDOWN, ECONNREFUSED: .failed(.serverNotReached)
        case EAUTH, EACCES, EPERM: .failed(.notAllowed)
        case ENOENT: .failed(.shareNotFound)
        default: .failed(.other(status))
        }
    }

    private static func netFS(showsDialogs: Bool) -> Starter {
        { url, report in
            // Without options, macOS may show its dialogs.
            let options = NSMutableDictionary()
            if !showsDialogs {
                options[kNAUIOptionKey] = kNAUIOptionNoUI
            }
            var request: AsyncRequestID?
            // Without a mount path, macOS chooses one in /Volumes. This call returns at once.
            let status = NetFSMountURLAsync(
                url as CFURL, nil, nil, nil, options as CFMutableDictionary, nil, &request,
                .global(qos: .userInitiated)
            ) { status, _, _ in
                report(status)
            }
            guard status == 0, let request else {
                return .refused(status == 0 ? EINVAL : status)
            }
            // The ID is only a pointer that NetFS looks up; it is used once, to cancel.
            nonisolated(unsafe) let id = request
            return .started(cancel: { _ = NetFSMountURLCancel(id) })
        }
    }

    /// One request that ends once, whichever comes first: macOS's answer, the time limit or a
    /// canceled task.
    private final class Request: Sendable {
        private struct State {
            var continuation: CheckedContinuation<VolumeMountOutcome, Never>?
            var cancel: (@Sendable () -> Void)?
            var outcome: VolumeMountOutcome?
            /// Whether it was given up, so that macOS still has to be told.
            var isGivenUp = false
        }

        private let state = Mutex(State())

        func wait(_ continuation: CheckedContinuation<VolumeMountOutcome, Never>) {
            let ended = state.withLock { state in
                if state.outcome == nil {
                    state.continuation = continuation
                }
                return state.outcome
            }
            if let ended {
                continuation.resume(returning: ended)
            }
        }

        func began(cancel: @escaping @Sendable () -> Void) {
            let isGivenUp = state.withLock { state in
                state.cancel = cancel
                return state.isGivenUp
            }
            if isGivenUp {
                cancel()
            }
        }

        func end(_ outcome: VolumeMountOutcome) {
            finish(outcome, isGivingUp: false)?()
        }

        func giveUp(_ outcome: VolumeMountOutcome) {
            finish(outcome, isGivingUp: true)?()
        }

        /// Returns what has to be called to end the request in macOS.
        private func finish(_ outcome: VolumeMountOutcome, isGivingUp: Bool) -> (@Sendable () -> Void)? {
            let (continuation, cancel) = state.withLock { state in
                guard state.outcome == nil else {
                    return (nil as CheckedContinuation<VolumeMountOutcome, Never>?, nil as (@Sendable () -> Void)?)
                }
                state.outcome = outcome
                state.isGivenUp = isGivingUp
                defer { state.continuation = nil }
                return (state.continuation, isGivingUp ? state.cancel : nil)
            }
            continuation?.resume(returning: outcome)
            return cancel
        }
    }
}

import Foundation

/// Tells a blocking read that nobody waits for it anymore.
///
/// `NASReader` stops waiting for a read, but can't end it. A read that gets one of
/// these can end early by itself: at its next step, or right away if it has
/// something to stop, such as a process.
///
/// `@unchecked Sendable` tells the compiler that `lock` protects the state.
public final class ReadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    private var action: (@Sendable () -> Void)?

    public init() {}

    public var isCanceled: Bool { lock.withLock { canceled } }

    public func cancel() {
        let action = lock.withLock {
            canceled = true
            defer { self.action = nil }
            return self.action
        }
        action?()
    }

    /// Runs `action` once, on whichever thread cancels, or at once if that has
    /// already happened. A read can set only one.
    public func onCancel(_ action: @escaping @Sendable () -> Void) {
        let isTooLate = lock.withLock {
            if !canceled {
                self.action = action
            }
            return canceled
        }
        if isTooLate {
            action()
        }
    }
}

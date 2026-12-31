import Foundation

// The waits in tests that only end a test which hangs all use this limit, as the
// app's tests do. A busy Mac can take tens of seconds for what normally takes a
// millisecond, so a shorter limit fails a correct test. A `.timeLimit` shorter than
// this ends a test before its wait can say what is missing.

private let hangSeconds: TimeInterval = 180

/// How long a test may wait for a condition or a signal before it fails.
public let hangLimit: Duration = .seconds(Int(hangSeconds))

/// The same limit as a deadline for `DispatchSemaphore.wait(timeout:)`.
public func hangTimeout() -> DispatchTime {
    .now() + hangSeconds
}

/// The same limit as a deadline for `NSCondition.wait(until:)`.
public func hangDeadline() -> Date {
    Date(timeIntervalSinceNow: hangSeconds)
}

/// Pauses briefly between looks at a condition, also when the task is canceled, so
/// that a wait with a deadline does not spin after its task was canceled.
public func pauseBetweenPolls() async {
    if !Task.isCancelled {
        do {
            try await Task.sleep(for: .milliseconds(2))
            return
        } catch {}
    }
    await Task.detached {
        try? await Task.sleep(for: .milliseconds(2))
    }.value
}

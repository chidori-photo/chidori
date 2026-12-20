/// One measured interval, stored in nanoseconds so no precision is lost in
/// intermediate arithmetic. `Sendable` lets it cross concurrency boundaries.
public struct TimingResult: Sendable {
    public let label: String
    public let nanoseconds: UInt64

    public init(label: String, nanoseconds: UInt64) {
        self.label = label
        self.nanoseconds = nanoseconds
    }

    /// Computed properties convert to friendlier units on demand.
    public var seconds: Double {
        Double(nanoseconds) / 1_000_000_000
    }

    public var milliseconds: Double {
        Double(nanoseconds) / 1_000_000
    }
}

public enum Bench {
    /// Namespace for timing helpers. An `enum` with no cases cannot be
    /// instantiated; it is Swift's idiom for a pure namespace of static functions.
    ///
    /// Runs `body` and returns its value together with a monotonic wall-clock
    /// measurement. `ContinuousClock` is Swift's monotonic clock (it never jumps
    /// backwards when the wall clock is adjusted).
    ///
    /// - Parameter label: Human-readable name echoed in the result.
    /// - Parameter body: Work to measure; may throw.
    /// - Returns: The closure's value and its `TimingResult`.
    ///
    /// `rethrows` means this function only throws when `body` throws, so callers
    /// of a non-throwing closure (like `{ 2 + 2 }`) do not need `try`.
    public static func measure<T>(_ label: String, _ body: () throws -> T) rethrows -> (value: T, timing: TimingResult) {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try body()
        // `Duration` is split into whole seconds and attoseconds; convert both
        // to nanoseconds explicitly. `max(0, ...)` guards against clock skew.
        let duration = start.duration(to: clock.now)
        let components = duration.components
        let totalNanoseconds = components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
        let clamped = max(0, totalNanoseconds)
        return (value, TimingResult(label: label, nanoseconds: UInt64(clamped)))
    }
}

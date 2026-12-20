public struct TimingResult: Sendable {
    public let label: String
    public let nanoseconds: UInt64

    public init(label: String, nanoseconds: UInt64) {
        self.label = label
        self.nanoseconds = nanoseconds
    }

    public var seconds: Double {
        Double(nanoseconds) / 1_000_000_000
    }

    public var milliseconds: Double {
        Double(nanoseconds) / 1_000_000
    }
}

public enum Bench {
    /// Runs `body` and returns its value with a monotonic wall-clock measurement.
    public static func measure<T>(_ label: String, _ body: () throws -> T) rethrows -> (value: T, timing: TimingResult) {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try body()
        let duration = start.duration(to: clock.now)
        let components = duration.components
        let totalNanoseconds = components.seconds * 1_000_000_000 + components.attoseconds / 1_000_000_000
        let clamped = max(0, totalNanoseconds)
        return (value, TimingResult(label: label, nanoseconds: UInt64(clamped)))
    }
}

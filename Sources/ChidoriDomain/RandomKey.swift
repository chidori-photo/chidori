// Stub entry points for random keys and SplitMix64; implementation follows
// the failing tests.

public struct RandomKey: Hashable, Sendable, Comparable {
    public let rawValue: Int64

    /// Returns nil until the implementation lands.
    public init?(_ rawValue: Int64) {
        return nil
    }

    internal init(unchecked rawValue: Int64) {
        self.rawValue = rawValue
    }

    public static func < (lhs: RandomKey, rhs: RandomKey) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct SplitMix64: RandomNumberGenerator, Sendable {
    public init(seed: UInt64) {}

    public mutating func next() -> UInt64 {
        0
    }

    public mutating func nextRandomKey() -> RandomKey {
        RandomKey(unchecked: 0)
    }
}

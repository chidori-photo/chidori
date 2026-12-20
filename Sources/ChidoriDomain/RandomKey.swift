/// A persisted 63-bit non-negative random key for stable random order
/// (decision 0008 / domain invariant D12).
///
/// The value is stored in SQLite `INTEGER` and Swift `Int64`. A full unsigned
/// 64-bit value does not fit in either, so the top bit is always cleared.
public struct RandomKey: Hashable, Sendable, Comparable {
    /// Clears bit 63, leaving a value in `0...Int64.max`.
    public static let mask: UInt64 = 0x7FFF_FFFF_FFFF_FFFF

    public let rawValue: Int64

    /// Returns nil for negative values; any non-negative `Int64` fits.
    public init?(_ rawValue: Int64) {
        guard rawValue >= 0 else {
            return nil
        }
        self.rawValue = rawValue
    }

    /// Used only after masking a `UInt64` to 63 bits, which always fits.
    internal init(unchecked rawValue: Int64) {
        self.rawValue = rawValue
    }

    public static func < (lhs: RandomKey, rhs: RandomKey) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Deterministic SplitMix64 generator.
///
/// The seed is passed in rather than read from the environment, so the pure
/// domain never uses ambient randomness. The same seed and call sequence
/// always produce the same keys. `&+` and `&*` are wrapping arithmetic:
/// overflow wraps modulo 2^64, as SplitMix64 requires.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Returns the next output masked to a 63-bit `RandomKey`.
    public mutating func nextRandomKey() -> RandomKey {
        // Masking clears the top bit, so the UInt64 value is at most
        // Int64.max and the Int64 conversion cannot trap.
        RandomKey(unchecked: Int64(next() & RandomKey.mask))
    }
}

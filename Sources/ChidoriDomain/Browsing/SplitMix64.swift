/// Deterministic SplitMix64 generator.
///
/// The seed is passed in rather than read from the environment, so the pure
/// domain never uses ambient randomness. The same seed and call sequence
/// always produce the same numbers. `&+` and `&*` are wrapping arithmetic:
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
}

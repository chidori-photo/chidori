import Testing
@testable import ChidoriDomain

@Test func randomKeysRejectNegativeValues() {
    #expect(RandomKey(-1) == nil)
    #expect(RandomKey(0) != nil)
    #expect(RandomKey(Int64.max) != nil)
}

@Test func sameSeedProducesTheSameKey() {
    var first = SplitMix64(seed: 0)
    var second = SplitMix64(seed: 0)
    #expect(first.nextRandomKey() == second.nextRandomKey())
}

@Test func splitMix64MatchesKnownVector() {
    var generator = SplitMix64(seed: 0)
    #expect(generator.nextRandomKey().rawValue == 0x6220_A839_7B1D_CDAF)
}

@Test func differentSeedsProduceDifferentKeys() {
    var first = SplitMix64(seed: 0)
    var second = SplitMix64(seed: 1)
    #expect(first.nextRandomKey() != second.nextRandomKey())
}

@Test func generatedKeysStayInTheNonNegative63BitRange() {
    var generator = SplitMix64(seed: 0x1234_5678_9ABC_DEF0)
    for _ in 0..<1_000 {
        let key = generator.nextRandomKey()
        #expect(key.rawValue >= 0)
        #expect(key.rawValue <= Int64.max)
    }
}

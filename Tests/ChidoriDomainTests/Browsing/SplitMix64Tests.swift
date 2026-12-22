// Covers features/browsing/shuffle.feature.
import Testing
import ChidoriDomain

@Test func splitMix64MatchesTheKnownNumbers() {
    var generator = SplitMix64(seed: 0)
    #expect(generator.next() == 0xE220_A839_7B1D_CDAF)
    #expect(generator.next() == 0x6E78_9E6A_A1B9_65F4)
}

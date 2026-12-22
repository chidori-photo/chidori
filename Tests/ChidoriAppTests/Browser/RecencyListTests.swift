// Covers which photos are released first in features/browsing/large-folders.feature.
import Testing
import ChidoriDomain
@testable import ChidoriApp

/// Compares the list with a plain array, which is slow but obviously right,
/// over many random steps.
@Test func recencyListAgreesWithASimpleArray() {
    var random = SplitMix64(seed: 5)
    var list = RecencyList()
    var expected: [Int64] = []
    for _ in 0..<5_000 {
        let id = Int64(random.next() % 40)
        switch random.next() % 5 {
        case 0:
            list.remove(id)
            expected.removeAll { $0 == id }
        case 1:
            let kept = Set((0..<20).map { _ in Int64(random.next() % 40) })
            let index = expected.firstIndex { !kept.contains($0) }
            // The kept ones before it count as used, in the same order.
            let passed = expected.prefix(index ?? 0)
            let removed = index.map { expected[$0] }
            #expect(list.removeOldest(keeping: kept) == removed)
            if let index {
                expected = Array(expected[(index + 1)...]) + passed
            }
        default:
            list.use(id)
            expected.removeAll { $0 == id }
            expected.append(id)
        }
        #expect(list.count == expected.count)
    }
    var rest: [Int64] = []
    while let id = list.removeOldest(keeping: []) {
        rest.append(id)
    }
    #expect(rest == expected)
}

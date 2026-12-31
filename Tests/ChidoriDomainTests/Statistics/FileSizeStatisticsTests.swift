import Testing
import ChidoriDomain

@Suite struct FileSizeStatisticsTests {
    /// As the catalog adds them: from the smallest to the largest, equal ones together.
    private func statistics(of sizes: [Int64]) -> FileSizeStatistics {
        var tally = FileSizeTally(fileCount: sizes.count)
        for (size, files) in Dictionary(grouping: sizes, by: { $0 }).sorted(by: { $0.key < $1.key }) {
            tally.add(size, count: files.count)
        }
        return FileSizeStatistics(tally)
    }

    @Test func emptyInputHasNoNumbers() {
        let statistics = statistics(of: [])
        #expect(statistics.count == 0)
        #expect(statistics.medianBytes == 0)
        #expect(statistics.ninetyPercentBytes == 0)
        #expect(statistics.ninetyNinePercentBytes == 0)
        #expect(statistics.bins.isEmpty)
        #expect(statistics.medianPosition == nil)
        #expect(statistics.emptyFileCount == 0)
    }

    /// The median comes from counting, without a list, so it is compared with one from a list.
    @Test(arguments: 1...9) func theMedianIsThatOfTheSortedSizes(count: Int) {
        let sizes = (0..<count).map { Int64([3, 1, 4, 1, 5, 9, 2, 6, 5][$0]) }
        let sorted = sizes.sorted()
        let expected = Double(sorted[(count - 1) / 2] + sorted[count / 2]) / 2
        #expect(statistics(of: sizes).medianBytes == expected)
    }

    @Test(arguments: [1, 2, 9, 10, 11, 99, 100, 101, 1_000])
    func atLeastSoManyPercentAreUpToTheSizeAndFewerUpToASmallerOne(count: Int) {
        // Pairs of equal sizes, so that a size is added for several files at once.
        let sizes = (0..<count).map { Int64($0 / 2 + 1) }
        let statistics = statistics(of: sizes)
        for (size, percent) in [(statistics.ninetyPercentBytes, 90), (statistics.ninetyNinePercentBytes, 99)] {
            #expect(sizes.count { $0 <= size } * 100 >= count * percent)
            #expect(sizes.count { $0 < size } * 100 < count * percent)
        }
    }

    @Test func binsEndAtRoundSizesWithUpperBoundsExcluded() {
        let statistics = statistics(of: [10, 29, 30, 99, 100, 1_000])
        #expect(statistics.bins.map(\.index) == [0, 1, 2, 3, 4])
        #expect(statistics.bins.map(\.lowerBound) == [10, 30, 100, 300, 1_000])
        #expect(statistics.bins.map(\.upperBound) == [30, 100, 300, 1_000, 3_000])
        #expect(statistics.bins.map(\.count) == [2, 2, 1, 0, 1])
        #expect(!statistics.firstBinHasSmallerFiles)
        #expect(!statistics.lastBinHasLargerFiles)
    }

    @Test func emptyFilesAreInTheNumbersButHaveNoBar() {
        let statistics = statistics(of: [0, 0, 16])
        #expect(statistics.count == 3)
        #expect(statistics.emptyFileCount == 2)
        #expect(statistics.medianBytes == 0)
        #expect(statistics.ninetyPercentBytes == 16)
        #expect(statistics.bins.map(\.lowerBound) == [10])
        #expect(statistics.bins.map(\.count) == [1])
        #expect(statistics.medianPosition == nil)
        #expect(self.statistics(of: [0, 0]).bins.isEmpty)
    }

    /// One odd file must not take the round limits from all others.
    @Test func theEndWithFewerFilesGoesIntoTheBarBesideIt() {
        // From 10 bytes to 100 MB there are 15 ranges.
        let sizes: [Int64] = [10, 40] + Array(repeating: 1_000_000, count: 5) + Array(repeating: 100_000_000, count: 9)
        let small = statistics(of: sizes)
        #expect(small.bins.count == 12)
        #expect(small.firstBinHasSmallerFiles)
        #expect(!small.lastBinHasLargerFiles)
        #expect(small.bins.first == FileSizeBin(index: 0, lowerBound: 10, upperBound: 1_000, count: 2))
        #expect(small.bins[1].lowerBound == 1_000)
        #expect(small.bins.last?.upperBound == 300_000_000)

        let large = statistics(of: Array(repeating: 10, count: 9) + [1_000_000, 100_000_000])
        #expect(!large.firstBinHasSmallerFiles)
        #expect(large.lastBinHasLargerFiles)
        #expect(large.bins.last == FileSizeBin(index: 11, lowerBound: 3_000_000, upperBound: 300_000_000, count: 1))
    }

    /// Every pair of a smallest and a largest file: never more bars than fit, no gap between
    /// them, and no file left out.
    @Test func noRangeHasMoreThanTwelveBins() {
        for first in 0..<63 {
            for last in first..<63 {
                let bins = statistics(of: [1 << first, 1 << last]).bins
                #expect(bins.count <= FileSizeStatistics.maxBinCount, "\(first) to \(last)")
                #expect(bins.map(\.count).reduce(0, +) == 2, "\(first) to \(last)")
                #expect(zip(bins, bins.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }, "\(first) to \(last)")
            }
        }
    }

    @Test func theLargestIntegerIsInTheLastBin() {
        let statistics = statistics(of: [Int64.max])
        #expect(statistics.bins.map(\.lowerBound) == [3_000_000_000_000_000_000])
        #expect(statistics.bins.map(\.upperBound) == [Int64.max])
        #expect(statistics.bins.map(\.count) == [1])
    }

    @Test func theMedianHasItsPlaceOnTheLogarithmicScale() throws {
        #expect(statistics(of: [10, 30, 100]).medianPosition == 1)
        // The square root of 10 times 30 is in the middle between them.
        let middle = try #require(statistics(of: [1, 17, 17, 100]).medianPosition)
        #expect(abs(middle - 2.483) < 0.001)
    }
}

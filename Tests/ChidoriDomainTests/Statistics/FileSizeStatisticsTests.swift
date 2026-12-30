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
        #expect(statistics.meanBytes == 0)
        #expect(statistics.medianBytes == 0)
        #expect(statistics.standardDeviationBytes == 0)
        #expect(statistics.bins.isEmpty)
        #expect(statistics.emptyFileCount == 0)
    }

    @Test func meanMedianAndStandardDeviationAreThePopulations() {
        let statistics = statistics(of: [9, 2, 5, 4, 7, 4, 4, 5])
        #expect(statistics.count == 8)
        #expect(abs(statistics.meanBytes - 5) < 1e-9)
        #expect(statistics.medianBytes == 4.5)
        #expect(abs(statistics.standardDeviationBytes - 2) < 1e-9)
        #expect(statistics.emptyFileCount == 0)
    }

    /// The median comes from counting, without a list, so it is compared with one from a list.
    @Test(arguments: 1...9) func theMedianIsThatOfTheSortedSizes(count: Int) {
        let sizes = (0..<count).map { Int64([3, 1, 4, 1, 5, 9, 2, 6, 5][$0]) }
        let sorted = sizes.sorted()
        let expected = Double(sorted[(count - 1) / 2] + sorted[count / 2]) / 2
        #expect(statistics(of: sizes).medianBytes == expected)
    }

    @Test func closeSizesOfHugeFilesKeepTheirStandardDeviation() {
        // The difference of the squares' sum and the mean's square would have lost it.
        let statistics = statistics(of: [1 << 50, (1 << 50) + 2])
        #expect(statistics.standardDeviationBytes == 1)
    }

    @Test func binsArePowersOfFourWithUpperBoundsExcluded() {
        let statistics = statistics(of: [1, 2, 3, 4])
        #expect(statistics.bins.map(\.lowerBound) == [1, 4])
        #expect(statistics.bins.map(\.upperBound) == [4, 16])
        #expect(statistics.bins.map(\.count) == [3, 1])
        #expect(statistics.binGrowth == 4)
        // A size exactly at a boundary begins the next bin.
        let boundary = self.statistics(of: [4, 15, 16])
        #expect(boundary.bins.map(\.lowerBound) == [4, 16])
        #expect(boundary.bins.map(\.count) == [2, 1])
    }

    @Test func emptyFilesAreInTheNumbersButHaveNoBar() {
        let statistics = statistics(of: [0, 0, 16])
        #expect(statistics.count == 3)
        #expect(statistics.emptyFileCount == 2)
        #expect(abs(statistics.meanBytes - 16.0 / 3) < 1e-9)
        #expect(statistics.medianBytes == 0)
        #expect(abs(statistics.standardDeviationBytes - 7.542472) < 1e-6)
        #expect(statistics.bins.map(\.lowerBound) == [16])
        #expect(statistics.bins.map(\.count) == [1])
        let allEmpty = self.statistics(of: [0, 0])
        #expect(allEmpty.emptyFileCount == 2)
        #expect(allEmpty.bins.isEmpty)
    }

    @Test func wideRangesHaveWiderBins() {
        let sizes: [Int64] = [1, 3, 1_024, 1_000_000_000, 1 << 40, (1 << 40) + 5]
        let statistics = statistics(of: sizes)
        #expect(statistics.binGrowth == 16)
        #expect(statistics.bins.map(\.count).reduce(0, +) == sizes.count)
        #expect(statistics.bins.first?.lowerBound == 1)
        #expect(statistics.bins.last?.upperBound == 1 << 44)
        for (bin, next) in zip(statistics.bins, statistics.bins.dropFirst()) {
            #expect(bin.upperBound == next.lowerBound)
            #expect(next.lowerBound == bin.lowerBound * Int64(statistics.binGrowth))
        }
    }

    /// Every pair of a smallest and a largest file, because the first bin can begin below the
    /// smallest: from 4 bytes to 2^48 there were 13 bins.
    @Test func noRangeHasMoreThanTwelveBins() {
        for first in 0...31 {
            for last in first...31 {
                let bins = statistics(of: [1 << (2 * first), 1 << (2 * last)]).bins
                #expect(bins.count <= FileSizeStatistics.maxBinCount, "\(first) to \(last)")
                #expect(bins.map(\.count).reduce(0, +) == 2, "\(first) to \(last)")
            }
        }
    }

    @Test func oneLargeFileIsInTheLastBinUpToTheLargestInteger() {
        let statistics = statistics(of: [Int64.max])
        #expect(statistics.bins.map(\.lowerBound) == [1 << 62])
        #expect(statistics.bins.map(\.upperBound) == [Int64.max])
        #expect(statistics.bins.map(\.count) == [1])
    }
}

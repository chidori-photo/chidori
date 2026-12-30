import Testing
import ChidoriDomain

@Suite struct FileSizeStatisticsTests {
    @Test func emptyInputHasNoNumbers() {
        let statistics = FileSizeStatistics(sizes: [])
        #expect(statistics.count == 0)
        #expect(statistics.meanBytes == 0)
        #expect(statistics.medianBytes == 0)
        #expect(statistics.standardDeviationBytes == 0)
        #expect(statistics.bins.isEmpty)
        #expect(statistics.emptyFileCount == 0)
    }

    @Test func meanMedianAndStandardDeviationAreThePopulations() {
        let statistics = FileSizeStatistics(sizes: [9, 2, 5, 4, 7, 4, 4, 5])
        #expect(statistics.count == 8)
        #expect(statistics.meanBytes == 5)
        #expect(statistics.medianBytes == 4.5)
        #expect(statistics.standardDeviationBytes == 2)
        #expect(statistics.emptyFileCount == 0)
    }

    @Test func binsArePowersOfFourWithUpperBoundsExcluded() {
        let statistics = FileSizeStatistics(sizes: [1, 2, 3, 4])
        #expect(statistics.bins.map(\.lowerBound) == [1, 4])
        #expect(statistics.bins.map(\.upperBound) == [4, 16])
        #expect(statistics.bins.map(\.count) == [3, 1])
        // A size exactly at a boundary begins the next bin.
        let boundary = FileSizeStatistics(sizes: [4, 15, 16])
        #expect(boundary.bins.map(\.lowerBound) == [4, 16])
        #expect(boundary.bins.map(\.count) == [2, 1])
    }

    @Test func emptyFilesAreInTheNumbersButHaveNoBar() {
        let statistics = FileSizeStatistics(sizes: [0, 0, 16])
        #expect(statistics.count == 3)
        #expect(statistics.emptyFileCount == 2)
        #expect(statistics.meanBytes == 16.0 / 3)
        #expect(statistics.medianBytes == 0)
        #expect(statistics.bins.map(\.lowerBound) == [16])
        #expect(statistics.bins.map(\.count) == [1])
        let allEmpty = FileSizeStatistics(sizes: [0, 0])
        #expect(allEmpty.emptyFileCount == 2)
        #expect(allEmpty.bins.isEmpty)
    }

    @Test func wideRangesStillHaveAtMostTwelveBins() {
        let sizes: [Int64] = [1, 3, 1_024, 1_000_000_000, 1 << 40, (1 << 40) + 5]
        let statistics = FileSizeStatistics(sizes: sizes)
        #expect(statistics.bins.count <= FileSizeStatistics.maxBinCount)
        #expect(statistics.bins.map(\.count).reduce(0, +) == sizes.count)
        #expect(statistics.bins.first?.lowerBound == 1)
        #expect(statistics.bins.last?.upperBound == 1 << 44)
        #expect(statistics.bins.allSatisfy { $0.lowerBound < $0.upperBound })
        #expect(statistics.bins.indices.dropFirst().allSatisfy { statistics.bins[$0].lowerBound == statistics.bins[$0 - 1].upperBound })
    }

    @Test func oneLargeFileIsInTheLastBinUpToTheLargestInteger() {
        let statistics = FileSizeStatistics(sizes: [Int64.max])
        #expect(statistics.bins.map(\.lowerBound) == [1 << 62])
        #expect(statistics.bins.map(\.upperBound) == [Int64.max])
        #expect(statistics.bins.map(\.count) == [1])
    }
}

/// One bar of the file-size histogram. Its range is in bytes, lower bound included and upper bound excluded.
public struct FileSizeBin: Equatable, Sendable, Identifiable {
    public let index: Int
    public let lowerBound: Int64
    public let upperBound: Int64
    public let count: Int

    public var id: Int { index }

    public init(index: Int, lowerBound: Int64, upperBound: Int64, count: Int) {
        self.index = index
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.count = count
    }
}

/// File sizes of photos and videos in the library, counted as a histogram on a logarithmic
/// scale, together with their mean, median and standard deviation.
///
/// Bins have equal width on a log scale (powers of 4), so files of very different sizes show
/// next to each other. Their number is at most 12, however wide the range is. Empty files have
/// no place on a log scale and are counted apart. Mean, median and standard deviation include
/// them. The standard deviation is the population's (divided by the number of files).
public struct FileSizeStatistics: Equatable, Sendable {
    /// The most bins a histogram has.
    public static let maxBinCount = 12

    public let count: Int
    public let meanBytes: Double
    public let medianBytes: Double
    public let standardDeviationBytes: Double
    public let bins: [FileSizeBin]
    /// How many files have no bytes. They are in the numbers above but have no bar.
    public let emptyFileCount: Int

    public init(sizes: [Int64]) {
        let sorted = sizes.sorted()
        count = sorted.count
        guard count > 0 else {
            meanBytes = 0
            medianBytes = 0
            standardDeviationBytes = 0
            bins = []
            emptyFileCount = 0
            return
        }
        let total = sorted.reduce(0.0) { $0 + Double($1) }
        let mean = total / Double(count)
        meanBytes = mean
        if count.isMultiple(of: 2) {
            medianBytes = (Double(sorted[count / 2 - 1]) + Double(sorted[count / 2])) / 2
        } else {
            medianBytes = Double(sorted[count / 2])
        }
        let squaredDeviations = sorted.reduce(0.0) { sum, size in
            let difference = Double(size) - mean
            return sum + difference * difference
        }
        standardDeviationBytes = (squaredDeviations / Double(count)).squareRoot()

        let positive = sorted.filter { $0 > 0 }
        emptyFileCount = count - positive.count
        guard let smallest = positive.first, let largest = positive.last else {
            bins = []
            return
        }
        let first = Self.exponent(of: smallest)
        let last = Self.exponent(of: largest)
        let span = last - first + 1
        let step = max(1, (span + Self.maxBinCount - 1) / Self.maxBinCount)
        let start = (first / step) * step
        var counts: [Int] = []
        var lowerBounds: [Int64] = []
        var k = start
        while k <= last {
            counts.append(0)
            lowerBounds.append(Self.powerOfFour(k))
            k += step
        }
        for size in positive {
            let bucket = (Self.exponent(of: size) - start) / step
            counts[bucket] += 1
        }
        bins = counts.indices.map { index in
            let upperK = start + (index + 1) * step
            return FileSizeBin(
                index: index,
                lowerBound: lowerBounds[index],
                upperBound: Self.powerOfFour(upperK),
                count: counts[index]
            )
        }
    }

    /// The exponent `k` for which `4^k <= size < 4^(k+1)`, for a positive size. A power of 4 is
    /// a power of 2 with an even exponent, so the highest set bit tells it exactly.
    static func exponent(of size: Int64) -> Int {
        let highestBit = Int64.bitWidth - size.leadingZeroBitCount - 1
        return highestBit / 2
    }

    /// 4 to the `exponent` power, or `Int64.max` once it no longer fits.
    static func powerOfFour(_ exponent: Int) -> Int64 {
        let shift = 2 * exponent
        guard shift < 63 else {
            return .max
        }
        return 1 << shift
    }
}

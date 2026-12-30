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

/// Counts file sizes one after the other, from the smallest to the largest, and keeps none of
/// them: its memory is the same for ten files and for millions.
///
/// The order is what makes an exact median possible without a list of all sizes. It is the size
/// in the middle, and `fileCount` says from the start where the middle is.
public struct FileSizeTally: Sendable {
    /// How many files will be added in all.
    public let fileCount: Int
    /// How many are added so far.
    public private(set) var added = 0
    /// 128 bits, because millions of damaged sizes could add up to more than 64 hold.
    public private(set) var totalBytes: Int128 = 0
    fileprivate private(set) var mean = 0.0
    /// The sum of all squared differences from the mean so far.
    fileprivate private(set) var squaredDifferences = 0.0
    /// The two sizes in the middle. An odd number of files has the same one twice.
    fileprivate private(set) var middle: (lower: Int64, upper: Int64) = (0, 0)
    fileprivate private(set) var emptyFileCount = 0
    /// How many sizes begin with each power of 4: `4^k <= size < 4^(k+1)`.
    fileprivate private(set) var countsByExponent = Array(repeating: 0, count: 32)

    public init(fileCount: Int) {
        self.fileCount = fileCount
    }

    /// Adds `count` files of the same size. No size may be smaller than the one before.
    public mutating func add(_ size: Int64, count: Int = 1) {
        let before = added
        added += count
        totalBytes += Int128(size) * Int128(count)
        // Welford's method: the mean and the squares follow each size, so there is no difference
        // of two huge numbers at the end, which would lose the digits that matter.
        let difference = Double(size) - mean
        mean += difference * Double(count) / Double(added)
        squaredDifferences += difference * (Double(size) - mean) * Double(count)

        if (before..<added).contains((fileCount - 1) / 2) { middle.lower = size }
        if (before..<added).contains(fileCount / 2) { middle.upper = size }
        if size > 0 {
            countsByExponent[Self.exponent(of: size)] += count
        } else {
            emptyFileCount += count
        }
    }

    /// The exponent `k` for which `4^k <= size < 4^(k+1)`, for a positive size. A power of 4 is
    /// a power of 2 with an even exponent, so the highest set bit tells it exactly.
    private static func exponent(of size: Int64) -> Int {
        (Int64.bitWidth - size.leadingZeroBitCount - 1) / 2
    }
}

/// File sizes of photos and videos in the library, counted as a histogram on a logarithmic
/// scale, together with their mean, median and standard deviation.
///
/// Bins have equal width on a log scale, so files of very different sizes show next to each
/// other. Each is 4 times as wide as the one before, or a higher power of 4 if there would be
/// more than 12 otherwise. Empty files have no place on a log scale and are counted apart. Mean,
/// median and standard deviation include them. The standard deviation is the population's
/// (divided by the number of files).
public struct FileSizeStatistics: Equatable, Sendable {
    /// The most bins a histogram has.
    public static let maxBinCount = 12

    public let count: Int
    public let meanBytes: Double
    public let medianBytes: Double
    public let standardDeviationBytes: Double
    public let bins: [FileSizeBin]
    /// How many times as wide each bin is as the one before it.
    public let binGrowth: Int
    /// How many files have no bytes. They are in the numbers above but have no bar.
    public let emptyFileCount: Int

    public init(_ tally: FileSizeTally) {
        count = tally.added
        meanBytes = tally.mean
        medianBytes = (Double(tally.middle.lower) + Double(tally.middle.upper)) / 2
        standardDeviationBytes = (tally.squaredDifferences / Double(max(tally.added, 1))).squareRoot()
        emptyFileCount = tally.emptyFileCount

        let counts = tally.countsByExponent
        guard let first = counts.firstIndex(where: { $0 > 0 }),
              let last = counts.lastIndex(where: { $0 > 0 }) else {
            bins = []
            binGrowth = 4
            return
        }
        // Every bin begins at a multiple of the step, so the first can begin below the smallest
        // file. That is counted here: the number of bins is what the step has to keep small.
        var step = 1
        while last / step - first / step >= Self.maxBinCount { step += 1 }
        binGrowth = 1 << (2 * step)
        bins = (first / step...last / step).enumerated().map { index, multiple in
            let exponents = multiple * step..<(multiple + 1) * step
            return FileSizeBin(
                index: index,
                lowerBound: Self.powerOfFour(exponents.lowerBound),
                upperBound: Self.powerOfFour(exponents.upperBound),
                count: counts[exponents.clamped(to: counts.indices)].reduce(0, +)
            )
        }
    }

    /// 4 to the `exponent` power, or `Int64.max` once it no longer fits.
    private static func powerOfFour(_ exponent: Int) -> Int64 {
        exponent < 32 ? 1 << (2 * exponent) : .max
    }
}

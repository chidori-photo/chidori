import Foundation

/// One bar of a file-size histogram. Its range is in bytes, lower bound included and upper bound excluded.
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
/// The order is what makes exact percentiles possible without a list of all sizes. The median is
/// the size in the middle, and `fileCount` says from the start where the middle is.
public struct FileSizeTally: Sendable {
    /// Where the ranges of a histogram begin and end: 1, 3, 10, 30 bytes and so on, up to the
    /// largest size there can be.
    static let limits: [Int64] = sequence(first: Int64(1)) { $0 < 1_000_000_000_000_000_000 ? $0 * 10 : nil }
        .flatMap { [$0, $0 * 3] } + [.max]

    /// How many files will be added in all.
    public let fileCount: Int
    /// How many are added so far.
    public private(set) var added = 0
    /// 128 bits, because millions of damaged sizes could add up to more than 64 hold.
    public private(set) var totalBytes: Int128 = 0
    /// The two sizes in the middle. An odd number of files has the same one twice.
    fileprivate private(set) var middle: (lower: Int64, upper: Int64) = (0, 0)
    fileprivate private(set) var ninetyPercent: Int64 = 0
    fileprivate private(set) var ninetyNinePercent: Int64 = 0
    fileprivate private(set) var emptyFileCount = 0
    /// How many sizes are from each limit up to the next.
    fileprivate private(set) var countsByRange = Array(repeating: 0, count: Self.limits.count - 1)
    /// The range of the newest size. It only goes up, as the sizes do.
    private var range = 0

    public init(fileCount: Int) {
        self.fileCount = fileCount
    }

    /// Adds `count` files of the same size. No size may be smaller than the one before.
    public mutating func add(_ size: Int64, count: Int = 1) {
        let places = added..<added + count
        added += count
        totalBytes += Int128(size) * Int128(count)

        if places.contains((fileCount - 1) / 2) { middle.lower = size }
        if places.contains(fileCount / 2) { middle.upper = size }
        if places.contains(lastPlace(ofPercent: 90)) { ninetyPercent = size }
        if places.contains(lastPlace(ofPercent: 99)) { ninetyNinePercent = size }
        if size > 0 {
            while range < countsByRange.count - 1, size >= Self.limits[range + 1] { range += 1 }
            countsByRange[range] += count
        } else {
            emptyFileCount += count
        }
    }

    /// The place of the last file that is needed to have at least so many percent of all.
    private func lastPlace(ofPercent percent: Int) -> Int {
        (fileCount * percent + 99) / 100 - 1
    }
}

/// The file sizes of the photos or of the videos in the library: the median, the sizes that 90%
/// and 99% don't exceed, and a histogram on a logarithmic scale.
///
/// There is no mean and no standard deviation: a few huge files change both so much that they
/// say nothing about the others.
///
/// The bins end at round sizes, 1, 3, 10, 30 and so on, so each is about 3 times as wide as the
/// one before, and files of very different sizes show next to each other. Empty files have no
/// place on such a scale and are counted apart. The other numbers include them.
public struct FileSizeStatistics: Equatable, Sendable {
    /// The most bins a histogram has.
    public static let maxBinCount = 12

    public let count: Int
    public let medianBytes: Double
    /// The smallest size that at least 90% of the files don't exceed.
    public let ninetyPercentBytes: Int64
    /// The smallest size that at least 99% of the files don't exceed.
    public let ninetyNinePercentBytes: Int64
    public let bins: [FileSizeBin]
    /// Whether the first bin also has the files of smaller ranges, because there were too many bins.
    public let firstBinHasSmallerFiles: Bool
    /// Whether the last bin also has the files of larger ranges.
    public let lastBinHasLargerFiles: Bool
    /// How many files have no bytes. They are in the numbers above but have no bar.
    public let emptyFileCount: Int

    public init(_ tally: FileSizeTally) {
        count = tally.added
        medianBytes = (Double(tally.middle.lower) + Double(tally.middle.upper)) / 2
        ninetyPercentBytes = tally.ninetyPercent
        ninetyNinePercentBytes = tally.ninetyNinePercent
        emptyFileCount = tally.emptyFileCount

        let counts = tally.countsByRange
        guard let smallest = counts.firstIndex(where: { $0 > 0 }),
              let largest = counts.lastIndex(where: { $0 > 0 }) else {
            bins = []
            firstBinHasSmallerFiles = false
            lastBinHasLargerFiles = false
            return
        }
        // A few odd files, such as one of 20 bytes, must not make the bars of all others narrow
        // or their limits less round. So the end with fewer files goes into the bar beside it.
        var (first, last) = (smallest, largest)
        var (countInFirst, countInLast) = (counts[first], counts[last])
        while last - first >= Self.maxBinCount {
            if countInFirst <= countInLast {
                first += 1
                countInFirst += counts[first]
            } else {
                last -= 1
                countInLast += counts[last]
            }
        }
        firstBinHasSmallerFiles = first > smallest
        lastBinHasLargerFiles = last < largest
        bins = (first...last).map { range in
            FileSizeBin(
                index: range - first,
                lowerBound: FileSizeTally.limits[range == first ? smallest : range],
                upperBound: FileSizeTally.limits[(range == last ? largest : range) + 1],
                count: range == first ? countInFirst : range == last ? countInLast : counts[range]
            )
        }
    }

    /// Where the median is in the histogram, counted in bins from its left edge: 2.5 is the
    /// middle of the third bin on its logarithmic scale. Nil if the median is left of all bins,
    /// because at least half of the files are empty.
    public var medianPosition: Double? {
        guard let bin = bins.last(where: { Double($0.lowerBound) <= medianBytes }) else { return nil }
        let (lower, upper) = (Double(bin.lowerBound), Double(bin.upperBound))
        return Double(bin.index) + log(medianBytes / lower) / log(upper / lower)
    }
}

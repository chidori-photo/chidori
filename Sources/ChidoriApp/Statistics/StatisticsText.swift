import Foundation
import ChidoriDomain

/// Copy and formatting for the Statistics window.
enum StatisticsText {
    static let loading = "Calculating statistics…"
    static let unreadable = "Couldn't read the statistics."
    static let noLibrary = "Open a library to see its statistics."
    static let waitingForLibrary = "Opening your library…"
    static let tryAgain = "Try Again"
    static let update = "Update"
    static let couldNotUpdate = "Couldn't work out new numbers."

    /// "As of 4:59 PM", with the day if that was another one.
    static func asOf(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let isToday = calendar.isDate(date, inSameDayAs: now)
        return "As of \(date.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened))"
    }

    static func count(_ value: Int) -> String { value.formatted() }

    static func photos(_ value: Int) -> String {
        value == 1 ? "1 photo" : "\(value.formatted()) photos"
    }

    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }

    static func bytes(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        let rounded = min(max(value.rounded(), 0), Double(Int64.max))
        return Int64(rounded).formatted(.byteCount(style: .file))
    }

    /// A share from 0 to 1, with one digit after the point while it is small: among thousands of
    /// folders, even the largest has only a few tenths of a percent.
    static func percent(_ share: Double) -> String {
        if share == 0 { return "0%" }
        if share < 0.0005 { return "<0.1%" }
        return share.formatted(.percent.precision(.fractionLength(share < 0.0995 ? 1 : 0)))
    }

    // MARK: Pareto charts

    /// Names for the bars of the keywords: the last part, such as `Rome`. Bars that would be called
    /// the same have as much of the keywords around it as tells them apart, such as
    /// `Italy > Rome` and `Songs > Rome`. The full keyword is in the tooltip.
    static func keywordLabels(_ bars: [ParetoBar]) -> [String] {
        let separator = " > "
        let paths = bars.map { $0.label.split(separator: separator) }
        return zip(bars, paths).map { bar, path in
            guard let name = path.last else { return bar.label }
            let length = lengthThatDiffers(path, among: paths, from: 1)
            guard length > 1 else { return String(name) }
            let before = path.suffix(length).dropLast().joined(separator: separator) + separator
            // Only the name, which the others have too, gives way. About 30 letters fit.
            return before + (before.count + name.count > 30 ? shortened(String(name), to: 24) : String(name))
        }
    }

    /// What a bar of a folder is called, and the folder above it.
    struct FolderLabel: Equatable {
        let name: String
        /// Nil for the root folder, which has none.
        let above: String?
    }

    /// Names for the bars of the folders, each with the folder above it. If that is called the same
    /// for two of them too, it has as much of the path before it as tells them apart.
    static func folderLabels(_ bars: [ParetoBar]) -> [FolderLabel] {
        let paths = bars.map { $0.label.split(separator: "/") }
        return zip(bars, paths).map { bar, path in
            guard let name = path.last else { return FolderLabel(name: bar.label, above: nil) }
            let above = path.suffix(lengthThatDiffers(path, among: paths, from: 2)).dropLast()
            return FolderLabel(name: String(name), above: above.isEmpty ? nil : above.joined(separator: "/"))
        }
    }

    /// How many parts at the end of a path it takes, at least `length`, so that no other path
    /// ends the same way. All of them, if that isn't enough.
    private static func lengthThatDiffers(_ path: [Substring], among paths: [[Substring]], from length: Int) -> Int {
        var length = length
        while length < path.count, paths.count(where: { $0.suffix(length) == path.suffix(length) }) > 1 {
            length += 1
        }
        return length
    }

    /// Leaves out the middle, because names often differ only in a number at the end.
    private static func shortened(_ name: String, to limit: Int) -> String {
        guard name.count > limit else { return name }
        return "\(name.prefix(limit / 2))…\(name.suffix(limit / 2 - 1))"
    }

    static let keywordExplanation =
        "A photo counts as one use of each keyword it has itself, not of the ones around it. Shares are of all uses."

    /// What the keyword chart shows, in one sentence.
    static func keywordFinding(_ series: ParetoSeries) -> String {
        let few = series.categoriesForEightyPercent
        let all = series.categoryCount == 1 ? "1 keyword" : "\(count(series.categoryCount)) keywords"
        return "\(count(few)) of \(all) \(few == 1 ? "covers" : "cover") 80% of all uses of keywords."
    }

    /// What the folder curve shows, in one sentence.
    static func folderFinding(_ series: ParetoSeries) -> String {
        let few = series.categoriesForEightyPercent
        let share = percent(Double(few) / Double(max(series.categoryCount, 1)))
        return few == 1
            ? "The largest folder (\(share)) holds 80% of the photos."
            : "The largest \(count(few)) folders (\(share)) hold 80% of the photos."
    }

    /// What a point of the folder curve says: "The largest 5,000 folders (10%)".
    static func curveFolders(_ point: ConcentrationPoint, of series: ParetoSeries) -> String {
        let number = series.categoryCount(at: point)
        return "The largest \(number == 1 ? "folder" : "\(count(number)) folders") (\(percent(point.categoryShare)))"
    }

    /// The other half of it: "62% of the photos".
    static func curvePhotos(_ point: ConcentrationPoint) -> String {
        "\(percent(point.cumulativeShare)) of the photos"
    }

    /// The last row of the keyword chart, for those without a bar.
    static func otherKeywords(_ number: Int) -> String {
        number == 1 ? "1 other keyword" : "\(count(number)) other keywords"
    }

    static func countAndShare(_ number: Int, of total: Int) -> String {
        "\(count(number)) · \(percent(Double(number) / Double(max(total, 1))))"
    }

    static func tooltip(_ bar: ParetoBar) -> String {
        "\(bar.label)\n\(photos(bar.count)) · \(percent(bar.share))"
    }

    // MARK: File sizes

    /// Which files a histogram is about.
    enum FileKind {
        case photos
        case videos

        fileprivate func count(_ number: Int) -> String {
            switch self {
            case .photos: StatisticsText.photos(number)
            case .videos: number == 1 ? "1 video" : "\(number.formatted()) videos"
            }
        }
    }

    static func fileSizes(of kind: FileKind) -> String {
        kind == .photos ? "File sizes of photos" : "File sizes of videos"
    }

    static func noFileSizes(of kind: FileKind) -> String {
        kind == .photos ? "No photos to measure." : "No videos to measure."
    }

    /// Says how the ranges of the histogram grow, and which bars have more than their range.
    static func binExplanation(_ statistics: FileSizeStatistics) -> String {
        let scale = "The scale is logarithmic: its limits are 10, 30, 100 and so on."
        return switch (statistics.firstBinHasSmallerFiles, statistics.lastBinHasLargerFiles) {
        case (false, false): scale
        case (true, false): scale + " The first bar has all smaller files too."
        case (false, true): scale + " The last bar has all larger files too."
        case (true, true): scale + " The first bar has all smaller files too, and the last one all larger ones."
        }
    }

    /// The sizes that a bar is for, such as "100 kB to 300 kB".
    static func binRange(_ bin: FileSizeBin) -> String {
        "\(binEdge(bin.lowerBound)) to \(binEdge(bin.upperBound))"
    }

    static func binCount(_ bin: FileSizeBin, of total: Int, _ kind: FileKind) -> String {
        "\(kind.count(bin.count)) · \(percent(Double(bin.count) / Double(max(total, 1))))"
    }

    static func emptyFiles(_ number: Int) -> String {
        number == 1
            ? "1 empty file is in the numbers but has no bar."
            : "\(count(number)) empty files are in the numbers but have no bar."
    }

    /// Where one range of the histogram ends and the next begins, short enough for its axis:
    /// `300 kB`, `1 MB`.
    static func binEdge(_ bytes: Int64) -> String {
        var value = Double(bytes)
        var unit = 0
        let units = ["B", "kB", "MB", "GB", "TB", "PB", "EB"]
        while value >= 999.5, unit < units.count - 1 {
            value /= 1_000
            unit += 1
        }
        return "\(value.formatted(.number.precision(.fractionLength(0...(value < 9.95 ? 1 : 0))))) \(units[unit])"
    }
}

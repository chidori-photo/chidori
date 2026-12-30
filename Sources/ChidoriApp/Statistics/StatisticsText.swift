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
        if share < 0.0005 { return "<0.1%" }
        return share.formatted(.percent.precision(.fractionLength(share < 0.0995 ? 1 : 0)))
    }

    // MARK: Pareto charts

    /// Names for the bars of a chart: the last part of the path, such as `Rome`. Bars that would
    /// be called the same have as much of the path before it as tells them apart, such as
    /// `2024/Rome` and `2025/Rome`. The full path is in the tooltip.
    static func chartLabels(_ bars: [ParetoBar], isKeyword: Bool) -> [String] {
        let separator = isKeyword ? " > " : "/"
        // What fits: a keyword has one line, a folder two.
        let limit = isKeyword ? 30 : 60
        let paths = bars.map { $0.label.split(separator: separator) }
        return zip(bars, paths).map { bar, path in
            guard let name = path.last else { return bar.label }
            var length = 1
            while length < path.count,
                  paths.count(where: { $0.suffix(length) == path.suffix(length) }) > 1 {
                length += 1
            }
            guard length > 1 else { return String(name) }
            let before = path.suffix(length).dropLast().joined(separator: separator) + separator
            // Only the name, which the others have too, gives way.
            return before + (before.count + name.count > limit ? shortened(String(name), to: 24) : String(name))
        }
    }

    /// Leaves out the middle, because names often differ only in a number at the end.
    private static func shortened(_ name: String, to limit: Int) -> String {
        guard name.count > limit else { return name }
        return "\(name.prefix(limit / 2))…\(name.suffix(limit / 2 - 1))"
    }

    static let keywordExplanation =
        "A photo counts for each keyword it has itself, not for the ones around it. Shares are of all these counts."

    /// What the keyword chart shows, in one sentence.
    static func keywordFinding(_ series: ParetoSeries) -> String {
        let few = series.categoriesForEightyPercent
        let all = series.categoryCount == 1 ? "1 keyword" : "\(count(series.categoryCount)) keywords"
        return "\(count(few)) of \(all) \(few == 1 ? "covers" : "cover") 80%."
    }

    /// What the folder curve shows, in one sentence.
    static func folderFinding(_ series: ParetoSeries) -> String {
        let few = series.categoriesForEightyPercent
        let share = percent(Double(few) / Double(max(series.categoryCount, 1)))
        return few == 1
            ? "The largest folder (\(share)) holds 80% of the photos."
            : "The largest \(count(few)) folders (\(share)) hold 80% of the photos."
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

    /// Says how the ranges of the histogram grow, which depends on how far apart the sizes are.
    static func binExplanation(_ statistics: FileSizeStatistics) -> String {
        "The scale is logarithmic: each range is \(count(statistics.binGrowth)) times as wide as the one before."
    }

    static func emptyFiles(_ number: Int) -> String {
        number == 1
            ? "1 empty file is in the numbers but has no bar."
            : "\(count(number)) empty files are in the numbers but have no bar."
    }

    /// Where one range of the histogram ends and the next begins, short enough for its axis:
    /// `262 kB`, `4.2 MB`.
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

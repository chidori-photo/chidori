import Foundation
import ChidoriDomain

/// Copy and formatting for the Statistics window.
enum StatisticsText {
    static let title = "Statistics"
    static let loading = "Calculating statistics…"
    static let unreadable = "Couldn't read the statistics."
    static let noLibrary = "Open a library to see its statistics."
    static let waitingForLibrary = "Opening your library…"
    static let tryAgain = "Try Again"

    static func count(_ value: Int) -> String { value.formatted() }

    static func photos(_ value: Int) -> String {
        value == 1 ? "1 photo" : "\(value.formatted()) photos"
    }

    static func videos(_ value: Int) -> String {
        value == 1 ? "1 video" : "\(value.formatted()) videos"
    }

    static func folders(_ value: Int) -> String {
        value == 1 ? "1 folder" : "\(value.formatted()) folders"
    }

    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }

    static func bytes(_ value: Double) -> String {
        guard value.isFinite else { return "–" }
        let rounded = min(max(value.rounded(), 0), Double(Int64.max))
        return Int64(rounded).formatted(.byteCount(style: .file))
    }

    static func percent(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))%"
    }

    /// A file-size bin such as "16 MB – 64 MB", or "64 MB and up".
    static func sizeRange(_ bin: FileSizeBin) -> String {
        if bin.upperBound == Int64.max {
            return "\(bytes(bin.lowerBound)) and up"
        }
        return "\(bytes(bin.lowerBound)) – \(bytes(bin.upperBound))"
    }

    /// A short label for a bar, with the full path in the tooltip or the window's detail line.
    static func shortLabel(_ label: String, isKeyword: Bool) -> String {
        let last: String
        if isKeyword {
            last = label.split(separator: ">", omittingEmptySubsequences: true).last.map(String.init) ?? label
        } else {
            last = label.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? label
        }
        let trimmed = String(last).trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.isEmpty ? label : trimmed
        // Swift Charts axis labels have fixed room. The full name stays in the tooltip.
        return clipped(text)
    }

    /// Short labels for a chart's bars. Two bars with the same last part use their fuller
    /// labels, so that they can be told apart.
    static func chartLabels(_ bars: [ParetoBar], isKeyword: Bool) -> [String] {
        let short = bars.map { shortLabel($0.label, isKeyword: isKeyword) }
        let repeated = Dictionary(grouping: short, by: { $0 }).filter { $0.value.count > 1 }.keys
        return bars.enumerated().map { index, bar in
            repeated.contains(short[index]) ? clipped(bar.label) : short[index]
        }
    }

    private static func clipped(_ text: String) -> String {
        let limit = 24
        return text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    static func keywordSummary(_ series: ParetoSeries) -> String {
        guard series.categoryCount > 0 else { return "No keywords yet." }
        let bars = series.bars.count
        let categories = series.categoryCount == 1 ? "1 keyword" : "\(series.categoryCount.formatted()) keywords"
        let shown = series.omittedCategoryCount == 0 ? categories : "Top \(bars) of \(categories)"
        return "\(shown) · \(series.totalCount.formatted()) in all"
    }

    static func folderSummary(_ series: ParetoSeries) -> String {
        guard series.categoryCount > 0 else { return "No folders with photos." }
        let bars = series.bars.count
        let categories = series.categoryCount == 1 ? "1 folder" : "\(series.categoryCount.formatted()) folders"
        let shown = series.omittedCategoryCount == 0 ? categories : "Top \(bars) of \(categories)"
        return "\(shown) · \(photos(series.totalCount))"
    }

    static func barTooltip(_ bar: ParetoBar) -> String {
        "\(bar.label)\n\(bar.count.formatted()) photos · \(percent(bar.share)) · \(percent(bar.cumulativeShare)) so far"
    }
}

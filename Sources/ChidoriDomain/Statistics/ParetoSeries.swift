/// One category of a Pareto chart: what it is, what it is called, and how many photos it has.
public struct ParetoCategory: Equatable, Sendable {
    public let id: Int64
    /// The full display name, such as a folder path or `Italy > Rome`.
    public let label: String
    public let count: Int

    public init(id: Int64, label: String, count: Int) {
        self.id = id
        self.label = label
        self.count = count
    }
}

/// One bar of a Pareto chart, with its share of all categories and the cumulative share up to it.
public struct ParetoBar: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let label: String
    public let count: Int
    /// The part of all counted photos that this category has, from 0 to 1.
    public let share: Double
    /// The part of all counted photos that this category and all larger ones have, from 0 to 1.
    public let cumulativeShare: Double

    public init(id: Int64, label: String, count: Int, share: Double, cumulativeShare: Double) {
        self.id = id
        self.label = label
        self.count = count
        self.share = share
        self.cumulativeShare = cumulativeShare
    }
}

/// A Pareto chart: the largest categories in descending order, with their cumulative share.
///
/// Shares are relative to every category with photos, also those that don't fit into the bars.
/// So a chart of the first few bars shows how much of the whole they cover, and the 80 % line
/// keeps its meaning when the tail is left out.
public struct ParetoSeries: Equatable, Sendable {
    /// How many bars a chart shows unless the caller chooses another number.
    public static let defaultBarLimit = 12
    /// The cumulative share at which a Pareto chart draws its line.
    public static let eightyPercent: Double = 0.8

    /// The largest categories, largest first. Only categories with at least one photo are here.
    public let bars: [ParetoBar]
    /// How many categories have at least one photo.
    public let categoryCount: Int
    /// How many photos all categories have together. Each counted once per category.
    public let totalCount: Int
    /// How many categories with photos aren't shown as bars.
    public let omittedCategoryCount: Int

    public init(categories: [ParetoCategory], limit: Int = defaultBarLimit) {
        let counted = categories.filter { $0.count > 0 }
        let sorted = counted.sorted { first, second in
            if first.count != second.count {
                return first.count > second.count
            }
            if first.label != second.label {
                return first.label < second.label
            }
            return first.id < second.id
        }
        let total = counted.reduce(0) { $0 + $1.count }
        let shown = Array(sorted.prefix(max(0, limit)))
        var running = 0
        let denominator = Double(max(total, 1))
        bars = shown.map { category in
            running += category.count
            return ParetoBar(
                id: category.id,
                label: category.label,
                count: category.count,
                share: Double(category.count) / denominator,
                cumulativeShare: Double(running) / denominator
            )
        }
        categoryCount = counted.count
        totalCount = total
        omittedCategoryCount = counted.count - shown.count
    }
}

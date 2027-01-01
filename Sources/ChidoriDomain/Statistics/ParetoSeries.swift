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

/// One point of the concentration curve: the largest categories up to here are this part of all
/// categories, and have this part of all photos. Both go from 0 to 1.
public struct ConcentrationPoint: Equatable, Sendable {
    public let categoryShare: Double
    public let cumulativeShare: Double

    public init(categoryShare: Double, cumulativeShare: Double) {
        self.categoryShare = categoryShare
        self.cumulativeShare = cumulativeShare
    }
}

/// What a Pareto chart shows: the largest categories in descending order, how many of all
/// categories it takes to reach 80%, and the curve of the cumulative share over all of them.
///
/// Shares are relative to every category with photos, also those that don't fit into the bars.
/// So a chart of the first few bars shows how much of the whole they cover.
///
/// Each photo should count for one category only, or for few: a cumulative share says nothing if
/// the same photos are in several categories because one is inside the other.
public struct ParetoSeries: Equatable, Sendable {
    /// How many bars a chart shows unless the caller chooses another number.
    public static let defaultBarLimit = 12
    /// The cumulative share at which a Pareto chart draws its line.
    public static let eightyPercent: Double = 0.8
    /// The curve gets a new point once either of its shares grew by this much, so it has at most
    /// about twice as many points as this fits into 1, and more of them where it is steep.
    static let curveStep = 1.0 / 200

    /// The largest categories, largest first. Only categories with at least one photo are here.
    public let bars: [ParetoBar]
    /// How many categories have at least one photo.
    public let categoryCount: Int
    /// How many photos all categories have together. Each counted once per category.
    public let totalCount: Int
    /// How many of the largest categories it takes to have at least 80% of `totalCount`.
    public let categoriesForEightyPercent: Int
    /// From (0, 0) to (1, 1), with a point at `categoriesForEightyPercent`. Empty without categories.
    public let curve: [ConcentrationPoint]

    /// How many categories with photos aren't shown as bars.
    public var omittedCategoryCount: Int { categoryCount - bars.count }
    /// How many photos those have together.
    public var omittedCount: Int { totalCount - bars.reduce(0) { $0 + $1.count } }

    /// The point of the curve that is nearest to a share of the categories, but never the one
    /// before the first category. Every point has exact numbers, so it takes one of them and
    /// nothing in between. Nil without categories.
    public func curvePoint(nearestTo categoryShare: Double) -> ConcentrationPoint? {
        curve.dropFirst().min { abs($0.categoryShare - categoryShare) < abs($1.categoryShare - categoryShare) }
    }

    /// How many of the largest categories a point of the curve is about.
    public func categoryCount(at point: ConcentrationPoint) -> Int {
        Int((point.categoryShare * Double(categoryCount)).rounded())
    }

    public init(categories: [ParetoCategory], limit: Int = defaultBarLimit) {
        let sorted = categories.filter { $0.count > 0 }.sorted { first, second in
            if first.count != second.count {
                return first.count > second.count
            }
            if first.label != second.label {
                return first.label < second.label
            }
            return first.id < second.id
        }
        let total = sorted.reduce(0) { $0 + $1.count }
        var bars: [ParetoBar] = []
        var curve = sorted.isEmpty ? [] : [ConcentrationPoint(categoryShare: 0, cumulativeShare: 0)]
        var forEightyPercent = 0
        var running = 0
        for (index, category) in sorted.enumerated() {
            running += category.count
            let cumulativeShare = Double(running) / Double(total)
            if index < limit {
                bars.append(ParetoBar(
                    id: category.id,
                    label: category.label,
                    count: category.count,
                    share: Double(category.count) / Double(total),
                    cumulativeShare: cumulativeShare
                ))
            }
            // Whole numbers, so that exactly 80% is enough however a fraction is rounded.
            let reachesEightyPercent = forEightyPercent == 0 && running * 5 >= total * 4
            if reachesEightyPercent { forEightyPercent = index + 1 }

            let point = ConcentrationPoint(
                categoryShare: Double(index + 1) / Double(sorted.count), cumulativeShare: cumulativeShare)
            let last = curve[curve.count - 1]
            if reachesEightyPercent || index == sorted.count - 1
                || point.categoryShare - last.categoryShare >= Self.curveStep
                || point.cumulativeShare - last.cumulativeShare >= Self.curveStep {
                curve.append(point)
            }
        }
        self.bars = bars
        self.curve = curve
        categoryCount = sorted.count
        totalCount = total
        categoriesForEightyPercent = forEightyPercent
    }
}

import Testing
import ChidoriDomain

@Suite struct ParetoSeriesTests {
    @Test func categoriesWithoutPhotosAreLeftOut() {
        let series = ParetoSeries(categories: [
            .init(id: 1, label: "Empty", count: 0),
            .init(id: 2, label: "Rome", count: 3),
            .init(id: 3, label: "Nowhere", count: 0),
        ])
        #expect(series.bars.map(\.id) == [2])
        #expect(series.bars.map(\.count) == [3])
        #expect(series.categoryCount == 1)
        #expect(series.totalCount == 3)
        #expect(series.omittedCategoryCount == 0)
        #expect(series.bars.first?.share == 1)
        #expect(series.bars.first?.cumulativeShare == 1)
    }

    @Test func barsAreInDescendingOrderWithCumulativeShareOfAllCategories() {
        let series = ParetoSeries(categories: [
            .init(id: 1, label: "C", count: 20),
            .init(id: 2, label: "A", count: 50),
            .init(id: 3, label: "B", count: 30),
        ], limit: 2)
        #expect(series.bars.map(\.label) == ["A", "B"])
        #expect(series.bars.map(\.share) == [0.5, 0.3])
        #expect(series.bars.map(\.cumulativeShare) == [0.5, 0.8])
        #expect(series.categoryCount == 3)
        #expect(series.totalCount == 100)
        #expect(series.omittedCategoryCount == 1)
        #expect(series.omittedCount == 20)
    }

    @Test func eightyPercentIsReachedByTheFewestLargestCategories() {
        func categories(_ counts: [Int]) -> [ParetoCategory] {
            counts.enumerated().map { ParetoCategory(id: Int64($0), label: "\($0)", count: $1) }
        }
        #expect(ParetoSeries(categories: categories([20, 50, 30])).categoriesForEightyPercent == 2)
        // One less than exactly 80% takes another category.
        #expect(ParetoSeries(categories: categories([50, 29, 21])).categoriesForEightyPercent == 3)
        #expect(ParetoSeries(categories: categories([5])).categoriesForEightyPercent == 1)
        // It looks at all categories, also those without a bar.
        let many = ParetoSeries(categories: categories(Array(repeating: 1, count: 100)), limit: 12)
        #expect(many.categoriesForEightyPercent == 80)
    }

    /// The curve of tens of thousands of folders has some hundred points, and none is far from
    /// the next, so that it looks the same.
    @Test func theCurveOfManyCategoriesIsThinnedWithoutGaps() throws {
        let count = 48_000
        let series = ParetoSeries(categories: (0..<count).map {
            ParetoCategory(id: Int64($0), label: "", count: 1 + 100_000 / ($0 + 1))
        })
        let curve = series.curve
        #expect(curve.first == ConcentrationPoint(categoryShare: 0, cumulativeShare: 0))
        #expect(curve.last == ConcentrationPoint(categoryShare: 1, cumulativeShare: 1))
        #expect((100...410).contains(curve.count))
        let largest = try #require(series.bars.first).share
        for (point, next) in zip(curve, curve.dropFirst()) {
            #expect(point.categoryShare < next.categoryShare)
            #expect(next.categoryShare - point.categoryShare < 0.0051)
            // One category can be a larger step than the rest.
            #expect(next.cumulativeShare - point.cumulativeShare < 0.005 + largest)
        }
        let eightyPercent = try #require(curve.first {
            $0.categoryShare == Double(series.categoriesForEightyPercent) / Double(count)
        })
        #expect(eightyPercent.cumulativeShare >= 0.8)
    }

    @Test func equalCountsAreOrderedByLabelAndThenID() {
        let series = ParetoSeries(categories: [
            .init(id: 9, label: "same", count: 2),
            .init(id: 4, label: "other", count: 2),
            .init(id: 2, label: "same", count: 2),
        ])
        #expect(series.bars.map(\.id) == [4, 2, 9])
    }

    @Test func emptyInputHasNoBarsAndNoShare() {
        let series = ParetoSeries(categories: [])
        #expect(series.bars.isEmpty)
        #expect(series.categoryCount == 0)
        #expect(series.totalCount == 0)
        #expect(series.omittedCategoryCount == 0)
        #expect(series.categoriesForEightyPercent == 0)
        #expect(series.curve.isEmpty)
    }
}

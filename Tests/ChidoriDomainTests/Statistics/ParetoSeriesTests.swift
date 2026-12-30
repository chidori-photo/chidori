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
        #expect(ParetoSeries.eightyPercent == 0.8)
    }
}

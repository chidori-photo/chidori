import Testing
import ChidoriDomain
@testable import ChidoriApp

@Suite struct StatisticsTextTests {
    private func series(_ paths: [String]) -> ParetoSeries {
        ParetoSeries(categories: paths.enumerated().map { index, path in
            ParetoCategory(id: Int64(index), label: path, count: paths.count - index)
        })
    }

    private func keywords(_ paths: [String]) -> [String] { StatisticsText.keywordLabels(series(paths).bars) }

    private func folders(_ paths: [String]) -> [[String?]] {
        StatisticsText.folderLabels(series(paths).bars).map { [$0.name, $0.above] }
    }

    @Test func aFolderHasTheOneAboveIt() {
        #expect(folders(["Library/Trips/Rome", "Library/Family", "Library"])
            == [["Rome", "Trips"], ["Family", "Library"], ["Library", nil]])
    }

    @Test func foldersThatAreCalledTheSameHaveThePartOfThePathThatDiffers() {
        #expect(folders(["A/2024/Rome", "A/2025/Rome", "B/2024/Rome", "Rome"])
            == [["Rome", "A/2024"], ["Rome", "2025"], ["Rome", "B/2024"], ["Rome", nil]])
    }

    @Test func keywordsWithTheSameNameKeepThePartThatDiffers() {
        #expect(keywords(["Italy > Rome", "Italy"]) == ["Rome", "Italy"])
        #expect(keywords(["Italy > Rome", "Songs > Rome"]) == ["Italy > Rome", "Songs > Rome"])
    }

    @Test func aLongNameGivesWayToThePartThatDiffers() {
        let name = "Summer holiday at the lake with the whole family"
        #expect(keywords(["Photographs of 2024 > \(name)", "Photographs of 2025 > \(name)"])
            == ["Photographs of 2024 > Summer holid…hole family", "Photographs of 2025 > Summer holid…hole family"])
    }

    @Test func aPointOfTheCurveSaysHowManyFoldersHoldWhat() throws {
        let series = series(["A", "B", "C", "D"])
        func text(_ place: Double) throws -> [String] {
            let point = try #require(series.curvePoint(nearestTo: place))
            return [StatisticsText.curveFolders(point, of: series), StatisticsText.curvePhotos(point)]
        }
        #expect(try text(0) == ["The largest folder (25%)", "40% of the photos"])
        #expect(try text(0.5) == ["The largest 2 folders (50%)", "70% of the photos"])
    }

    @Test(arguments: [
        (0, "0%"), (0.0001, "<0.1%"), (0.0035, "0.4%"), (0.0999, "10%"), (0.2, "20%"), (1, "100%"),
    ])
    func smallSharesHaveADigitAfterThePoint(share: Double, text: String) {
        #expect(StatisticsText.percent(share) == text)
    }

    @Test func theFindingsSayHowManyReachEightyPercent() {
        func series(_ counts: [Int]) -> ParetoSeries {
            ParetoSeries(categories: counts.enumerated().map { ParetoCategory(id: Int64($0), label: "\($0)", count: $1) })
        }
        #expect(StatisticsText.keywordFinding(series([5, 4, 1])) == "2 of 3 keywords cover 80% of all uses of keywords.")
        #expect(StatisticsText.keywordFinding(series([9, 1])) == "1 of 2 keywords covers 80% of all uses of keywords.")
        #expect(StatisticsText.folderFinding(series([5, 4, 1, 1])) == "The largest 2 folders (50%) hold 80% of the photos.")
        #expect(StatisticsText.folderFinding(series([9, 1])) == "The largest folder (50%) holds 80% of the photos.")
    }

    @Test(arguments: [
        (Int64(1), "1 B"), (300, "300 B"), (1_000, "1 kB"), (300_000, "300 kB"), (1_000_000, "1 MB"),
        (30_000_000_000, "30 GB"), (.max, "9.2 EB"),
    ])
    func theEdgesOfTheHistogramAreShort(bytes: Int64, text: String) {
        #expect(StatisticsText.binEdge(bytes) == text)
    }

    @Test func aBarSaysItsRangeNumberAndShare() {
        let bin = FileSizeBin(index: 0, lowerBound: 100_000, upperBound: 300_000, count: 1)
        #expect(StatisticsText.binRange(bin) == "100 kB to 300 kB")
        #expect(StatisticsText.binCount(bin, of: 4, .photos) == "1 photo · 25%")
        #expect(StatisticsText.binCount(bin, of: 4, .videos) == "1 video · 25%")
        let empty = FileSizeBin(index: 0, lowerBound: 1, upperBound: 3, count: 0)
        #expect(StatisticsText.binCount(empty, of: 4, .videos) == "0 videos · 0%")
    }
}

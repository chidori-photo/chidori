#if DEBUG
import Foundation
import ChidoriDomain

extension PreviewFixtures {
    /// Made-up numbers for the Statistics window previews.
    static func statisticsReport() -> StatisticsReport {
        let keywords = ParetoSeries(categories: [
            .init(id: 1, label: "Italy > Rome", count: 482_000),
            .init(id: 2, label: "Family", count: 391_000),
            .init(id: 3, label: "Italy", count: 356_000),
            .init(id: 4, label: "Travel", count: 298_000),
            .init(id: 5, label: "Mountains", count: 214_000),
            .init(id: 6, label: "Food", count: 167_000),
            .init(id: 7, label: "Italy > Florence", count: 129_000),
            .init(id: 8, label: "Garden", count: 88_000),
            .init(id: 9, label: "Cats", count: 51_000),
            .init(id: 10, label: "Holidays", count: 37_000),
        ], limit: 8)
        let folders = ParetoSeries(categories: [
            .init(id: 11, label: "Library/Trips/Italy/Rome", count: 124_000),
            .init(id: 12, label: "Library/Family", count: 98_000),
            .init(id: 13, label: "Library/Trips/Italy/Florence", count: 71_000),
            .init(id: 14, label: "Library/Garden", count: 54_000),
            .init(id: 15, label: "Library/Mountains", count: 43_000),
            .init(id: 16, label: "Library/Food", count: 31_000),
            .init(id: 17, label: "Library/Archive", count: 22_000),
        ], limit: 8)
        var sizes: [Int64] = []
        sizes.reserveCapacity(5_000)
        for number in 0..<5_000 {
            let base: Int64 = 800_000
            let spread: Int64 = Int64(number % 40) * 350_000
            let larger: Int64 = Int64(number % 7) * 2_400_000
            sizes.append(base + spread + larger)
        }
        return StatisticsReport(
            totals: LibraryTotals(
                photos: 3_482_141,
                videos: 17_859,
                sizeInBytes: 642_000_000_000,
                folders: 12_480,
                annotated: 1_924_604
            ),
            keywords: keywords,
            folders: folders,
            fileSizes: FileSizeStatistics(sizes: sizes)
        )
    }
}
#endif

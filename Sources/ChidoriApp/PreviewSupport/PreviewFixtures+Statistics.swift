#if DEBUG
import Foundation
import ChidoriDomain

extension PreviewFixtures {
    /// Made-up numbers for the Statistics window, in the shape of a large library: a chart that
    /// is right for ten folders can be useless for tens of thousands.
    static func statisticsReport() -> StatisticsReport {
        let folders = statisticsFolders()
        let videos = 18_000
        let photoSizes = statisticsFileSizes(
            fileCount: folders.totalCount - videos, median: 400_000, spread: (0.5, 0.6))
        let videoSizes = statisticsFileSizes(fileCount: videos, median: 45_000_000, spread: (0.6, 0.6))
        return StatisticsReport(
            totals: LibraryTotals(
                photos: folders.totalCount - videos,
                videos: videos,
                sizeInBytes: Int64(photoSizes.totalBytes + videoSizes.totalBytes),
                folders: 48_000,
                annotated: 310_000,
                withKeyword: 268_000
            ),
            keywords: statisticsKeywords(),
            folders: folders,
            photoSizes: FileSizeStatistics(photoSizes),
            videoSizes: FileSizeStatistics(videoSizes)
        )
    }

    /// A few large folders and very many small ones. Two are called the same, and one has a long name.
    private static func statisticsFolders() -> ParetoSeries {
        let largest = [
            "Library/Trips/Photographs/2024/Rome", "Library/Family", "Library/Trips/Photographs/2025/Rome",
            "Library/Scans/Scans from the green album, not sorted yet, second box from the attic",
            "Library/Garden", "Library/Mountains", "Library/Trips/Italy/Florence", "Library/Food",
            "Library/京都で見た秋の紅葉と古いお寺の写真", "Library/Archive/Phone", "Library/Cats", "Library/Concerts",
        ]
        return ParetoSeries(categories: (0..<48_000).map { rank in
            ParetoCategory(
                id: Int64(rank + 1),
                label: rank < largest.count ? largest[rank] : "Library/Archive/Album \(rank)",
                // About 3.5 million together.
                count: 1 + 510_000 / (rank + 60))
        })
    }

    /// About 100 keywords, a few of them inside others.
    private static func statisticsKeywords() -> ParetoSeries {
        let largest = [
            "Family", "Italy > Rome", "Travel", "Mountains", "Italy", "Food", "Garden", "Italy > Florence",
            "Cats", "Holidays", "Concerts", "Trains",
        ]
        return ParetoSeries(categories: (0..<104).map { rank in
            ParetoCategory(
                id: Int64(rank + 1),
                label: rank < largest.count ? largest[rank] : "Keyword \(rank)",
                count: Int(64_000 / pow(Double(rank + 1), 0.9)))
        })
    }

    /// Sizes around a median, over several powers of 10.
    ///
    /// - Parameter spread: How far the smaller and the larger half are spread.
    private static func statisticsFileSizes(
        fileCount: Int, median: Double, spread: (smaller: Double, larger: Double)
    ) -> FileSizeTally {
        var tally = FileSizeTally(fileCount: fileCount)
        let steps = 4_000
        for step in 0..<steps {
            let part = (Double(step) + 0.5) / Double(steps)
            let odds = part / (1 - part)
            let size = Int64(median * pow(odds, part < 0.5 ? spread.smaller : spread.larger))
            tally.add(size, count: fileCount * (step + 1) / steps - fileCount * step / steps)
        }
        return tally
    }
}
#endif

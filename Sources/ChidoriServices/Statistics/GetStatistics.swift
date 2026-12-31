import ChidoriDomain

/// Use case: work out the numbers and charts of the statistics window from one catalog read.
public struct GetStatistics: Sendable {
    private let catalog: any StatisticsCatalog

    public init(catalog: any StatisticsCatalog) {
        self.catalog = catalog
    }

    /// `@concurrent` runs the sorting and arithmetic off the main thread, whoever calls it.
    ///
    /// What takes long is the read, which canceling stops (`StatisticsCatalog`). The rest only
    /// sorts the folders and keywords, so looking between the steps is enough.
    @concurrent
    public func execute() async throws -> StatisticsReport {
        let raw = try await catalog.statistics()
        try Task.checkCancellation()
        let keywordLabels = Self.keywordLabels(raw.keywords)
        let keywords = ParetoSeries(categories: raw.keywords.map { keyword in
            ParetoCategory(
                id: keyword.keywordID,
                label: keywordLabels[keyword.keywordID] ?? keyword.name,
                count: keyword.photoCount
            )
        })
        try Task.checkCancellation()
        let folders = ParetoSeries(categories: raw.folders.map { folder in
            ParetoCategory(id: folder.folderID, label: folder.path, count: folder.photoCount)
        })
        try Task.checkCancellation()
        return StatisticsReport(
            totals: raw.totals,
            keywords: keywords,
            folders: folders,
            photoSizes: raw.photoSizes,
            videoSizes: raw.videoSizes
        )
    }

    /// Each keyword's name with those around it, such as `Italy > Rome`.
    static func keywordLabels(_ keywords: [KeywordPhotoStatistic]) -> [Int64: String] {
        var byID: [Int64: KeywordPhotoStatistic] = [:]
        byID.reserveCapacity(keywords.count)
        for keyword in keywords {
            byID[keyword.keywordID] = keyword
        }
        var labels: [Int64: String] = [:]
        for keyword in keywords {
            var names: [String] = []
            var seen: Set<Int64> = []
            var next: KeywordPhotoStatistic? = keyword
            // A damaged tree with a loop must not keep this waiting forever.
            while let current = next, seen.insert(current.keywordID).inserted {
                names.append(current.name)
                next = current.parentID.flatMap { byID[$0] }
            }
            labels[keyword.keywordID] = names.reversed().joined(separator: " > ")
        }
        return labels
    }
}

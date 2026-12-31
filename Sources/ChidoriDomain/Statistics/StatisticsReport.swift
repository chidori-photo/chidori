/// What the statistics window shows about the library, all from one read of the catalog.
public struct LibraryTotals: Equatable, Sendable {
    public let photos: Int
    public let videos: Int
    public let sizeInBytes: Int64
    /// Folders that aren't missing.
    public let folders: Int
    /// Photos and videos that have a label, a rating or keywords.
    public let annotated: Int
    /// Photos and videos that have at least one keyword.
    public let withKeyword: Int

    /// All photos and videos, of which the numbers above are parts.
    public var files: Int { photos + videos }
    public var withoutKeyword: Int { files - withKeyword }

    public init(photos: Int, videos: Int, sizeInBytes: Int64, folders: Int, annotated: Int, withKeyword: Int) {
        self.photos = photos
        self.videos = videos
        self.sizeInBytes = sizeInBytes
        self.folders = folders
        self.annotated = annotated
        self.withKeyword = withKeyword
    }
}

/// Everything the statistics window shows.
public struct StatisticsReport: Equatable, Sendable {
    public let totals: LibraryTotals
    public let keywords: ParetoSeries
    public let folders: ParetoSeries
    public let photoSizes: FileSizeStatistics
    public let videoSizes: FileSizeStatistics

    public init(
        totals: LibraryTotals,
        keywords: ParetoSeries,
        folders: ParetoSeries,
        photoSizes: FileSizeStatistics,
        videoSizes: FileSizeStatistics
    ) {
        self.totals = totals
        self.keywords = keywords
        self.folders = folders
        self.photoSizes = photoSizes
        self.videoSizes = videoSizes
    }
}

import ChidoriDomain

/// How many present photos and videos are directly in one folder.
public struct FolderPhotoStatistic: Equatable, Sendable {
    public let folderID: Int64
    public let path: String
    public let photoCount: Int

    public init(folderID: Int64, path: String, photoCount: Int) {
        self.folderID = folderID
        self.path = path
        self.photoCount = photoCount
    }
}

/// How many present photos and videos have one keyword itself. Those that only have a keyword
/// inside it don't count, unlike in the Keyword List: a photo of Rome would count for Italy too.
public struct KeywordPhotoStatistic: Equatable, Sendable {
    public let keywordID: Int64
    public let parentID: Int64?
    public let name: String
    public let photoCount: Int

    public init(keywordID: Int64, parentID: Int64?, name: String, photoCount: Int) {
        self.keywordID = keywordID
        self.parentID = parentID
        self.name = name
        self.photoCount = photoCount
    }
}

/// The raw numbers one read of the catalog gives for the statistics window.
public struct CatalogStatistics: Equatable, Sendable {
    public let totals: LibraryTotals
    /// Folders that have photos directly in them, by folder ID.
    public let folders: [FolderPhotoStatistic]
    /// All keywords, including those that no photo has.
    public let keywords: [KeywordPhotoStatistic]
    /// Of all photos that count. Worked out while reading, so that nobody ever holds a list of
    /// millions of sizes.
    public let photoSizes: FileSizeStatistics
    /// Of all videos that count.
    public let videoSizes: FileSizeStatistics

    public init(
        totals: LibraryTotals,
        folders: [FolderPhotoStatistic],
        keywords: [KeywordPhotoStatistic],
        photoSizes: FileSizeStatistics,
        videoSizes: FileSizeStatistics
    ) {
        self.totals = totals
        self.folders = folders
        self.keywords = keywords
        self.photoSizes = photoSizes
        self.videoSizes = videoSizes
    }
}

/// Reads statistics from the catalog. Only reads, all as of one moment.
public protocol StatisticsCatalog: Sendable {
    /// Canceling the task stops the read, which then throws any error.
    func statistics() async throws -> CatalogStatistics
}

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

/// How many present photos and videos have one keyword or one inside it.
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
    /// The file sizes of all photos and videos that count, in any order.
    public let fileSizes: [Int64]

    public init(
        totals: LibraryTotals,
        folders: [FolderPhotoStatistic],
        keywords: [KeywordPhotoStatistic],
        fileSizes: [Int64]
    ) {
        self.totals = totals
        self.folders = folders
        self.keywords = keywords
        self.fileSizes = fileSizes
    }
}

/// Reads statistics from the catalog. Only reads, all as of one moment.
public protocol StatisticsCatalog: Sendable {
    /// Canceling the task stops the read, which then throws any error.
    func statistics() async throws -> CatalogStatistics
}

import GRDB
import ChidoriDomain
import ChidoriServices

/// Reading the numbers behind the statistics window, from one snapshot of the catalog.
extension CatalogDatabase: StatisticsCatalog {
    public func statistics() async throws -> CatalogStatistics {
        // As for the other counts, the asynchronous read uses one of the pool's readers, so a
        // slow statistics read doesn't hold up labels or an opened folder, and canceling it
        // interrupts SQLite.
        try await readInterruptibly { db in
            let totalsAndSizes = try Self.statisticsTotals(db)
            let annotated: Int = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM media_items
                    WHERE is_missing = 0 AND kind <> 'unsupported' AND \(Self.isAnnotatedSQL)
                    """
            ) ?? 0
            let folders = try Self.statisticsFolders(db)
            let keywords = try Self.statisticsKeywords(db)
            return CatalogStatistics(
                totals: LibraryTotals(
                    photos: totalsAndSizes.photos,
                    videos: totalsAndSizes.videos,
                    sizeInBytes: totalsAndSizes.sizeInBytes,
                    folders: folders.count,
                    annotated: annotated
                ),
                folders: folders.statistics,
                keywords: keywords,
                fileSizes: totalsAndSizes.fileSizes
            )
        }
    }

    private static func statisticsTotals(
        _ db: Database
    ) throws -> (photos: Int, videos: Int, sizeInBytes: Int64, fileSizes: [Int64]) {
        var photos = 0
        var videos = 0
        var sizeInBytes: Int64 = 0
        var fileSizes: [Int64] = []
        let rows = try Row.fetchCursor(
            db,
            sql: """
                SELECT kind, file_size FROM media_items
                WHERE is_missing = 0 AND kind <> 'unsupported'
                """
        )
        var seen = 0
        while let row = try rows.next() {
            if seen & 0xFFF == 0 {
                try Task.checkCancellation()
            }
            seen += 1
            guard let kind = MediaKind(rawValue: row[0]) else {
                throw CatalogError.invalidStoredData
            }
            let size: Int64 = row[1]
            switch kind {
            case .photo: photos += 1
            case .video: videos += 1
            case .unsupported: continue
            }
            let (sum, overflow) = sizeInBytes.addingReportingOverflow(size)
            guard !overflow else {
                throw CatalogError.invalidStoredData
            }
            sizeInBytes = sum
            fileSizes.append(size)
        }
        return (photos, videos, sizeInBytes, fileSizes)
    }

    /// Counts the photos of each folder directly in it, from the covering index of the shuffles,
    /// without reading a single media item row.
    private static func statisticsFolders(
        _ db: Database
    ) throws -> (count: Int, statistics: [FolderPhotoStatistic]) {
        var paths: [Int64: String] = [:]
        let folders = try Row.fetchCursor(
            db, sql: "SELECT id, display_path FROM folders WHERE is_missing = 0 ORDER BY id"
        )
        while let row = try folders.next() {
            paths[row[0]] = row[1]
        }
        var statistics: [FolderPhotoStatistic] = []
        let counts = try Row.fetchCursor(db, sql: folderPhotoCountsSQL)
        while let row = try counts.next() {
            let folderID: Int64 = row[0]
            let photoCount: Int = row[1]
            guard photoCount > 0, let path = paths[folderID] else { continue }
            statistics.append(FolderPhotoStatistic(
                folderID: folderID, path: path, photoCount: photoCount
            ))
        }
        return (paths.count, statistics)
    }

    /// The photos and videos that count, grouped by the folder they are in. The index begins
    /// with the folder and has whether the file is missing and its kind, so SQLite reads only
    /// the index and needs no temporary sort.
    static let folderPhotoCountsSQL = """
        SELECT folder_id, COUNT(*) FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE is_missing = 0 AND kind <> 'unsupported'
        GROUP BY folder_id ORDER BY folder_id
        """

    /// Counts each keyword with those inside it, as the Keyword List does, and keeps its name.
    private static func statisticsKeywords(_ db: Database) throws -> [KeywordPhotoStatistic] {
        var keywords: [Keyword] = []
        let rows = try Row.fetchCursor(
            db, sql: "SELECT id, parent_id, name, canonical_name FROM keywords ORDER BY id"
        )
        while let row = try rows.next() {
            keywords.append(try Self.decodeKeyword(row))
        }
        let counts = try Self.keywordPhotoCounts(
            db, keywords: keywords.map { ($0.id, $0.parentID) }
        )
        return keywords.map { keyword in
            KeywordPhotoStatistic(
                keywordID: keyword.id,
                parentID: keyword.parentID,
                name: keyword.name.text,
                photoCount: counts[keyword.id] ?? 0
            )
        }
    }
}

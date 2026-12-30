import GRDB
import ChidoriDomain
import ChidoriServices

/// Reading the numbers behind the statistics window, from one snapshot of the catalog.
///
/// Every query reads an index that has all it asks for, in the order in which it groups. So
/// SQLite neither reads the much larger rows of the photos nor sorts millions of them.
extension CatalogDatabase: StatisticsCatalog {
    public func statistics() async throws -> CatalogStatistics {
        // As for the other counts, the asynchronous read uses one of the pool's readers, so a
        // slow statistics read doesn't hold up labels or an opened folder, and canceling it
        // interrupts SQLite.
        try await readInterruptibly { db in
            let photos = try Self.statisticsPhotos(db)
            let fileSizes = try Self.statisticsFileSizes(db, fileCount: photos.photos + photos.videos)
            guard let sizeInBytes = Int64(exactly: fileSizes.totalBytes) else {
                throw CatalogError.invalidStoredData
            }
            return CatalogStatistics(
                totals: LibraryTotals(
                    photos: photos.photos,
                    videos: photos.videos,
                    sizeInBytes: sizeInBytes,
                    folders: photos.folders,
                    annotated: photos.annotated
                ),
                folders: photos.ofFolders,
                keywords: try Self.statisticsKeywords(db),
                fileSizes: FileSizeStatistics(fileSizes)
            )
        }
    }

    private struct StatisticsPhotos {
        var photos = 0
        var videos = 0
        var annotated = 0
        /// All folders that aren't missing, also those without photos.
        var folders = 0
        var ofFolders: [FolderPhotoStatistic] = []
    }

    /// Counts the photos of each folder directly in it, and adds up those of the library.
    private static func statisticsPhotos(_ db: Database) throws -> StatisticsPhotos {
        var paths: [Int64: String] = [:]
        let folders = try Row.fetchCursor(db, sql: "SELECT id, display_path FROM folders WHERE is_missing = 0")
        while let row = try folders.next() {
            paths[row[0]] = row[1]
        }
        var result = StatisticsPhotos()
        result.folders = paths.count
        let counts = try Row.fetchCursor(db, sql: folderPhotoCountsSQL)
        while let row = try counts.next() {
            let count: Int = row[1]
            let videos: Int = row[2]
            result.photos += count - videos
            result.videos += videos
            result.annotated += row[3]
            let folderID: Int64 = row[0]
            guard let path = paths[folderID] else { continue }
            result.ofFolders.append(FolderPhotoStatistic(folderID: folderID, path: path, photoCount: count))
        }
        return result
    }

    /// The photos and videos that count, the videos among them, and those with a label, rating
    /// or keyword, by the folder they are in.
    static let folderPhotoCountsSQL = """
        SELECT folder_id, COUNT(*), SUM(kind = 'video'), SUM(\(isAnnotatedSQL))
        FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE is_missing = 0 AND kind <> 'unsupported'
        GROUP BY folder_id ORDER BY folder_id
        """

    /// Goes through the file sizes once, from the smallest to the largest, and keeps none.
    ///
    /// - Parameter fileCount: How many files count, from the same snapshot.
    private static func statisticsFileSizes(_ db: Database, fileCount: Int) throws -> FileSizeTally {
        var tally = FileSizeTally(fileCount: fileCount)
        let sizes = try Row.fetchCursor(db, sql: fileSizeCountsSQL)
        while let row = try sizes.next() {
            tally.add(row[0], count: row[1])
        }
        return tally
    }

    /// How many files that count have each size, the smallest first. The index of the sizes
    /// doesn't say what is missing or unsupported, but it has the item's ID, and SQLite makes the
    /// list of those that don't count only once. Asking the rows instead takes much longer
    /// (docs/benchmarks/photo-counts.md).
    static let fileSizeCountsSQL = """
        SELECT file_size, COUNT(*) FROM media_items INDEXED BY idx_media_items_file_size
        WHERE id NOT IN (\(uncountedItemsSQL))
        GROUP BY file_size ORDER BY file_size
        """

    /// Counts the photos that have each keyword itself, without those that only have one inside
    /// it, unlike the Keyword List.
    private static func statisticsKeywords(_ db: Database) throws -> [KeywordPhotoStatistic] {
        var counts: [Int64: Int] = [:]
        let links = try Row.fetchCursor(db, sql: keywordOwnPhotoCountsSQL)
        while let row = try links.next() {
            counts[row[0]] = row[1]
        }
        return try Row.fetchAll(db, sql: "SELECT id, parent_id, name FROM keywords ORDER BY id").map { row in
            KeywordPhotoStatistic(
                keywordID: row[0], parentID: row[1], name: row[2], photoCount: counts[row[0]] ?? 0)
        }
    }

    static let keywordOwnPhotoCountsSQL = """
        SELECT keyword_id, COUNT(*) FROM media_item_keywords INDEXED BY idx_media_item_keywords_keyword
        WHERE item_id NOT IN (\(uncountedItemsSQL))
        GROUP BY keyword_id ORDER BY keyword_id
        """
}

import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Media item reads for `CatalogDatabase`.
extension CatalogDatabase {
    /// Returns IDs for one folder in canonical-name then item-ID order using
    /// the covering folder/name index, without decoding model objects.
    public func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] {
        try mediaItemIDs(inFolder: folderID, sortedBy: .filename)
    }

    /// Returns IDs for one folder in the requested order using a covering
    /// folder index and no temporary sort.
    public func mediaItemIDs(
        inFolder folderID: Int64,
        sortedBy order: StoredSortOrder
    ) throws -> [Int64] {
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT \(Self.folderColumns)
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    return []
                }
                _ = try Self.decodeFolder(folderRow)
                return try Int64.fetchAll(
                    db,
                    sql: Self.mediaItemIDsSQL(sortedBy: order),
                    arguments: [folderID]
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Finds a folder's item IDs in one sort order. All paths in a folder start
    /// the same, so sorting by name is the same as sorting by path.
    static func mediaItemIDsSQL(sortedBy order: StoredSortOrder) -> String {
        let columns = switch order {
        case .filename: "canonical_name, id"
        case .captureDate: "capture_date DESC, canonical_name, id"
        case .dateModified: "modified_at DESC, canonical_name, id"
        case .dateAdded: "date_added DESC, canonical_name, id"
        }
        return "SELECT id FROM media_items WHERE folder_id = ? ORDER BY \(columns)"
    }

    /// How many random IDs the connection check tries at once. If only one ID in
    /// 200 belongs to a suitable item, that still finds one 99 % of the time.
    private static let triedIDCount = 1_000

    /// Returns the path of a random present item, for the connection check to
    /// read.
    ///
    /// It draws many IDs between the lowest and the highest one, and takes the
    /// first that belongs to a suitable item. So each such item is equally likely,
    /// whatever gaps the IDs have. Taking the next item after a single random ID
    /// instead would favor the one after a gap or after many missing items. Only
    /// if none of the IDs fits, because almost no item is suitable, it does that.
    ///
    /// Empty files are left out because reading one proves nothing, and
    /// unsupported ones because they may be unreadable: one without permission
    /// would look like a disconnect every time.
    public func randomPresentItemPath(
        using random: inout SplitMix64,
        outside folderIDs: [Int64],
        notDirectlyIn folderID: Int64?
    ) throws -> RelativePath? {
        do {
            let excluded = try Self.json(folderIDs)
            // One read for everything, so the catalog can't change in between.
            return try dbQueue.read { db in
                // Two subqueries, because SQLite uses the order of the IDs only
                // for a query with a single MIN or MAX.
                guard let bounds = try Row.fetchOne(db, sql: """
                    SELECT (SELECT MIN(id) FROM media_items) AS low, (SELECT MAX(id) FROM media_items) AS high
                    """), let low: Int64 = bounds["low"], let high: Int64 = bounds["high"] else {
                    return nil
                }
                let ids = (0..<Self.triedIDCount).map { _ in Int64.random(in: low...high, using: &random) }
                let start = Int64.random(in: low...high, using: &random)
                let stored = try String.fetchOne(
                    db,
                    sql: Self.presentItemPathSQL(amongIDs: true),
                    arguments: [excluded, Self.json(ids), folderID, folderID]
                ) ?? String.fetchOne(
                    db,
                    sql: Self.presentItemPathSQL(amongIDs: false),
                    arguments: [excluded, start, high, folderID, folderID]
                ) ?? String.fetchOne(
                    db,
                    sql: Self.presentItemPathSQL(amongIDs: false),
                    // From the lowest one again. No item is read twice.
                    arguments: [excluded, low, start - 1, folderID, folderID]
                )
                return try stored.map { stored in
                    guard let path = try? RelativePath(stored) else {
                        throw CatalogError.invalidStoredData
                    }
                    return path
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// An SQL argument can't be a list, so a list of IDs is passed as a JSON
    /// array, which `json_each` turns into rows.
    static func json(_ ids: [Int64]) throws -> String {
        String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
    }

    /// Finds the path of a suitable item. Its arguments are a JSON array with the
    /// IDs of the folders to leave out, where to look, and the folder whose own
    /// items to leave out, or nil, twice. Where to look is a JSON array of item
    /// IDs, or the lowest and the highest ID for the first item in between.
    ///
    /// `WITH RECURSIVE` first collects those folders and everything below them.
    /// SQLite does that once and then looks up each item's folder in the result.
    /// Comparing each item with every folder to leave out would take minutes if
    /// there are many of both.
    ///
    /// `CROSS JOIN` is SQLite's way to fix the order: go through the items by ID
    /// and look up each one's folder, instead of the other way round.
    static func presentItemPathSQL(amongIDs: Bool) -> String {
        """
        WITH RECURSIVE excluded(folder_id) AS (
            SELECT value FROM json_each(?)
            UNION
            SELECT folders.id FROM folders
            JOIN excluded ON folders.parent_id = excluded.folder_id
        )
        SELECT folders.display_path || '/' || media_items.display_name
        FROM \(amongIDs ? "json_each(?) AS tried CROSS JOIN media_items ON media_items.id = tried.value" : "media_items")
        CROSS JOIN folders ON folders.id = media_items.folder_id
        WHERE \(amongIDs ? "" : "media_items.id BETWEEN ? AND ? AND") media_items.is_missing = 0
          AND media_items.file_size > 0 AND media_items.kind <> 'unsupported'
          AND (? IS NULL OR media_items.folder_id <> ?)
          AND media_items.folder_id NOT IN (SELECT folder_id FROM excluded)
        \(amongIDs ? "" : "ORDER BY media_items.id") LIMIT 1
        """
    }

    /// Reads media items by catalog ID in bounded chunks, validating each
    /// row and its containing folder as stored data.
    public func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        let uniqueIDs = Array(Set(ids.filter { $0 > 0 })).sorted()
        guard !uniqueIDs.isEmpty else {
            return []
        }
        do {
            return try dbQueue.read { db in
                try Self.fetchMediaItems(db, ids: uniqueIDs)
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads the items with these IDs that exist, inside a transaction. The IDs have to
    /// be sorted, and so are the items.
    static func fetchMediaItems(_ db: Database, ids: [Int64]) throws -> [MediaItem] {
        var items: [MediaItem] = []
        items.reserveCapacity(ids.count)
        var folders: [Int64: Folder] = [:]
        for start in stride(from: 0, to: ids.count, by: 400) {
            let chunk = ids[start..<min(start + 400, ids.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    SELECT \(mediaItemColumns)
                    FROM media_items
                    WHERE id IN (\(placeholders))
                    ORDER BY id
                    """,
                arguments: StatementArguments(chunk)
            )
            while let row = try rows.next() {
                items.append(try decodeMediaItem(row, db, folders: &folders))
            }
        }
        return items
    }

    public func hasPhotosInSubfolders(of folderID: Int64) throws -> Bool {
        do {
            return try dbQueue.read { db in
                try Bool.fetchOne(db, sql: Self.photosInSubfoldersSQL, arguments: [folderID, true]) ?? false
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Goes through the folders one by one and stops at the first photo. It takes longest where
    /// there are none, or only after many unsupported files, which are in the same index: up to
    /// a quarter of a second for 40,000 folders with 3.5 million files.
    static let photosInSubfoldersSQL = """
        \(insideSQL)
        SELECT EXISTS (
            SELECT 1 FROM inside
            CROSS JOIN media_items AS items INDEXED BY idx_media_items_shuffle
                ON items.folder_id = inside.folder_id
            WHERE inside.folder_id <> ?1 AND items.is_missing = 0 AND items.kind <> 'unsupported'
        )
        """

    public func photoAndVideoCount(inFolders folderIDs: [Int64]) throws -> Int {
        do {
            let folders = try Self.json(folderIDs)
            return try dbQueue.read { db in
                try Int.fetchOne(db, sql: Self.photoAndVideoCountSQL, arguments: [folders]) ?? 0
            }
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// The index of the shuffles has all that is asked for, so no item is read itself.
    static let photoAndVideoCountSQL = """
        SELECT COUNT(*) FROM media_items INDEXED BY idx_media_items_shuffle
        WHERE folder_id IN (SELECT value FROM json_each(?)) AND is_missing = 0 AND kind <> 'unsupported'
        """

    /// Reads every media item in a folder ordered by stable ID, validating
    /// stored metadata/name consistency instead of repairing corrupt rows.
    public func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT \(Self.folderColumns)
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    return []
                }
                let folder = try Self.decodeFolder(folderRow)
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT \(Self.mediaItemColumns)
                        FROM media_items WHERE folder_id = ? ORDER BY id
                        """,
                    arguments: [folderID]
                )
                return try rows.map { try Self.decodeMediaItem($0, in: folder) }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}

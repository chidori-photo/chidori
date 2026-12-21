import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Media item reads for `CatalogDatabase`.
extension CatalogDatabase {
    /// Returns IDs for one folder in canonical-path then item-ID order using
    /// the covering folder/canonical index, without decoding model objects.
    public func mediaItemIDs(inFolder folderID: Int64) throws -> [Int64] {
        try mediaItemIDs(inFolder: folderID, sortedBy: .filename)
    }

    /// Returns IDs for one folder in the requested order using a covering
    /// folder index and no temporary sort.
    public func mediaItemIDs(
        inFolder folderID: Int64,
        sortedBy order: FolderSortOrder
    ) throws -> [Int64] {
        let ordering: String
        switch order {
        case .filename:
            ordering = "ORDER BY canonical_key, id"
        case .captureDate:
            ordering = "ORDER BY capture_date DESC, canonical_key, id"
        case .dateAdded:
            ordering = "ORDER BY date_added DESC, canonical_key, id"
        case .random:
            ordering = "ORDER BY random_key, id"
        }
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
                        FROM folders WHERE id = ? LIMIT 1
                        """,
                    arguments: [folderID]
                ) else {
                    return []
                }
                _ = try Self.decodeFolder(folderRow)
                return try Int64.fetchAll(
                    db,
                    sql: """
                        SELECT id FROM media_items
                        WHERE folder_id = ?
                        \(ordering)
                        """,
                    arguments: [folderID]
                )
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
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
                var byID: [Int64: MediaItem] = [:]
                var folders: [Int64: Folder] = [:]
                var start = 0
                while start < uniqueIDs.count {
                    let end = min(start + 400, uniqueIDs.count)
                    let chunk = Array(uniqueIDs[start..<end])
                    let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT id, volume_id, folder_id, kind, display_name, display_path,
                                   canonical_key, random_key, capture_date, width, height,
                                   orientation, duration_ms, codec, file_size, modified_at,
                                   date_added, quick_hash, is_missing, is_provisional, color_label
                            FROM media_items
                            WHERE id IN (\(placeholders))
                            ORDER BY id
                            """,
                        arguments: StatementArguments(chunk)
                    )
                    for row in rows {
                        let item = try Self.decodeMediaItem(row)
                        let folder: Folder
                        if let cached = folders[item.folderID] {
                            folder = cached
                        } else {
                            guard let folderRow = try Row.fetchOne(
                                db,
                                sql: """
                                    SELECT id, volume_id, parent_id, display_name, display_path,
                                           canonical_key, index_state, color_label
                                    FROM folders WHERE id = ? LIMIT 1
                                    """,
                                arguments: [item.folderID]
                            ) else {
                                throw CatalogError.invalidStoredData
                            }
                            let decoded = try Self.decodeFolder(folderRow)
                            folders[item.folderID] = decoded
                            folder = decoded
                        }
                        guard item.folderID == folder.id,
                              item.volumeID == folder.volumeID,
                              item.path.isDirectChild(of: folder.path) else {
                            throw CatalogError.invalidStoredData
                        }
                        byID[item.id] = item
                    }
                    start = end
                }
                return byID.values.sorted { $0.id < $1.id }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }

    /// Reads every media item in a folder ordered by stable ID, validating
    /// stored metadata/path consistency instead of repairing corrupt rows.
    public func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        do {
            return try dbQueue.read { db in
                guard let folderRow = try Row.fetchOne(
                    db,
                    sql: """
                        SELECT id, volume_id, parent_id, display_name, display_path,
                               canonical_key, index_state, color_label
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
                        SELECT id, volume_id, folder_id, kind, display_name, display_path,
                               canonical_key, random_key, capture_date, width, height,
                               orientation, duration_ms, codec, file_size, modified_at,
                               date_added, quick_hash, is_missing, is_provisional, color_label
                        FROM media_items WHERE folder_id = ? ORDER BY id
                        """,
                    arguments: [folderID]
                )
                return try rows.map { row in
                    let item = try Self.decodeMediaItem(row)
                    // Stored items must still belong to this exact folder path;
                    // a mismatched parent folder is corrupt stored data.
                    guard item.folderID == folderID,
                          item.path.isDirectChild(of: folder.path) else {
                        throw CatalogError.invalidStoredData
                    }
                    return item
                }
            }
        } catch let error as CatalogError {
            throw error
        } catch {
            throw CatalogError.storageFailure
        }
    }
}

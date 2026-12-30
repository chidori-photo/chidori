import GRDB
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriPersistence

/// States that tests write directly into the catalog.
extension CatalogDatabase {
    func setContentFingerprint(
        folderID: Int64,
        canonicalKey: String,
        fingerprint: ContentFingerprint
    ) throws {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE media_items SET quick_hash = ?
                    WHERE folder_id = ? AND canonical_name = ?
                    """,
                arguments: [
                    CatalogDatabase.quickHash(of: fingerprint),
                    folderID,
                    try RelativePath(canonicalKey).canonicalName,
                ]
            )
        }
    }

    /// Puts a folder inside another one without checking anything. No command of the catalog can
    /// cause that.
    func putFolder(_ folderID: Int64, inside parentID: Int64) throws {
        try write { db in
            try db.execute(
                sql: "UPDATE folders SET parent_id = ? WHERE id = ?", arguments: [parentID, folderID])
        }
    }

    /// Adds a folder in any state.
    func seedFolder(parentID: Int64?, path: String, indexState: IndexState) throws -> Folder {
        let relative = try RelativePath(path)
        return try write { db in
            let volumeID: Int64
            if let parentID {
                guard let row = try Row.fetchOne(
                    db,
                    sql: "SELECT volume_id FROM folders WHERE id = ? LIMIT 1",
                    arguments: [parentID]
                ) else {
                    throw CatalogError.folderNotFound(parentID)
                }
                volumeID = row["volume_id"]
            } else {
                guard let id = try Int64.fetchOne(
                    db,
                    sql: "SELECT volume_id FROM folders WHERE parent_id IS NULL LIMIT 1"
                ) else {
                    throw CatalogError.rootFolderNotFound
                }
                volumeID = id
            }
            let lastCheckedAt: Int64? = indexState == .indexed ? 1_000 : nil
            try db.execute(
                sql: """
                    INSERT INTO folders
                        (volume_id, parent_id, display_name, display_path, canonical_key, index_state,
                         last_checked_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    volumeID,
                    parentID,
                    relative.lastComponent,
                    relative.displayPath,
                    relative.canonicalKey,
                    indexState.rawValue,
                    lastCheckedAt,
                ]
            )
            return try Folder(
                id: db.lastInsertedRowID,
                volumeID: volumeID,
                parentID: parentID,
                path: relative,
                indexState: indexState,
                lastCheckedAt: lastCheckedAt
            )
        }
    }
}

extension MediaItem {
    /// The same item, apart from what is given here.
    func copy(
        path: RelativePath? = nil, contentFingerprint: ContentFingerprint? = nil, isMissing: Bool? = nil,
        isProvisional: Bool? = nil
    ) throws -> MediaItem {
        try MediaItem(
            id: id,
            volumeID: volumeID,
            folderID: folderID,
            kind: kind,
            path: path ?? self.path,
            metadata: metadata,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: contentFingerprint ?? self.contentFingerprint,
            isMissing: isMissing ?? self.isMissing,
            isProvisional: isProvisional ?? self.isProvisional,
            colorLabel: colorLabel,
            rating: rating,
            hasKeywords: hasKeywords,
            otherName: otherName
        )
    }
}

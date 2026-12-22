import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Stored media item decoding shared by catalog media extensions.
extension CatalogDatabase {
    /// The columns `decodeMediaItem` needs, for the `SELECT` of every item query.
    static let mediaItemColumns = """
        id, folder_id, kind, display_name, canonical_name,
        capture_date, width, height,
        orientation, duration_ms, codec, file_size, modified_at,
        date_added, quick_hash, is_missing, is_provisional, color_label, other_name,
        replaced_size, replaced_hash
        """

    /// Decodes an item whose folder isn't known yet. It reads each folder only
    /// once and keeps it in `folders`, so pass the same dictionary for all items
    /// of a transaction. `inout` lets this function add to the caller's copy.
    static func decodeMediaItem(
        _ row: Row,
        _ db: Database,
        folders: inout [Int64: Folder]
    ) throws -> MediaItem {
        let folderID: Int64 = row["folder_id"]
        if let folder = folders[folderID] {
            return try decodeMediaItem(row, in: folder)
        }
        guard let folderRow = try Row.fetchOne(
            db,
            sql: "SELECT \(folderColumns) FROM folders WHERE id = ?",
            arguments: [folderID]
        ) else {
            throw CatalogError.invalidStoredData
        }
        let folder = try decodeFolder(folderRow)
        folders[folderID] = folder
        return try decodeMediaItem(row, in: folder)
    }

    /// Validates and decodes one stored media item row. The row has only the
    /// item's name; its volume and the rest of its path come from `folder`.
    static func decodeMediaItem(_ row: Row, in folder: Folder) throws -> MediaItem {
        let id: Int64 = row["id"]
        let kindRaw: String = row["kind"]
        let displayName: String = row["display_name"]
        let canonicalName: String = row["canonical_name"]
        let captureDate: Int64? = row["capture_date"]
        let width: Int? = row["width"]
        let height: Int? = row["height"]
        let orientationRaw: Int? = row["orientation"]
        let durationMilliseconds: Int64? = row["duration_ms"]
        let codec: String? = row["codec"]
        let fileSize: Int64 = row["file_size"]
        let modifiedAt: Int64 = row["modified_at"]
        let dateAdded: Int64 = row["date_added"]
        let quickHash: Data? = row["quick_hash"]
        let replacedSize: Int64? = row["replaced_size"]
        let replacedHash: Data? = row["replaced_hash"]
        let isMissingValue: DatabaseValue = row["is_missing"]
        guard let isMissingRaw = Int.fromDatabaseValue(isMissingValue),
              isMissingRaw == 0 || isMissingRaw == 1 else {
            throw CatalogError.invalidStoredData
        }
        let isProvisionalValue: DatabaseValue = row["is_provisional"]
        guard let isProvisionalRaw = Int.fromDatabaseValue(isProvisionalValue),
              isProvisionalRaw == 0 || isProvisionalRaw == 1 else {
            throw CatalogError.invalidStoredData
        }
        let colorLabelRaw: String? = row["color_label"]
        let colorLabel: Label?
        if let colorLabelRaw {
            guard let decoded = Label(rawValue: colorLabelRaw) else {
                throw CatalogError.invalidStoredData
            }
            colorLabel = decoded
        } else {
            colorLabel = nil
        }

        let displayPath = folder.path.displayPath + "/" + displayName
        let path: RelativePath
        do {
            path = try RelativePath(displayPath)
        } catch {
            throw CatalogError.invalidStoredData
        }
        guard id > 0,
              fileSize >= 0,
              path.displayPath == displayPath,
              path.canonicalKey == folder.path.canonicalKey + "/" + canonicalName,
              displayName == path.lastComponent,
              let kind = MediaKind(rawValue: kindRaw) else {
            throw CatalogError.invalidStoredData
        }

        let metadata: TechnicalMetadata
        switch kind {
        case .photo:
            guard durationMilliseconds == nil, codec == nil else {
                throw CatalogError.invalidStoredData
            }
            let orientation: PhotoOrientation?
            if let orientationRaw {
                guard let decoded = PhotoOrientation(rawValue: orientationRaw) else {
                    throw CatalogError.invalidStoredData
                }
                orientation = decoded
            } else {
                orientation = nil
            }
            do {
                metadata = .photo(try PhotoMetadata(
                    captureDate: captureDate,
                    width: width,
                    height: height,
                    orientation: orientation
                ))
            } catch {
                throw CatalogError.invalidStoredData
            }
        case .video:
            guard orientationRaw == nil else {
                throw CatalogError.invalidStoredData
            }
            do {
                metadata = .video(try VideoMetadata(
                    captureDate: captureDate,
                    width: width,
                    height: height,
                    durationMilliseconds: durationMilliseconds,
                    codec: codec
                ))
            } catch {
                throw CatalogError.invalidStoredData
            }
        case .unsupported:
            guard captureDate == nil,
                  width == nil,
                  height == nil,
                  orientationRaw == nil,
                  durationMilliseconds == nil,
                  codec == nil else {
                throw CatalogError.invalidStoredData
            }
            metadata = .unsupported
        }

        let fingerprint: ContentFingerprint?
        if let quickHash {
            do {
                fingerprint = try ContentFingerprint(fileSize: fileSize, sha256: hexText(quickHash))
            } catch {
                throw CatalogError.invalidStoredData
            }
        } else {
            fingerprint = nil
        }
        let replacedFingerprint: ContentFingerprint?
        switch (replacedSize, replacedHash) {
        case (nil, nil):
            replacedFingerprint = nil
        case let (size?, hash?) where size >= 0:
            do {
                replacedFingerprint = try ContentFingerprint(
                    fileSize: size,
                    sha256: hexText(hash)
                )
            } catch {
                throw CatalogError.invalidStoredData
            }
        default:
            throw CatalogError.invalidStoredData
        }

        do {
            return try MediaItem(
                id: id,
                volumeID: folder.volumeID,
                folderID: folder.id,
                kind: kind,
                path: path,
                metadata: metadata,
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                dateAdded: dateAdded,
                contentFingerprint: fingerprint,
                isMissing: isMissingRaw == 1,
                isProvisional: isProvisionalRaw == 1,
                colorLabel: colorLabel,
                otherName: row["other_name"],
                replacedFingerprint: replacedFingerprint
            )
        } catch {
            throw CatalogError.invalidStoredData
        }
    }

    /// The name part of a path's canonical key, for `canonical_name`.
    ///
    /// It looks for the last `/` as a byte: as a `Character`, a slash followed
    /// by a combining mark would count as one other character.
    static func canonicalName(of path: RelativePath) -> String {
        let key = path.canonicalKey
        guard let slash = key.utf8.lastIndex(of: UInt8(ascii: "/")) else {
            return key
        }
        return String(key[key.utf8.index(after: slash)...])
    }

    /// The 32 bytes that a fingerprint writes as 64 hexadecimal digits, for
    /// `quick_hash`. The catalog keeps bytes, because they take half the space.
    static func quickHash(of fingerprint: ContentFingerprint?) -> Data? {
        guard let fingerprint else {
            return nil
        }
        // `ContentFingerprint` allows only the digits 0 to 9 and a to f.
        let digits = fingerprint.sha256.utf8.map { byte in
            byte < UInt8(ascii: "a") ? byte - UInt8(ascii: "0") : byte - UInt8(ascii: "a") + 10
        }
        return Data(stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
    }

    private static func hexText(_ bytes: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
}

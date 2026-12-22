import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Stored media item decoding shared by catalog media extensions.
extension CatalogDatabase {
    /// The columns `decodeMediaItem` needs, for the `SELECT` of every item query.
    static let mediaItemColumns = """
        id, volume_id, folder_id, kind, display_name, display_path,
        canonical_key, random_key, capture_date, width, height,
        orientation, duration_ms, codec, file_size, modified_at,
        date_added, quick_hash, is_missing, is_provisional, color_label, other_name
        """

    /// Validates and decodes one stored media item row.
    static func decodeMediaItem(_ row: Row) throws -> MediaItem {
        let id: Int64 = row["id"]
        let volumeID: Int64 = row["volume_id"]
        let folderID: Int64 = row["folder_id"]
        let kindRaw: String = row["kind"]
        let displayName: String = row["display_name"]
        let displayPath: String = row["display_path"]
        let canonicalKey: String = row["canonical_key"]
        let randomRaw: Int64 = row["random_key"]
        let captureDate: Int64? = row["capture_date"]
        let width: Int? = row["width"]
        let height: Int? = row["height"]
        let orientationRaw: Int? = row["orientation"]
        let durationMilliseconds: Int64? = row["duration_ms"]
        let codec: String? = row["codec"]
        let fileSize: Int64 = row["file_size"]
        let modifiedAt: Int64 = row["modified_at"]
        let dateAdded: Int64 = row["date_added"]
        let quickHash: String? = row["quick_hash"]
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

        let path: RelativePath
        do {
            path = try RelativePath(displayPath)
        } catch {
            throw CatalogError.invalidStoredData
        }
        guard id > 0,
              volumeID > 0,
              folderID > 0,
              fileSize >= 0,
              path.displayPath == displayPath,
              path.canonicalKey == canonicalKey,
              displayName == path.lastComponent,
              let kind = MediaKind(rawValue: kindRaw),
              let randomKey = RandomKey(randomRaw) else {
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
                fingerprint = try ContentFingerprint(fileSize: fileSize, sha256: quickHash)
            } catch {
                throw CatalogError.invalidStoredData
            }
        } else {
            fingerprint = nil
        }

        do {
            return try MediaItem(
                id: id,
                volumeID: volumeID,
                folderID: folderID,
                kind: kind,
                path: path,
                randomKey: randomKey,
                metadata: metadata,
                fileSize: fileSize,
                modifiedAt: modifiedAt,
                dateAdded: dateAdded,
                contentFingerprint: fingerprint,
                isMissing: isMissingRaw == 1,
                isProvisional: isProvisionalRaw == 1,
                colorLabel: colorLabel,
                otherName: row["other_name"]
            )
        } catch {
            throw CatalogError.invalidStoredData
        }
    }
}

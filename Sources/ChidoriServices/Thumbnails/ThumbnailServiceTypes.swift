import Foundation
import ChidoriDomain

/// Scheduling priority for thumbnail generation. Visible cells go before
/// prefetched cells when the bounded generation pool is full.
public enum ThumbnailPriority: Int, Sendable, Comparable {
    case prefetch = 0
    case visible = 1

    public static func < (lhs: ThumbnailPriority, rhs: ThumbnailPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Typed failures produced by thumbnail service validation.
public enum ThumbnailServiceError: Error, Equatable, Sendable {
    /// The request has an invalid item ID, path, volume, size or edit version.
    case invalidRequest
    /// The generator returned bytes that are not a complete JPEG.
    case invalidThumbnailData
    /// The item's volume is not currently mounted.
    case volumeUnavailable
}

/// Everything the thumbnail service needs to derive a cache key and generate one thumbnail.
public struct ThumbnailRequest: Hashable, Sendable {
    public let itemID: Int64
    public let kind: MediaKind
    public let absolutePath: String
    /// Where the volume is mounted that has `absolutePath`. For a library on the Mac's own disk, it is "/".
    public let mountPath: String
    public let volumeID: Int64
    public let relativePath: RelativePath
    public let fileSize: Int64
    public let modifiedAt: Int64
    public let editVersion: Int64

    public init(
        itemID: Int64,
        kind: MediaKind,
        absolutePath: String,
        mountPath: String,
        volumeID: Int64,
        relativePath: RelativePath,
        fileSize: Int64,
        modifiedAt: Int64,
        editVersion: Int64
    ) throws {
        guard itemID > 0,
              !absolutePath.isEmpty,
              volumeID > 0,
              fileSize >= 0,
              editVersion >= 0 else {
            throw ThumbnailServiceError.invalidRequest
        }
        self.itemID = itemID
        self.kind = kind
        self.absolutePath = absolutePath
        self.mountPath = mountPath
        self.volumeID = volumeID
        self.relativePath = relativePath
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.editVersion = editVersion
    }

    /// The size and time that the catalog has.
    var knownFile: PictureSource.SeenFile { PictureSource.SeenFile(size: fileSize, modifiedAt: modifiedAt) }
}

/// Result of a thumbnail request, including whether the bytes came from cache.
public struct ThumbnailResult: Equatable, Sendable {
    public let data: Data
    public let key: ThumbnailKey
    public let cacheHit: Bool
    /// Whether it shows the photo that the catalog knows.
    public let source: PictureSource

    public init(data: Data, key: ThumbnailKey, cacheHit: Bool, source: PictureSource = .knownFile) {
        self.data = data
        self.key = key
        self.cacheHit = cacheHit
        self.source = source
    }
}

/// Coordinates on-demand thumbnail generation, caching, access tracking and eviction.
///
/// The actor serializes scheduling, in-flight sharing, cache index writes and
/// eviction decisions. Generation itself runs on the threads of a `NASReader`,
/// whose limits bound it and which starts visible requests before prefetched
/// ones. Identical in-flight keys share one job, and cancelling the last waiter
/// cancels queued or active work.

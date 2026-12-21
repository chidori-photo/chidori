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
}

/// Everything the thumbnail service needs to derive a cache key and generate one thumbnail.
public struct ThumbnailRequest: Hashable, Sendable {
    public let itemID: Int64
    public let kind: MediaKind
    public let absolutePath: String
    public let volumeID: Int64
    public let relativePath: RelativePath
    public let fileSize: Int64
    public let modifiedAt: Int64
    public let editVersion: Int64

    public init(
        itemID: Int64,
        kind: MediaKind,
        absolutePath: String,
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
        self.volumeID = volumeID
        self.relativePath = relativePath
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.editVersion = editVersion
    }
}

/// Result of a thumbnail request, including whether the bytes came from cache.
public struct ThumbnailResult: Equatable, Sendable {
    public let data: Data
    public let key: ThumbnailKey
    public let cacheHit: Bool

    public init(data: Data, key: ThumbnailKey, cacheHit: Bool) {
        self.data = data
        self.key = key
        self.cacheHit = cacheHit
    }
}

/// Coordinates on-demand thumbnail generation, caching, access tracking and eviction.
public actor ThumbnailService {
    private let generator: any ThumbnailGenerator
    private let fileStore: any ThumbnailFileStore
    private let cacheIndex: any ThumbnailCacheIndex
    private let clock: any CatalogClock
    private let budget: ThumbnailCacheBudget
    private let spec: ThumbnailSpec
    private let maxConcurrentGenerations: Int
    private let accessBatchSize: Int

    public init(
        generator: any ThumbnailGenerator,
        fileStore: any ThumbnailFileStore,
        cacheIndex: any ThumbnailCacheIndex,
        clock: any CatalogClock,
        budget: ThumbnailCacheBudget,
        spec: ThumbnailSpec = .current,
        maxConcurrentGenerations: Int = 4,
        accessBatchSize: Int = 32
    ) {
        self.generator = generator
        self.fileStore = fileStore
        self.cacheIndex = cacheIndex
        self.clock = clock
        self.budget = budget
        self.spec = spec
        self.maxConcurrentGenerations = max(1, maxConcurrentGenerations)
        self.accessBatchSize = max(1, accessBatchSize)
    }

    public func requestThumbnail(
        for request: ThumbnailRequest,
        priority: ThumbnailPriority = .visible
    ) async throws -> ThumbnailResult {
        throw ThumbnailServiceError.invalidThumbnailData
    }

    public func flushAccessUpdates() throws {
    }
}

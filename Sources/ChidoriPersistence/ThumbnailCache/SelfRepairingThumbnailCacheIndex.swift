import Foundation
import ChidoriDomain
import ChidoriServices

/// The thumbnail index in the cache's folder. Doesn't replace itself yet.
public final class SelfRepairingThumbnailCacheIndex: ThumbnailCacheIndex, Sendable {
    public static let fileName = "thumbnail-cache.sqlite"

    private let database: ThumbnailCacheDatabase

    public init(
        directory: URL,
        onReplacement: @escaping @Sendable (SelfRepairingThumbnailCacheIndex) -> Void
    ) throws {
        database = try ThumbnailCacheDatabase(
            path: directory.appendingPathComponent(Self.fileName, isDirectory: false).path)
    }

    // MARK: - ThumbnailCacheIndex

    public func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        try database.entry(for: key)
    }

    public func upsert(_ entry: ThumbnailCacheEntry) throws {
        try database.upsert(entry)
    }

    public func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
        try database.touch(keys: keys, at: timestamp)
    }

    public func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry] {
        try database.oldestEntries(limit: limit)
    }

    public func totalBytes() throws -> Int64 {
        try database.totalBytes()
    }

    public func remove(
        keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {
        try database.remove(keys: keys, deletingFile: deleteFile)
    }

    public func deleteUncountedFiles(
        of keys: [ThumbnailKey],
        deletingFile deleteFile: (ThumbnailKey) throws -> Void
    ) throws {}
}

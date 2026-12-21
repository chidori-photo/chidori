import Foundation
import GRDB
import ChidoriDomain
import ChidoriServices

/// Separate disposable SQLite database for the thumbnail cache index.
public final class ThumbnailCacheDatabase: ThumbnailCacheIndex, Sendable {
    private let dbQueue: DatabaseQueue

    public init(path: String) throws {
        self.dbQueue = try DatabaseQueue(path: path)
    }

    public func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry? {
        nil
    }

    public func upsert(_ entry: ThumbnailCacheEntry) throws {
    }

    public func touch(keys: [ThumbnailKey], at timestamp: Int64) throws {
    }

    public func entries() throws -> [ThumbnailCacheEntry] {
        []
    }

    public func totalBytes() throws -> Int64 {
        0
    }

    public func remove(keys: [ThumbnailKey]) throws {
    }
}

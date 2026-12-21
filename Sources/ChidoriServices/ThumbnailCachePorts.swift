import Foundation
import ChidoriDomain

/// Typed failures for the disposable thumbnail file cache and cache index.
public enum ThumbnailCacheError: Error, Equatable, Sendable {
  /// The adapter could not read or write the cache storage.
  case storageFailure
  /// A stored cache index row violates the thumbnail entry rules.
  case invalidStoredData
  /// A cache operation received invalid input such as a negative timestamp.
  case invalidEntry
}

/// Storage for sharded thumbnail JPEG files under the disposable cache root.
public protocol ThumbnailFileStore: Sendable {
  /// Returns valid cached JPEG bytes, or nil for a missing or corrupt entry.
  ///
  /// A corrupt or oversized file is treated as a cache miss and removed when
  /// possible so a later generation can replace it.
  func readThumbnail(for key: ThumbnailKey) throws -> Data?
  /// Atomically writes JPEG bytes for an immutable key.
  func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws
  /// Removes one cached file; removing a missing entry is a no-op.
  func removeThumbnail(for key: ThumbnailKey) throws
}

/// Disposable cache index database used for lookups, access tracking and LRU eviction.
public protocol ThumbnailCacheIndex: Sendable {
  func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry?
  func upsert(_ entry: ThumbnailCacheEntry) throws
  /// Updates last-access timestamps for several keys in one batched write.
  func touch(keys: [ThumbnailKey], at timestamp: Int64) throws
  func entries() throws -> [ThumbnailCacheEntry]
  func totalBytes() throws -> Int64
  func remove(keys: [ThumbnailKey]) throws
}

import Foundation
import ChidoriDomain

/// Typed failures for the disposable thumbnail file cache and cache index.
public enum ThumbnailCacheError: Error, Equatable, Sendable {
  /// The adapter could not read or write the cache storage.
  case storageFailure
  /// The cache index is damaged, or this version of chidori can't read it. Only a new one helps.
  case damaged
  /// A stored cache index row violates the thumbnail entry rules.
  case invalidStoredData
  /// A cache operation received invalid input such as a negative timestamp.
  case invalidEntry
}

/// Storage for sharded thumbnail JPEG files under the disposable cache root.
public protocol ThumbnailFileStore: Sendable {
  /// Returns structurally valid cached JPEG bytes (SOI/EOI markers and a
  /// bounded size), or nil for a missing or structurally corrupt entry.
  ///
  /// A missing, empty, truncated or oversized file is treated as a cache miss
  /// and removed when possible so a later generation can replace it. Files
  /// that are damaged inside are found by `ThumbnailDecoding`, which has them made again.
  func readThumbnail(for key: ThumbnailKey) throws -> Data?
  /// Atomically writes JPEG bytes for an immutable key.
  func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws
  /// Removes one cached file. It follows no link on the way, and deletes a link in the file's
  /// place, never what it leads to. A thumbnail counts as gone, without an error, if there is
  /// none, or if a folder is in its place, which stays.
  func removeThumbnail(for key: ThumbnailKey) throws
}

/// Disposable cache index database used for lookups, access tracking and LRU eviction.
public protocol ThumbnailCacheIndex: Sendable {
  func entry(for key: ThumbnailKey) throws -> ThumbnailCacheEntry?
  func upsert(_ entry: ThumbnailCacheEntry) throws
  /// Updates last-access timestamps for several keys in one batched write.
  func touch(keys: [ThumbnailKey], at timestamp: Int64) throws
  /// Returns at most `limit` entries, least recently used first; entries with
  /// the same access time are ordered by key. Entries that can't be read are
  /// removed and the next ones returned instead, so they never block cleanup.
  func oldestEntries(limit: Int) throws -> [ThumbnailCacheEntry]
  /// The summed file size of every entry, including changes made by another
  /// copy of the app that shares this cache.
  func totalBytes() throws -> Int64
  /// Removes entries together with their files: calls `deleteFile` for each key
  /// while no other user of the index can write to it.
  ///
  /// If `deleteFile` throws, this ends with that error. The entries of the files before that
  /// one are gone like their files; its own and the later ones stay.
  func remove(keys: [ThumbnailKey], deletingFile deleteFile: (ThumbnailKey) throws -> Void) throws
}

// A protocol requirement can't have a default argument, so this extension gives
// every conforming type the short form.
extension ThumbnailCacheIndex {
  /// Removes entries whose files are already gone.
  public func remove(keys: [ThumbnailKey]) throws {
    try remove(keys: keys, deletingFile: { _ in })
  }
}

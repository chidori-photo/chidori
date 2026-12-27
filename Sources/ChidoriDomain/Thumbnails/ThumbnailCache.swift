import CryptoKit
import Foundation

/// The render spec that identifies a thumbnail variant (decision 0011).
///
/// Any change to format, longest-side size, JPEG quality or renderer version
/// changes the cache key, so existing files are never overwritten in place.
public enum ThumbnailFormat: String, Hashable, Sendable {
    case jpegBaseline = "jpeg-baseline"
}

public struct ThumbnailSpec: Hashable, Sendable {
    /// The current MVP thumbnail spec: baseline JPEG, 512 px, quality 0.8.
    public static let current = ThumbnailSpec(
        version: 1,
        format: .jpegBaseline,
        maxPixelSize: 512,
        jpegQuality: 0.8,
        rendererVersion: 1,
        validated: true
    )

    public let version: Int
    public let format: ThumbnailFormat
    public let maxPixelSize: Int
    public let jpegQuality: Double
    public let rendererVersion: Int

    public init(
        version: Int,
        format: ThumbnailFormat,
        maxPixelSize: Int,
        jpegQuality: Double,
        rendererVersion: Int
    ) throws {
        guard version > 0,
              maxPixelSize > 0,
              maxPixelSize <= 16_384,
              jpegQuality.isFinite,
              jpegQuality >= 0,
              jpegQuality <= 1,
              rendererVersion > 0 else {
            throw CatalogError.invalidThumbnailSpec
        }
        self.version = version
        self.format = format
        self.maxPixelSize = maxPixelSize
        // Normalize -0.0 so equal specs always share one canonical key.
        self.jpegQuality = jpegQuality == 0 ? 0.0 : jpegQuality
        self.rendererVersion = rendererVersion
    }

    private init(
        version: Int,
        format: ThumbnailFormat,
        maxPixelSize: Int,
        jpegQuality: Double,
        rendererVersion: Int,
        validated: Bool
    ) {
        precondition(validated)
        self.version = version
        self.format = format
        self.maxPixelSize = maxPixelSize
        self.jpegQuality = jpegQuality
        self.rendererVersion = rendererVersion
    }

    /// Canonical, unambiguous text included in the cache key hash.
    var canonicalDescription: String {
        [
            "version=\(version)",
            "format=\(format.rawValue)",
            "maxPixel=\(maxPixelSize)",
            "qualityBits=\(String(jpegQuality.bitPattern, radix: 16))",
            "renderer=\(rendererVersion)",
        ].joined(separator: "|")
    }
}

/// An immutable, versioned thumbnail cache key (decision 0012).
///
/// Keys are lowercase 64-character SHA-256 hex strings. Their files live at
/// `thumbs/<first two hex>/<next two hex>/<key>.jpg`.
public struct ThumbnailKey: Hashable, Sendable {
    public let hex: String

    public init(hex: String) throws {
        // Validate the ASCII byte length before scanning so an untrusted huge
        // string is rejected without allocating an array of its scalars.
        guard hex.utf8.count == 64,
              hex.utf8.allSatisfy({ byte in
                  (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
              }) else {
            throw CatalogError.invalidThumbnailKey
        }
        self.hex = hex
    }

    /// Path relative to the disposable thumbnail cache root.
    public var relativePath: String {
        let first = String(hex.prefix(2))
        let second = String(hex.dropFirst(2).prefix(2))
        return "thumbs/\(first)/\(second)/\(hex).jpg"
    }

    /// Derives a cache key from the render spec, file identity and edit version.
    ///
    /// The path contributes its NFC plus locale-independent case-folded
    /// canonical key, so normalization and case variants share one entry.
    public static func make(
        spec: ThumbnailSpec,
        volumeID: Int64,
        path: RelativePath,
        fileSize: Int64,
        modifiedAt: Int64,
        editVersion: Int64
    ) throws -> ThumbnailKey {
        guard volumeID > 0, fileSize >= 0, editVersion >= 0 else {
            throw CatalogError.invalidThumbnailKey
        }
        let pathKey = path.canonicalKey
        let material = [
            "spec=\(spec.canonicalDescription)",
            "volume=\(volumeID)",
            "pathBytes=\(pathKey.utf8.count):\(pathKey)",
            "fileSize=\(fileSize)",
            "modifiedAt=\(modifiedAt)",
            "editVersion=\(editVersion)",
        ].joined(separator: "\u{0}")
        let digest = SHA256.hash(data: Data(material.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return try ThumbnailKey(hex: hex)
    }
}

/// One thumbnail cache index row used by the pure eviction policy.
public struct ThumbnailCacheEntry: Hashable, Sendable {
    public let key: ThumbnailKey
    public let itemID: Int64
    public let spec: ThumbnailSpec
    public let editVersion: Int64
    public let fileSize: Int64
    public let lastAccess: Int64
    /// Whether the photo's file was still the one that the catalog knows after the thumbnail was
    /// made. If nobody looked, the thumbnail may show another photo that took the file's name.
    public let isChecked: Bool

    public init(
        key: ThumbnailKey,
        itemID: Int64,
        spec: ThumbnailSpec,
        editVersion: Int64,
        fileSize: Int64,
        lastAccess: Int64,
        isChecked: Bool = false
    ) throws {
        guard itemID > 0, editVersion >= 0, fileSize > 0, lastAccess >= 0 else {
            throw CatalogError.invalidThumbnailCacheEntry
        }
        self.key = key
        self.itemID = itemID
        self.spec = spec
        self.editVersion = editVersion
        self.fileSize = fileSize
        self.lastAccess = lastAccess
        self.isChecked = isChecked
    }
}

/// High/low water marks for the thumbnail cache size cap.
public struct ThumbnailCacheBudget: Hashable, Sendable {
    public let highWaterBytes: Int64
    public let lowWaterBytes: Int64

    public init(highWaterBytes: Int64, lowWaterBytes: Int64) throws {
        guard lowWaterBytes >= 0, highWaterBytes > lowWaterBytes else {
            throw CatalogError.invalidThumbnailCacheBudget
        }
        self.highWaterBytes = highWaterBytes
        self.lowWaterBytes = lowWaterBytes
    }

    /// Whether a cache of this size needs a batch of removals. Cleanup starts
    /// above the high-water mark; once running, it goes on to the low one.
    public func needsCleanup(totalBytes: Int64, alreadyCleaning: Bool = false) -> Bool {
        totalBytes > (alreadyCleaning ? lowWaterBytes : highWaterBytes)
    }
}

/// Pure LRU eviction decisions for the disposable thumbnail cache.
public enum ThumbnailCacheEviction {
    /// The most entries one cleanup step removes, so a request that finds the
    /// cache full waits only briefly.
    public static let batchSize = 64

    /// Returns the keys to remove next: from the front of `oldestEntries`, only
    /// as many as it takes to reach the low-water mark, and at most `batchSize`.
    ///
    /// `oldestEntries` must be ordered least recently used first. `totalBytes`
    /// is the size of the whole cache, not just of these entries.
    public static func nextBatch(
        oldestEntries: [ThumbnailCacheEntry],
        totalBytes: Int64,
        budget: ThumbnailCacheBudget
    ) -> [ThumbnailKey] {
        var remaining = totalBytes
        var batch: [ThumbnailKey] = []
        for entry in oldestEntries.prefix(batchSize) {
            guard remaining > budget.lowWaterBytes else {
                break
            }
            batch.append(entry.key)
            remaining -= entry.fileSize
        }
        return batch
    }
}

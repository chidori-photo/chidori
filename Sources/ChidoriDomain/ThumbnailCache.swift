import Foundation

public enum ThumbnailFormat: String, Hashable, Sendable {
    case jpegBaseline = "jpeg-baseline"
}

public struct ThumbnailSpec: Hashable, Sendable {
    public static let current = try! ThumbnailSpec(
        version: 1,
        format: .jpegBaseline,
        maxPixelSize: 512,
        jpegQuality: 0.8,
        rendererVersion: 1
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
        self.version = version
        self.format = format
        self.maxPixelSize = maxPixelSize
        self.jpegQuality = jpegQuality
        self.rendererVersion = rendererVersion
    }
}

public struct ThumbnailKey: Hashable, Sendable {
    public let hex: String
    public var relativePath: String { "" }

    public init(hex: String) throws {
        self.hex = hex
    }

    public static func make(
        spec: ThumbnailSpec,
        volumeID: Int64,
        path: RelativePath,
        fileSize: Int64,
        modifiedAt: Int64,
        editVersion: Int64
    ) throws -> ThumbnailKey {
        try ThumbnailKey(hex: String(repeating: "0", count: 64))
    }
}

public struct ThumbnailCacheEntry: Hashable, Sendable {
    public let key: ThumbnailKey
    public let itemID: Int64
    public let fileSize: Int64
    public let lastAccess: Int64

    public init(key: ThumbnailKey, itemID: Int64, fileSize: Int64, lastAccess: Int64) throws {
        self.key = key
        self.itemID = itemID
        self.fileSize = fileSize
        self.lastAccess = lastAccess
    }
}

public struct ThumbnailCacheBudget: Hashable, Sendable {
    public let highWaterBytes: Int64
    public let lowWaterBytes: Int64

    public init(highWaterBytes: Int64, lowWaterBytes: Int64) throws {
        self.highWaterBytes = highWaterBytes
        self.lowWaterBytes = lowWaterBytes
    }
}

public enum ThumbnailCacheEviction {
    public static func evictionPlan(
        entries: [ThumbnailCacheEntry],
        budget: ThumbnailCacheBudget
    ) throws -> [ThumbnailKey] {
        []
    }
}

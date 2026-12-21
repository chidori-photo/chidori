import Foundation
import ChidoriDomain
import ChidoriServices

/// Sharded local file store for disposable thumbnail JPEGs.
public struct LocalThumbnailFileStore: ThumbnailFileStore, Sendable {
    /// Upper bound accepted for a thumbnail file; larger files are corrupt.
    public static let maxThumbnailBytes = 8 * 1024 * 1024

    public init(rootURL: URL) {
        self.rootURL = rootURL
    }

    private let rootURL: URL

    /// Returns whether bytes are a complete JPEG starting with SOI and ending with EOI.
    public static func isValidJPEG(_ data: Data) -> Bool {
        false
    }

    public func readThumbnail(for key: ThumbnailKey) throws -> Data? {
        nil
    }

    public func writeThumbnail(_ data: Data, for key: ThumbnailKey) throws {
    }

    public func removeThumbnail(for key: ThumbnailKey) throws {
    }
}

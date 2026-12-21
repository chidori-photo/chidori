import Foundation
import ChidoriDomain

/// Builds a thumbnail request from a cataloged media item and its mounted volume.
///
/// The volume mount path is session data resolved on demand; the request keeps
/// the catalog's display spelling for the relative path and uses edit version
/// 0 until non-destructive edits land in v0.4.
public struct ThumbnailRequestBuilder: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver

    public init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver
    ) {
        self.store = store
        self.mountResolver = mountResolver
    }

    /// Builds the request for `item`.
    ///
    /// - Throws: `CatalogError.invalidStoredData` when the item's volume row is
    ///   missing, `ThumbnailServiceError.volumeUnavailable` when its volume is
    ///   not mounted at an absolute path, or a request validation error.
    public func makeRequest(for item: MediaItem) throws -> ThumbnailRequest {
        guard let volume = try store.volume(id: item.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        guard let mountPath = VolumeMountPath.resolve(volume, using: mountResolver) else {
            throw ThumbnailServiceError.volumeUnavailable
        }
        return try ThumbnailRequest(
            itemID: item.id,
            kind: item.kind,
            absolutePath: Self.absolutePath(mountPath: mountPath, relative: item.path),
            volumeID: item.volumeID,
            relativePath: item.path,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            editVersion: 0
        )
    }

    /// Joins a mount path and a display path without URL normalization so
    /// NFC/NFD spelling survives the trip to ImageIO and ffmpeg.
    static func absolutePath(mountPath: String, relative: RelativePath) -> String {
        let scalars = Array(mountPath.unicodeScalars)
        var count = scalars.count
        while count > 1 && scalars[count - 1] == "/" {
            count -= 1
        }
        var base = ""
        for scalar in scalars[..<count] {
            base.unicodeScalars.append(scalar)
        }
        if base == "/" {
            return "/" + relative.displayPath
        }
        return base + "/" + relative.displayPath
    }
}

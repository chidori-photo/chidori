import Foundation
import ChidoriDomain

/// Builds a thumbnail request from a cataloged media item and its mounted volume.
/// Only a thumbnail that has to be made needs one, because it can take as long as the
/// NAS does. Ask `ThumbnailService.cachedThumbnail(for:)` first.
///
/// The volume mount path is session data resolved on demand; the request keeps
/// the catalog's display spelling for the relative path.
public struct ThumbnailRequestBuilder: Sendable {
    /// Part of the cache key, and always 0 until non-destructive edits land in 0.7.
    static let editVersion: Int64 = 0

    private let store: any CatalogLookup
    private let mountResolver: any VolumeMountResolver
    /// Shared by all requests. Every photo is on the root's volume, so while a
    /// lookup is slow, the last known path is right for all of them.
    private let lookup: MountPathLookup

    public init(
        store: any CatalogLookup,
        mountResolver: any VolumeMountResolver
    ) {
        self.init(store: store, mountResolver: mountResolver, lookup: Self.makeLookup())
    }

    /// While no mount path is known, thumbnails wait as long as for any other read
    /// (decision 0016). Giving up sooner would show them as unavailable until the
    /// next refresh, although the NAS is only slow.
    static func makeLookup(
        after: @escaping MountPathLookup.Timer = MountPathLookup.dispatchTimer
    ) -> MountPathLookup {
        MountPathLookup(waitWithoutPath: .seconds(60), after: after)
    }

    init(
        store: any CatalogLookup,
        mountResolver: any VolumeMountResolver,
        lookup: MountPathLookup
    ) {
        self.store = store
        self.mountResolver = mountResolver
        self.lookup = lookup
    }

    /// Builds the request for `item`. While the NAS is stalled, it uses the last
    /// known mount path after a short wait.
    ///
    /// - Throws: `CatalogError.invalidStoredData` when the item's volume row is
    ///   missing, `ThumbnailServiceError.volumeUnavailable` when its volume is
    ///   not mounted at an absolute path, or a request validation error.
    public func makeRequest(for item: MediaItem) async throws -> ThumbnailRequest {
        guard let volume = try store.volume(id: item.volumeID) else {
            throw CatalogError.invalidStoredData
        }
        guard let mountPath = await lookup.mountPath(for: volume, using: mountResolver) else {
            throw ThumbnailServiceError.volumeUnavailable
        }
        return try ThumbnailRequest(
            itemID: item.id,
            kind: item.kind,
            absolutePath: Self.absolutePath(mountPath: mountPath, relative: item.path),
            mountPath: mountPath,
            volumeID: item.volumeID,
            relativePath: item.path,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            editVersion: Self.editVersion
        )
    }

    /// Joins a mount path and a display path without URL normalization so
    /// NFC/NFD spelling survives the trip to ImageIO and ffmpeg.
    static func absolutePath(mountPath: String, relative: RelativePath) -> String {
        VolumeMountPath.absolutePath(mountPath: mountPath, relative: relative)
    }
}

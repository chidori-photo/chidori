import ChidoriDomain

/// Use case that resolves a cataloged media item and action to an absolute path.
public struct ResolveMediaItemAction: Sendable {
    private let store: any CatalogStore
    private let mountResolver: any VolumeMountResolver
    private let fileProbe: any MediaItemFileProbing

    public init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver,
        fileProbe: any MediaItemFileProbing
    ) {
        self.store = store
        self.mountResolver = mountResolver
        self.fileProbe = fileProbe
    }

    /// Not used yet: `reader` and `lookup` are to limit how long a command waits.
    init(
        store: any CatalogStore,
        mountResolver: any VolumeMountResolver,
        fileProbe: any MediaItemFileProbing,
        reader: NASReader,
        lookup: MountPathLookup
    ) {
        self.init(store: store, mountResolver: mountResolver, fileProbe: fileProbe)
    }

    public func execute(
        itemID: Int64,
        action: MediaItemBrowserAction
    ) async throws -> ResolvedMediaItemAction {
        guard itemID > 0 else {
            throw MediaItemActionError.itemNotFound(itemID)
        }
        let item: MediaItem
        do {
            guard let fetched = try store.mediaItems(ids: [itemID]).first(where: { $0.id == itemID }) else {
                throw MediaItemActionError.itemNotFound(itemID)
            }
            item = fetched
        } catch let error as MediaItemActionError {
            throw error
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard !item.isMissing else {
            throw MediaItemActionError.itemMissing
        }
        switch action {
        case .revealInFinder:
            break
        case .openVideoExternally:
            guard item.kind == .video else {
                throw MediaItemActionError.unsupportedAction(item.kind)
            }
        }
        let mountPath: String?
        do {
            guard let folder = try store.folder(id: item.folderID),
                  folder.id == item.folderID,
                  folder.volumeID == item.volumeID,
                  let volume = try store.volume(id: folder.volumeID) else {
                throw MediaItemActionError.actionFailed
            }
            mountPath = VolumeMountPath.resolve(volume, using: mountResolver)
        } catch let error as MediaItemActionError {
            throw error
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard let mountPath else {
            throw MediaItemActionError.volumeUnavailable
        }
        let absolutePath = VolumeMountPath.absolutePath(
            mountPath: mountPath,
            relative: item.path
        )
        let present: Bool
        do {
            present = try fileProbe.isPresent(atPath: absolutePath)
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard present else {
            throw MediaItemActionError.fileNotFound
        }
        return ResolvedMediaItemAction(
            item: item,
            action: action,
            absolutePath: absolutePath
        )
    }
}

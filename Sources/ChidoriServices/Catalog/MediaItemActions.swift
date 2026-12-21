import Foundation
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

    public func execute(
        itemID: Int64,
        action: MediaItemBrowserAction
    ) throws -> ResolvedMediaItemAction {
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
        case .quickLook:
            guard item.kind == .photo || item.kind == .video else {
                throw MediaItemActionError.unsupportedAction(item.kind)
            }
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
            mountPath = mountResolver.mountPath(for: volume)
        } catch let error as MediaItemActionError {
            throw error
        } catch {
            throw MediaItemActionError.actionFailed
        }
        guard let mountPath,
              !mountPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MediaItemActionError.volumeUnavailable
        }
        let absolutePath = Self.join(mountPath: mountPath, relativePath: item.path.displayPath)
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

    /// Joins a mounted volume path and a cataloged relative path without
    /// duplicating separators or treating a leading slash as a root escape.
    private static func join(mountPath: String, relativePath: String) -> String {
        var base = mountPath
        while base.count > 1 && base.hasSuffix("/") {
            base.removeLast()
        }
        if base == "/" {
            return "/" + relativePath
        }
        return base + "/" + relativePath
    }
}

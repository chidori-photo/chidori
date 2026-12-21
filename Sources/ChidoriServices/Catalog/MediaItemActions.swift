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
        throw MediaItemActionError.actionFailed
    }
}

import ChidoriDomain

/// User-visible actions available for a cataloged media item.
public enum MediaItemBrowserAction: String, CaseIterable, Hashable, Sendable {
    case revealInFinder
    case openVideoExternally
}

/// Typed failures for resolving or performing an action for a media item or a folder.
public enum MediaItemActionError: Error, Equatable, Hashable, Sendable {
    case itemNotFound(Int64)
    /// The user saw another photo, or one that is gone from the view.
    case itemMoved
    case itemMissing
    case unsupportedAction(MediaKind)
    case volumeUnavailable
    /// The NAS didn't answer, so nobody knows whether the volume, file or folder is there.
    case timedOut
    case fileNotFound
    /// The folder is gone from the catalog, marked as missing, or not on the NAS.
    case folderNotFound
    case playerUnavailable
    case actionFailed
}

/// An action validated against the catalog and resolved to an absolute path.
public struct ResolvedMediaItemAction: Equatable, Sendable {
    public let item: MediaItem
    public let action: MediaItemBrowserAction
    public let absolutePath: String

    public init(item: MediaItem, action: MediaItemBrowserAction, absolutePath: String) {
        self.item = item
        self.action = action
        self.absolutePath = absolutePath
    }
}

/// Checks whether a resolved catalog path is still present on disk. The checks can
/// block on a stalled NAS, so call them through `NASReader`.
public protocol MediaItemFileProbing: Sendable {
    func isPresent(atPath path: String) throws -> Bool
    func isFolderPresent(atPath path: String) throws -> Bool
}

/// Performs a resolved action through system UI on the main actor.
@MainActor
public protocol MediaItemActionPerforming: Sendable {
    func perform(_ target: ResolvedMediaItemAction) async throws
    /// Shows a folder, selected, in Finder.
    func revealFolder(atPath path: String) async throws
}

import ChidoriDomain
import ChidoriServices

/// The folder that is open: all its photos and videos as IDs in the order they
/// are shown, and the details of those that are in memory.
///
/// `FolderContents` is what one read of the catalog returned and never changes.
/// This is what the browser keeps while the user scrolls.
struct OpenFolderContents: Sendable {
    let folder: Folder
    let snapshot: MediaIDSnapshot
    /// Shared, not copied: a refresh replaces the folder and the order and keeps
    /// this object.
    let loadedItems: LoadedMediaItems
}

import Foundation

/// What the folder tree in the sidebar knows besides the folders (`FolderList`).
///
/// No folder is ever forgotten (`OutlineMemory.forget`). The catalog keeps each one, and the tree doesn't
/// show all that are missing, so it can't tell which are gone for good.
@MainActor
final class FolderTreeState {
    /// Which folders are open, also while the window is closed and after chidori was quit.
    let memory: OutlineMemory<Int64>
    /// Counts the photos in each folder (`AppModel.updatePhotoCounts`).
    let counting: PacedCount

    /// - Parameters:
    ///   - defaults: Where it is saved which folders are open, or nil to keep that in memory.
    ///   - pauseBetweenCounts: See `PacedCount`.
    init(defaults: UserDefaults?, pauseBetweenCounts: @escaping @Sendable () async throws -> Void) {
        memory = OutlineMemory(savedIn: defaults, as: "openFolders")
        counting = PacedCount(pause: pauseBetweenCounts)
    }
}

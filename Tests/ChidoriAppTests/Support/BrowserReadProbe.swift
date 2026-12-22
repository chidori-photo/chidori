import Foundation
import ChidoriDomain
import ChidoriServices

/// Counts the browser's reads of the whole folder list and can run a hook
/// after one read. Reads by the rescan itself don't go through this store.
final class BrowserReadProbe: CatalogStore, @unchecked Sendable {
    typealias Hook = @Sendable () -> Void

    private let base: any CatalogStore
    private let lock = NSLock()
    private var listReads = 0
    private var folderListHook: Hook?
    private var itemIDsHook: Hook?

    init(base: any CatalogStore) {
        self.base = base
    }

    var folderListReads: Int { lock.withLock { listReads } }

    func resetFolderListReads() {
        lock.withLock { listReads = 0 }
    }

    /// Runs `hook` once, after the next read got its rows but before the
    /// caller receives them.
    func afterNextFolderListRead(_ hook: @escaping Hook) {
        lock.withLock { folderListHook = hook }
    }

    func afterNextItemIDsRead(_ hook: @escaping Hook) {
        lock.withLock { itemIDsHook = hook }
    }

    func folders() throws -> [Folder] {
        let result = try base.folders()
        let hook = lock.withLock {
            listReads += 1
            defer { folderListHook = nil }
            return folderListHook
        }
        hook?()
        return result
    }

    func mediaItemIDs(
        inFolder folderID: Int64,
        sortedBy order: FolderSortOrder
    ) throws -> [Int64] {
        let result = try base.mediaItemIDs(inFolder: folderID, sortedBy: order)
        let hook = lock.withLock {
            defer { itemIDsHook = nil }
            return itemIDsHook
        }
        hook?()
        return result
    }

    func rootFolder() throws -> RootFolder? { try base.rootFolder() }
    func volume(matching identity: VolumeIdentity) throws -> Volume? {
        try base.volume(matching: identity)
    }
    func volume(id: Int64) throws -> Volume? { try base.volume(id: id) }
    func folder(id: Int64) throws -> Folder? { try base.folder(id: id) }
    func folderIndexStateCounts() throws -> [IndexState: Int] {
        try base.folderIndexStateCounts()
    }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        try base.mediaItems(inFolder: folderID)
    }
    func mediaItems(ids: [Int64]) throws -> [MediaItem] { try base.mediaItems(ids: ids) }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }
}

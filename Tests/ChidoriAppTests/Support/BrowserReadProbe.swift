import Foundation
import Testing
import CatalogDefaults
import ChidoriDomain
import ChidoriServices

/// Blocks a background catalog read until the test releases it, so a test can
/// choose the order in which two overlapping reads finish.
final class ReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private let gate = AppTestGate()
    private var entered = false

    var didEnter: Bool { lock.withLock { entered } }

    func pass() {
        lock.withLock { entered = true }
        gate.blockUntilOpen()
    }

    /// The same, but first lets the reads go on that wait at other gates. A Mac with three
    /// cores has threads for two that wait, so a third one has to take the place of another.
    func pass(insteadOf others: [ReadGate]) {
        others.forEach { $0.gate.openAndLetGo() }
        pass()
    }

    func release() {
        gate.open()
    }
}

/// Records the browser's reads of the whole folder list and of single items,
/// and can run a hook after one read or make item reads fail. Reads by the
/// rescan itself don't go through this store.
final class BrowserReadProbe: CatalogStore, MoveMatchingCatalog, @unchecked Sendable {
    typealias Hook = @Sendable () -> Void

    let base: any CatalogStore
    private let lock = NSLock()
    private var listReads = 0
    private var folderListHook: Hook?
    private var itemIDsHook: Hook?
    private var itemIDsHookFolder: Int64?
    private var orderReads = 0
    private var folderHook: Hook?
    private var itemReads: [[Int64]] = []
    private var itemsHook: Hook?
    private var itemReadsFail = false
    private var orderReadsFail = false
    private var nextOrderReadFails = false
    private var folderListReadsFail = false
    private var dueReads: [Bool] = []
    private var subfolderSearches: [Int64] = []
    private var labelReads: [Bool] = []
    private var labelGate: ReadGate?

    init(base: any CatalogStore) {
        self.base = base
    }

    var folderListReads: Int { lock.withLock { listReads } }

    /// Whether each read that decides if a check is due ran on the main thread.
    var dueReadsOnMainThread: [Bool] { lock.withLock { dueReads } }

    /// The folders in whose subfolders photos were looked for.
    var searchedFolderIDs: [Int64] { lock.withLock { subfolderSearches } }

    func resetSearches() {
        lock.withLock { subfolderSearches.removeAll() }
    }

    func hasPhotosInSubfolders(of folderID: Int64) throws -> Bool {
        lock.withLock { subfolderSearches.append(folderID) }
        return try base.hasPhotosInSubfolders(of: folderID)
    }

    func photoAndVideoCount(inFolders folderIDs: [Int64]) throws -> Int {
        try base.photoAndVideoCount(inFolders: folderIDs)
    }

    /// Whether each read of the labels of many photos ran on the main thread.
    var labelReadsOnMainThread: [Bool] { lock.withLock { labelReads } }

    func blockLabelReads(with gate: ReadGate) {
        lock.withLock { labelGate = gate }
    }

    func colorLabels(ofItems itemIDs: Set<Int64>) throws -> Set<ChidoriDomain.Label?> {
        let gate = lock.withLock {
            labelReads.append(Thread.isMainThread)
            return labelGate
        }
        gate?.pass()
        return try base.colorLabels(ofItems: itemIDs)
    }

    func resetFolderListReads() {
        lock.withLock { listReads = 0 }
    }

    /// Runs `hook` once, after the next read got its rows but before the
    /// caller receives them.
    func afterNextFolderListRead(_ hook: @escaping Hook) {
        lock.withLock { folderListHook = hook }
    }

    func afterNextFolderRead(_ hook: @escaping Hook) {
        lock.withLock { folderHook = hook }
    }

    /// With a folder, runs it only after a read of that one: a check that the window started by
    /// itself can read the open folder at any time.
    func afterNextItemIDsRead(ofFolder folderID: Int64? = nil, _ hook: @escaping Hook) {
        lock.withLock {
            itemIDsHook = hook
            itemIDsHookFolder = folderID
        }
    }

    /// How often all IDs of a folder were read.
    var orderReadCount: Int { lock.withLock { orderReads } }

    var itemReadCount: Int { lock.withLock { itemReads.count } }

    var itemReadIDs: [[Int64]] { lock.withLock { itemReads } }

    var readItemIDs: Set<Int64> { lock.withLock { Set(itemReads.joined()) } }

    func resetItemReads() {
        lock.withLock { itemReads.removeAll() }
    }

    func setItemReadsFail(_ fail: Bool) {
        lock.withLock { itemReadsFail = fail }
    }

    /// Unlike the reads of items, an empty folder has these too.
    func setOrderReadsFail(_ fail: Bool) {
        lock.withLock { orderReadsFail = fail }
    }

    func failNextOrderRead() {
        lock.withLock { nextOrderReadFails = true }
    }

    func afterNextItemsRead(_ hook: @escaping Hook) {
        lock.withLock { itemsHook = hook }
    }

    /// Then the library can't be loaded.
    func setFolderListReadsFail(_ fail: Bool) {
        lock.withLock { folderListReadsFail = fail }
    }

    func folders() throws -> [Folder] {
        if lock.withLock({ folderListReadsFail }) {
            throw CatalogError.storageFailure
        }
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
        sortedBy order: StoredSortOrder
    ) throws -> [Int64] {
        let fails = lock.withLock {
            orderReads += 1
            defer { nextOrderReadFails = false }
            return orderReadsFail || nextOrderReadFails
        }
        if fails {
            throw CatalogError.storageFailure
        }
        let result = try base.mediaItemIDs(inFolder: folderID, sortedBy: order)
        let hook: Hook? = lock.withLock {
            if let only = itemIDsHookFolder, only != folderID { return nil }
            defer { itemIDsHook = nil }
            return itemIDsHook
        }
        hook?()
        return result
    }

    func rootFolder() throws -> RootFolder? { try base.rootFolder() }
    func indexCoverage() throws -> IndexCoverage? { try base.indexCoverage() }
    func volume(id: Int64) throws -> Volume? { try base.volume(id: id) }
    func folder(id: Int64) throws -> Folder? {
        let result = try base.folder(id: id)
        let hook = lock.withLock {
            defer { folderHook = nil }
            return folderHook
        }
        hook?()
        return result
    }
    func folderIndexStateCounts() throws -> [IndexState: Int] {
        try base.folderIndexStateCounts()
    }

    func chosenFolderIndexStateCounts() throws -> [IndexState: Int] {
        try base.chosenFolderIndexStateCounts()
    }
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem] {
        try base.mediaItems(inFolder: folderID)
    }
    func mediaItems(ids: [Int64]) throws -> [MediaItem] {
        let (hook, fails) = lock.withLock {
            itemReads.append(ids)
            defer { itemsHook = nil }
            return (itemsHook, itemReadsFail)
        }
        guard !fails else {
            throw CatalogError.storageFailure
        }
        let result = try base.mediaItems(ids: ids)
        hook?()
        return result
    }
    func activeIndexJob() throws -> IndexJob? { try base.activeIndexJob() }

    func lastScheduledRescanAt(volumeID: Int64) throws -> Int64? {
        lock.withLock {
            dueReads.append(Thread.isMainThread)
        }
        return try base.lastScheduledRescanAt(volumeID: volumeID)
    }

    func lastCompleteRescanAt(volumeID: Int64) throws -> Int64? {
        try base.lastCompleteRescanAt(volumeID: volumeID)
    }

}

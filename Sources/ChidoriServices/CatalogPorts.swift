import ChidoriDomain

/// Read port for the catalog. Adapters implement this behind the service layer;
/// GRDB and other foreign types stay inside `ChidoriPersistence`.
public protocol CatalogStore: Sendable {
    /// Returns the catalog's single root folder, or nil before one is added.
    func rootFolder() throws -> RootFolder?
    /// Returns the volume matching a normalized identity, if tracked.
    func volume(matching identity: VolumeIdentity) throws -> Volume?
    /// Returns the volume with this catalog ID, if present.
    func volume(id: Int64) throws -> Volume?
    /// Returns the folder with this catalog ID, if present.
    func folder(id: Int64) throws -> Folder?
    /// Returns every known folder, including the root, ordered by ID.
    func folders() throws -> [Folder]
    /// Returns direct child folders of a parent ordered by ID.
    func childFolders(parentID: Int64) throws -> [Folder]
    /// Returns counts of known folders grouped by their persisted index state.
    func folderIndexStateCounts() throws -> [IndexState: Int]
    /// Returns media items in a folder ordered by stable catalog ID.
    func mediaItems(inFolder folderID: Int64) throws -> [MediaItem]
    /// Returns the catalog's single active (queued, running or interrupted) job.
    func activeIndexJob() throws -> IndexJob?
}

public extension CatalogStore {
    /// Default for lightweight fakes and test stores; adapters override with a
    /// targeted query so rescans do not load the entire folder tree per folder.
    func childFolders(parentID: Int64) throws -> [Folder] {
        try folders().filter { $0.parentID == parentID }.sorted { $0.id < $1.id }
    }
}

/// Write port for the catalog. The eventual `CatalogWriter` actor is the one
/// serialized write path; all persistence errors surface as `CatalogError`.
public protocol CatalogWriter: Sendable {
    /// Adds the single root folder atomically and returns it in `notIndexed` state.
    func addRootFolder(_ command: AddRootFolderCommand) throws -> RootFolder
    /// Applies a domain-planned index scope and queues a job atomically.
    func applyIndexScopePlan(_ plan: IndexScopePlan, scope: IndexScope) throws -> IndexJob
    /// Starts the earliest queued or interrupted job, resuming stale folders.
    func startNextIndexJob() throws -> IndexJob?
    /// Interrupts the running job and marks its in-progress folders stale.
    func interruptActiveIndexJob() throws -> IndexJob?
    /// Completes the running job once every folder in its scope is indexed.
    func completeActiveIndexJob() throws -> IndexJob?
    /// Marks a folder fully indexed through the legal `indexing -> indexed` transition.
    func markFolderIndexed(folderID: Int64) throws -> Folder
    /// Registers a discovered child folder idempotently, preserving existing state.
    func upsertFolder(
        volumeID: Int64,
        parentID: Int64?,
        path: RelativePath,
        indexState: IndexState
    ) throws -> Folder
    /// Upserts a batch of indexed media item drafts, preserving identity on known paths.
    func upsertMediaItems(_ drafts: [MediaItemDraft]) throws
    /// Marks existing items missing in one transaction; unknown IDs fail.
    func markMediaItemsMissing(ids: [Int64]) throws
    /// Replaces a missing item's path/state/metadata with a validated present item.
    func adoptMissingMediaItem(_ item: MediaItem) throws -> MediaItem
    /// Atomically marks IDs missing, removes matched provisional items and
    /// adopts missing items at their new paths, all or nothing.
    func applyRenameMoveAdoptions(
        markingMissingIDs: [Int64],
        adoptions: [RenameMoveAdoption]
    ) throws -> [MediaItem]
    /// Transitions a folder to `stale` through the legal state table.
    func markFolderStale(folderID: Int64) throws -> Folder
}

/// One validated rename/move adoption request.
///
/// `removeProvisionalID` names the fingerprintless item created by an earlier
/// deferred rescan at the new path; the adoption deletes that provisional row
/// and preserves the missing item's identity in its place.
public struct RenameMoveAdoption: Hashable, Sendable {
    public let item: MediaItem
    public let removeProvisionalID: Int64?

    public init(item: MediaItem, removeProvisionalID: Int64? = nil) {
        self.item = item
        self.removeProvisionalID = removeProvisionalID
    }
}

/// Input for adding the catalog's single root folder in place.
public struct AddRootFolderCommand: Hashable, Sendable {
    public let volumeIdentity: VolumeIdentity
    public let rootPath: RelativePath

    public init(volumeIdentity: VolumeIdentity, rootPath: RelativePath) {
        self.volumeIdentity = volumeIdentity
        self.rootPath = rootPath
    }
}

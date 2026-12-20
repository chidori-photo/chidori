import ChidoriDomain

/// Read port for the catalog. Adapters implement this behind the service layer;
/// GRDB and other foreign types stay inside `ChidoriPersistence`.
public protocol CatalogStore: Sendable {
    /// Returns the catalog's single root folder, or nil before one is added.
    func rootFolder() throws -> RootFolder?
    /// Returns the volume matching a normalized identity, if tracked.
    func volume(matching identity: VolumeIdentity) throws -> Volume?
    /// Returns every known folder, including the root, ordered by ID.
    func folders() throws -> [Folder]
    /// Returns the catalog's single active (queued, running or interrupted) job.
    func activeIndexJob() throws -> IndexJob?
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

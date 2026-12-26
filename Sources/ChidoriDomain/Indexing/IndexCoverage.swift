/// Progress summary of catalog indexing coverage across all folders (D19).
///
/// Counts come from persisted folder index states plus the catalog's active
/// index job, if any. Missing folders aren't counted, `hasMissingFolders` only
/// says whether there are any. `failedFolders` are the
/// ones indexing couldn't read; they are also counted under their state.
/// `nameConflicts` are the names that exist in two spellings. Coverage is
/// partial while any folder is not indexed. It is complete when every folder the
/// user chose is indexed and no queued, running or interrupted job remains, so
/// it can be both. Invalid counts, an overflowing total, or a job belonging to
/// another root cannot be represented.
public struct IndexCoverage: Equatable, Sendable {
    public let rootID: Int64
    public let indexedFolderCount: Int
    public let indexingFolderCount: Int
    public let staleFolderCount: Int
    public let notIndexedFolderCount: Int
    public let activeJob: IndexJob?
    public let failedFolders: [Folder]
    public let nameConflicts: [NameConflict]
    public let hasMissingFolders: Bool
    /// Folders the user wants indexed, without missing ones.
    public let chosenFolderCount: Int
    public let chosenIndexedFolderCount: Int
    /// Without those that couldn't be read, which `failedFolders` lists.
    public let chosenStaleFolderCount: Int
    public let left: LeftToIndex

    public init(
        rootID: Int64,
        indexedFolderCount: Int,
        indexingFolderCount: Int,
        staleFolderCount: Int,
        notIndexedFolderCount: Int,
        activeJob: IndexJob?,
        failedFolders: [Folder] = [],
        nameConflicts: [NameConflict] = [],
        hasMissingFolders: Bool = false,
        chosenFolderCounts: [IndexState: Int] = [:],
        left: LeftToIndex = .folders
    ) throws {
        guard rootID > 0,
              indexedFolderCount >= 0,
              indexingFolderCount >= 0,
              staleFolderCount >= 0,
              notIndexedFolderCount >= 0 else {
            throw CatalogError.invalidIndexCoverage
        }
        // Validate the sum up front so computed totals/remaining counts can
        // never trap on overflow from a bad adapter or caller.
        let (indexedAndIndexing, overflow1) = indexedFolderCount
            .addingReportingOverflow(indexingFolderCount)
        let (withStale, overflow2) = indexedAndIndexing
            .addingReportingOverflow(staleFolderCount)
        let (_, overflow3) = withStale
            .addingReportingOverflow(notIndexedFolderCount)
        guard !overflow1, !overflow2, !overflow3 else {
            throw CatalogError.invalidIndexCoverage
        }
        var chosenTotal = 0
        for count in chosenFolderCounts.values {
            let (sum, overflow) = chosenTotal.addingReportingOverflow(count)
            guard count >= 0, !overflow else {
                throw CatalogError.invalidIndexCoverage
            }
            chosenTotal = sum
        }
        if let activeJob, activeJob.rootID != rootID {
            throw CatalogError.invalidIndexCoverage
        }
        self.rootID = rootID
        self.indexedFolderCount = indexedFolderCount
        self.indexingFolderCount = indexingFolderCount
        self.staleFolderCount = staleFolderCount
        self.notIndexedFolderCount = notIndexedFolderCount
        self.activeJob = activeJob
        self.failedFolders = failedFolders
        self.nameConflicts = nameConflicts
        self.hasMissingFolders = hasMissingFolders
        self.left = left
        chosenFolderCount = chosenTotal
        chosenIndexedFolderCount = chosenFolderCounts[.indexed] ?? 0
        let failedCount = failedFolders.count { $0.isChosen && $0.indexState == .stale }
        chosenStaleFolderCount = max(0, (chosenFolderCounts[.stale] ?? 0) - failedCount)
    }

    /// The same with the counts as a catalog groups them, where a state without
    /// folders is left out. `hasFoldersToChoose` and `rootHasItems` are for `LeftToIndex`.
    public init(
        root: Folder,
        folderCounts: [IndexState: Int],
        activeJob: IndexJob?,
        failedFolders: [Folder],
        nameConflicts: [NameConflict],
        hasMissingFolders: Bool,
        chosenFolderCounts: [IndexState: Int],
        hasFoldersToChoose: Bool,
        rootHasItems: Bool
    ) throws {
        let indexedCount = folderCounts[.indexed] ?? 0
        try self.init(
            rootID: root.id,
            indexedFolderCount: indexedCount,
            indexingFolderCount: folderCounts[.indexing] ?? 0,
            staleFolderCount: folderCounts[.stale] ?? 0,
            notIndexedFolderCount: folderCounts[.notIndexed] ?? 0,
            activeJob: activeJob,
            failedFolders: failedFolders,
            nameConflicts: nameConflicts,
            hasMissingFolders: hasMissingFolders,
            chosenFolderCounts: chosenFolderCounts,
            left: LeftToIndex(
                root: root, hasFoldersToChoose: hasFoldersToChoose, rootHasItems: rootHasItems,
                indexedCount: indexedCount,
                // The largest numbers can't be added up. They are refused anyway.
                unindexedCount: folderCounts.reduce(0) { $1.key == .indexed ? $0 : $0 &+ $1.value })
        )
    }

    /// Total known folders across all index states.
    public var totalFolderCount: Int {
        indexedFolderCount
            + indexingFolderCount
            + staleFolderCount
            + notIndexedFolderCount
    }

    /// Folders that are queued/in progress, stale or not indexed.
    public var remainingFolderCount: Int {
        totalFolderCount - indexedFolderCount
    }

    /// True while any known folder is not fully indexed. Results that span
    /// several folders must say so (D19).
    public var isPartial: Bool {
        remainingFolderCount > 0
    }

    /// True when everything the user chose is indexed and no active job
    /// (queued, running or interrupted) remains.
    public var isComplete: Bool {
        activeJob == nil && chosenFolderCount > 0
            && chosenIndexedFolderCount == chosenFolderCount
    }

    /// Whether the user can check for changes: there is an indexed folder to
    /// rescan, or a missing one that may be back.
    public var canCheckForChanges: Bool {
        indexedFolderCount > 0 || hasMissingFolders
    }

    /// True when a queued, running or interrupted index job is present.
    public var hasActiveJob: Bool {
        activeJob != nil
    }

    /// True when the user started the active job. An automatic one doesn't keep
    /// them from starting another.
    public var hasUserJob: Bool {
        activeJob?.isAutomatic == false
    }
}

// Stub entry point for IndexCoverage; implementation follows failing tests.

/// Snapshot of catalog indexing coverage across all folders.
public struct IndexCoverage: Equatable, Sendable {
    public let rootID: Int64
    public let indexedFolderCount: Int
    public let indexingFolderCount: Int
    public let staleFolderCount: Int
    public let notIndexedFolderCount: Int
    public let activeJob: IndexJob?

    public init(
        rootID: Int64,
        indexedFolderCount: Int,
        indexingFolderCount: Int,
        staleFolderCount: Int,
        notIndexedFolderCount: Int,
        activeJob: IndexJob?
    ) throws {
        self.rootID = rootID
        self.indexedFolderCount = indexedFolderCount
        self.indexingFolderCount = indexingFolderCount
        self.staleFolderCount = staleFolderCount
        self.notIndexedFolderCount = notIndexedFolderCount
        self.activeJob = activeJob
    }

    public var totalFolderCount: Int {
        0
    }

    public var remainingFolderCount: Int {
        0
    }

    public var isPartial: Bool {
        false
    }

    public var isComplete: Bool {
        false
    }

    public var hasActiveJob: Bool {
        false
    }
}

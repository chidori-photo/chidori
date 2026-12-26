/// What an index job was about, once it is completed: its folders, how much is in them, and
/// what is left in the library.
///
/// The numbers are those of the folders now. A job that was paused or that left out what
/// was indexed before did only a part of it.
public struct IndexedFolders: Equatable, Sendable {
    /// The names of the job's folders in the order of the folder tree, without those that
    /// are inside another one.
    public let names: [String]
    /// Whether the job also covered folders inside those.
    public let hasSubfolders: Bool
    /// Whether any of all these folders couldn't be read.
    public let hasUnreadable: Bool
    /// What wasn't indexed when the job was completed. With nothing left, the numbers are for
    /// the whole library.
    public let left: LeftToIndex
    /// How many of the folders are indexed.
    public let folderCount: Int
    /// The photos and videos in those.
    public let photoAndVideoCount: Int

    public init(
        names: [String],
        hasSubfolders: Bool = false,
        hasUnreadable: Bool = false,
        left: LeftToIndex,
        folderCount: Int,
        photoAndVideoCount: Int
    ) {
        self.names = names
        self.hasSubfolders = hasSubfolders
        self.hasUnreadable = hasUnreadable
        self.left = left
        self.folderCount = folderCount
        self.photoAndVideoCount = photoAndVideoCount
    }

    /// - Parameters:
    ///   - folders: All folders of the catalog, after the job.
    ///   - left: That of `IndexCoverage`, also after the job.
    ///   - countPhotos: Returns how many photos and videos are directly in these folders.
    public init(
        of job: IndexJob, in folders: [Folder], left: LeftToIndex,
        countingPhotosWith countPhotos: ([Int64]) throws -> Int
    ) throws {
        let covered = try job.coveredFolderIDs(in: folders)
        // All of them may have gone missing. They are still what the user asked for.
        let named = covered.isEmpty
            ? try job.scope.folderIDsWithMissing(rootID: job.rootID, folders: folders) : covered
        let topmost = folders
            .filter { folder in named.contains(folder.id) && !(folder.parentID.map(named.contains) ?? false) }
            .sorted { $0.path.isBeforeInTree($1.path) }
        let present = folders.filter { !$0.isMissing }
        let indexedIDs = present
            .filter { $0.indexState == .indexed && (left == .nothing || covered.contains($0.id)) }
            .map(\.id)
        self.init(
            names: topmost.map(\.displayName),
            hasSubfolders: named.count > topmost.count,
            hasUnreadable: present.contains { covered.contains($0.id) && $0.failure != nil },
            left: left,
            folderCount: indexedIDs.count,
            photoAndVideoCount: try countPhotos(indexedIDs)
        )
    }
}

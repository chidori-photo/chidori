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
    /// Whether every folder of the library is indexed. The numbers are for all of it then.
    public let isWholeLibrary: Bool
    /// Whether folders that the job didn't cover were never completely indexed. Those that
    /// couldn't be read don't count, because choosing them again doesn't help.
    public let leavesOthers: Bool
    /// How many of the folders are indexed.
    public let folderCount: Int
    /// The photos and videos in those.
    public let photoAndVideoCount: Int

    public init(
        names: [String],
        hasSubfolders: Bool = false,
        hasUnreadable: Bool = false,
        isWholeLibrary: Bool = false,
        leavesOthers: Bool = false,
        folderCount: Int,
        photoAndVideoCount: Int
    ) {
        self.names = names
        self.hasSubfolders = hasSubfolders
        self.hasUnreadable = hasUnreadable
        self.isWholeLibrary = isWholeLibrary
        self.leavesOthers = leavesOthers
        self.folderCount = folderCount
        self.photoAndVideoCount = photoAndVideoCount
    }

    /// - Parameters:
    ///   - folders: All folders of the catalog, after the job.
    ///   - countPhotos: Returns how many photos and videos are directly in these folders.
    public init(
        of job: IndexJob, in folders: [Folder], countingPhotosWith countPhotos: ([Int64]) throws -> Int
    ) throws {
        self.init(names: [], folderCount: 0, photoAndVideoCount: 0)
    }
}

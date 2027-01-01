import ChidoriDomain

/// Reads what the connection check needs to choose a known file: the root
/// folder, its direct subfolders and a random present photo path outside the
/// folders that were already read.
///
/// `CatalogStore` includes this port.
public protocol ConnectionCheckCatalog: Sendable {
    /// Returns the catalog's single root folder, or nil before one is added.
    func rootFolder() throws -> RootFolder?
    /// Returns direct child folders of a parent ordered by ID.
    func childFolders(parentID: Int64) throws -> [Folder]
    /// Returns the path of a random photo or video that isn't missing and whose
    /// file isn't empty, or nil if there is none.
    ///
    /// Items anywhere below the folders `folderIDs`, or directly in the folder
    /// `folderID`, are never returned. `inout` lets this function advance the
    /// caller's random numbers.
    func randomPresentItemPath(
        using random: inout SplitMix64,
        outside folderIDs: [Int64],
        notDirectlyIn folderID: Int64?
    ) throws -> RelativePath?
}

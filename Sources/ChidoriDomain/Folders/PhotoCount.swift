/// How many photos and videos are directly in one folder, as far as that is known.
///
/// Missing items and unsupported files don't count.
public struct PhotoCount: Equatable, Sendable {
    public let folderID: Int64
    public let parentID: Int64?
    /// Nil if nothing in the folder was indexed, so that nobody takes it for an empty one.
    public let count: Int?

    /// - Parameters:
    ///   - wasChecked: Whether the folder was completely indexed at least once.
    ///   - itemCount: The photos and videos that the catalog has in it.
    public init(
        folderID: Int64, parentID: Int64?, indexState: IndexState, wasChecked: Bool, isMissing: Bool, itemCount: Int
    ) {
        self.folderID = folderID
        self.parentID = parentID
        count = nil
    }

    /// The photos and videos of each folder and everything inside it, by the ID of the folder.
    /// One in which nothing is indexed at any depth isn't in it.
    ///
    /// - Parameter folders: The tree, with every folder after the one it is in.
    public static func totals(parentFirst folders: some BidirectionalCollection<PhotoCount>) -> [Int64: Int] {
        [:]
    }
}

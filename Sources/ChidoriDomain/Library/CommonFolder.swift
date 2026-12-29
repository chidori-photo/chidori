/// The folder that all of some photos are in, or in folders below it.
///
/// It only tells the user where a change was. Nothing is found or changed by it.
public struct CommonFolder: Equatable, Sendable {
    /// Nil if none of the photos is directly in it, because only photos say what the ID of a folder is.
    public let id: Int64?
    public let path: RelativePath

    public init(id: Int64?, path: RelativePath) {
        self.id = id
        self.path = path
    }

    /// Nil without photos, or if they have no folder in common.
    ///
    /// There can be 100,000 photos, one after the other in another folder. So a path is only taken
    /// apart when the photos before had less in common than it seemed.
    public init?(of items: some Sequence<MediaItem>) { return nil }

    /// The nearest folder that both are in, or are themselves.
    public func shared(with other: CommonFolder) -> CommonFolder? { nil }
}

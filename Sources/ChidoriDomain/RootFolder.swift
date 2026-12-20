/// The catalog's single root folder (decision 0003 / domain invariant D2).
///
/// The path is relative to the volume and keeps its display spelling and
/// canonical comparison key through `RelativePath`. The root starts in the
/// `notIndexed` state; index scope decides when it is walked (decision 0015).
public struct RootFolder: Hashable, Sendable {
    public let id: Int64
    public let volumeID: Int64
    public let path: RelativePath
    public let indexState: IndexState

    public init(id: Int64, volumeID: Int64, path: RelativePath, indexState: IndexState) {
        self.id = id
        self.volumeID = volumeID
        self.path = path
        self.indexState = indexState
    }

    /// The folder name shown in the UI: the last component of the root path.
    public var displayName: String {
        path.lastComponent
    }
}

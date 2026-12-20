// Stub entry point for the RootFolder aggregate; implementation follows tests.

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

    /// Stub: returns the whole path until implementation lands.
    public var displayName: String {
        path.displayPath
    }
}

// Stub entry point for MediaItemDraft; implementation follows tests.

public struct MediaItemDraft: Hashable, Sendable {
    public let volumeID: Int64
    public let folderID: Int64
    public let kind: MediaKind
    public let path: RelativePath
    public let randomKey: RandomKey
    public let metadata: TechnicalMetadata
    public let fileSize: Int64
    public let modifiedAt: Int64
    public let dateAdded: Int64

    public init(
        volumeID: Int64,
        folderID: Int64,
        kind: MediaKind,
        path: RelativePath,
        randomKey: RandomKey,
        metadata: TechnicalMetadata,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64
    ) throws {
        self.volumeID = volumeID
        self.folderID = folderID
        self.kind = kind
        self.path = path
        self.randomKey = randomKey
        self.metadata = metadata
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.dateAdded = dateAdded
    }
}

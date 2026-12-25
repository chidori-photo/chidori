/// A validated media item about to be inserted or updated in the catalog.
///
/// Drafts carry the indexer's `dateAdded` timestamp; persistence preserves the
/// stored ID and date added when an item with the same canonical path already
/// exists, updating only the technical file state and the spelling of the name.
/// A supplied fingerprint replaces the cached one; a nil fingerprint preserves it
/// only when the file is the same (`KnownFile.isSameFile`) and clears it
/// otherwise. `isProvisional` marks an item that wasn't compared with the others
/// yet; an empty file never is, because it can't be told from other empty ones.
///
/// A draft says only what is on the NAS. It carries nothing that the user can
/// change, such as a color label: the draft may be older than the change. So the
/// catalog decides which item the file belongs to (`KnownFile.owner`).
/// Like `MediaItem`, invalid ID, size or kind/metadata combinations cannot be
/// represented.
public struct MediaItemDraft: Hashable, Sendable {
    public let volumeID: Int64
    public let folderID: Int64
    public let kind: MediaKind
    public let path: RelativePath
    public let metadata: TechnicalMetadata
    public let fileSize: Int64
    public let modifiedAt: Int64
    public let dateAdded: Int64
    public let contentFingerprint: ContentFingerprint?
    public let isProvisional: Bool
    /// A second name for this file in the listing, if there was one.
    public let otherName: String?
    /// `MediaItem.unreadChange` of the file's item before the fingerprint was read. Only a read
    /// that began after the user's last change says which photo that was for.
    public let unreadChange: Int64?

    public init(
        volumeID: Int64,
        folderID: Int64,
        kind: MediaKind,
        path: RelativePath,
        metadata: TechnicalMetadata,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64,
        contentFingerprint: ContentFingerprint? = nil,
        isProvisional: Bool = false,
        otherName: String? = nil,
        unreadChange: Int64? = nil
    ) throws {
        guard volumeID > 0, folderID > 0, fileSize >= 0, metadata.kind == kind else {
            throw CatalogError.invalidMediaItem
        }
        if let contentFingerprint, contentFingerprint.fileSize != fileSize {
            throw CatalogError.invalidMediaItem
        }

        self.volumeID = volumeID
        self.folderID = folderID
        self.kind = kind
        self.path = path
        self.metadata = metadata
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.dateAdded = dateAdded
        self.contentFingerprint = contentFingerprint
        self.isProvisional = isProvisional && fileSize > 0
        self.otherName = otherName
        self.unreadChange = unreadChange
    }

    /// Describes an item whose file didn't change, but whose name is spelled
    /// differently now, or that got a fingerprint.
    public init(
        unchanged item: MediaItem,
        path: RelativePath,
        otherName: String?,
        contentFingerprint: ContentFingerprint? = nil
    ) throws {
        try self.init(
            volumeID: item.volumeID,
            folderID: item.folderID,
            kind: item.kind,
            path: path,
            metadata: item.metadata,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            dateAdded: item.dateAdded,
            contentFingerprint: contentFingerprint,
            isProvisional: item.isProvisional && contentFingerprint == nil,
            otherName: otherName
        )
    }

    /// Like `MediaItem.captureDate`.
    public var captureDate: Int64? {
        metadata.captureDate
    }

    /// The file name shown in the UI: the last component of the display path.
    public var displayName: String {
        path.lastComponent
    }
}

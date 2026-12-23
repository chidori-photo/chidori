/// A validated media item about to be inserted or updated in the catalog.
///
/// Drafts carry the indexer's `dateAdded` timestamp; persistence preserves the
/// stored ID and date added when an item with the same canonical path already
/// exists, updating only the technical file state and the spelling of the name.
/// A supplied fingerprint replaces the cached one; a nil fingerprint preserves it
/// only when file size and modification time are unchanged and clears it
/// otherwise. `isProvisional` marks a new item whose content has not been
/// hashed and compared across the whole library yet. Like `MediaItem`, invalid ID, size or
/// kind/metadata combinations cannot be represented.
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
    /// The earlier fingerprint of a labeled photo that another photo replaced.
    public let replacedFingerprint: ContentFingerprint?
    /// The color label the item had when the draft was made. A label change
    /// while a scan is running clears an earlier fingerprint, and an update
    /// from that scan must not restore it.
    public let colorLabel: Label?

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
        replacedFingerprint: ContentFingerprint? = nil,
        colorLabel: Label? = nil
    ) throws {
        guard volumeID > 0, folderID > 0, fileSize >= 0 else {
            throw CatalogError.invalidMediaItem
        }
        switch (kind, metadata) {
        case (.photo, .photo), (.video, .video), (.unsupported, .unsupported):
            break
        default:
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
        self.isProvisional = isProvisional
        self.otherName = otherName
        self.replacedFingerprint = replacedFingerprint
        self.colorLabel = colorLabel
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
            otherName: otherName,
            replacedFingerprint: item.replacedFingerprint,
            colorLabel: item.colorLabel
        )
    }

    /// The same, with an explicit earlier fingerprint, for example to forget
    /// one when the item's own file has that fingerprint again.
    public init(
        unchanged item: MediaItem,
        path: RelativePath,
        otherName: String?,
        contentFingerprint: ContentFingerprint? = nil,
        replacedFingerprint: ContentFingerprint?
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
            otherName: otherName,
            replacedFingerprint: replacedFingerprint,
            colorLabel: item.colorLabel
        )
    }

    /// The file name shown in the UI: the last component of the display path.
    public var displayName: String {
        path.lastComponent
    }
}

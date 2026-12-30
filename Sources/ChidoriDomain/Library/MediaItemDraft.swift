/// A validated media item about to be inserted or updated in the catalog.
///
/// Drafts carry the indexer's `dateAdded` timestamp; persistence preserves the
/// stored ID and date added when an item with the same canonical path already
/// exists, updating only the technical file state and the spelling of the name.
/// A supplied fingerprint replaces the cached one; a nil fingerprint preserves it
/// only when the file is the same (`KnownFile.isSameFile`) and clears it
/// otherwise. `isProvisional` marks an item that wasn't compared with the others
/// yet; an empty file never is, because it can't be told from other empty ones. Apart
/// from that, a draft never takes that mark away (`CatalogWriter.markCompared`).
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
        otherName: String? = nil
    ) throws {
        guard volumeID > 0, folderID > 0, fileSize >= 0, metadata.kind == kind,
              path.isAnotherSpelling(otherName) else {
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
    }

    /// Describes an item whose file didn't change, but whose name is spelled
    /// differently now.
    ///
    /// Takes no folder because it only forgets the second name of an item whose file is
    /// already present in the catalog. It doesn't save a file as present, so there is
    /// no missing folder to ask first.
    public init(unchanged item: MediaItem, path: RelativePath, otherName: String?) throws {
        try self.init(
            volumeID: item.volumeID,
            folderID: item.folderID,
            kind: item.kind,
            path: path,
            metadata: item.metadata,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            dateAdded: item.dateAdded,
            isProvisional: item.isProvisional,
            otherName: otherName
        )
    }

    /// Describes a listed file. `owner` is the item it belongs to, or nil if it needs a new one.
    ///
    /// Every new item is provisional until matching has compared it, and so is one
    /// that takes over another file. One that keeps its photo keeps its mark.
    ///
    /// - Throws: `CatalogError.folderMissing` if the folder can't hold present contents.
    public init(
        _ file: ListedFile, as reading: FileReading, owner: MediaItem?, in folder: Folder, dateAdded: Int64
    ) throws {
        try folder.checkContentsCanBePresent()
        let isUnchanged = owner.map(file.isFile) ?? false
        let isAnnotated = owner?.isAnnotated == true
        // An item with a label or keywords takes over a time that differs by less than a second once
        // its fingerprint was read. Otherwise it would be in doubt again at each check.
        let keepsTime = isUnchanged && !(isAnnotated && reading.fingerprint != nil)
        // What is known about the same file is still true. For a changed one it isn't, and
        // the video would count as read.
        let media = (reading.lacksFFprobe && isUnchanged ? nil : reading.media) ?? owner?.metadata ?? .unsupported
        try self.init(
            volumeID: folder.volumeID,
            folderID: folder.id,
            kind: media.kind,
            path: file.path,
            metadata: media,
            fileSize: file.fileSize,
            modifiedAt: keepsTime ? owner?.modifiedAt ?? file.modifiedAt : file.modifiedAt,
            dateAdded: dateAdded,
            contentFingerprint: reading.fingerprint,
            isProvisional: isUnchanged || isAnnotated ? owner?.isProvisional ?? true : true,
            otherName: file.otherName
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

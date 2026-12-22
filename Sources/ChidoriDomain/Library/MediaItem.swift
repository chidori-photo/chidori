/// One indexed regular non-junk file in the catalog (domain invariants D5, D7, D12, D17).
///
/// `id` is the stable catalog identifier; `path` is relative to the owning
/// volume and carries display spelling plus a canonical key. `modifiedAt` and
/// `dateAdded` are milliseconds since the Unix epoch. `contentFingerprint` is
/// nullable and computed lazily, never during the initial index. `isMissing`
/// marks a file no longer present at its indexed path while keeping identity
/// and any cached fingerprint for rename/move matching or relinking.
/// `isProvisional` marks an item created by a rescan that deferred or could not
/// finish hashing; once a scheduled rescan hashes it, it may reconcile with a
/// missing item's identity or clear the flag.
///
/// The throwing initializer keeps invalid combinations unrepresentable:
/// positive IDs, non-negative size, metadata matching `kind`, and a fingerprint
/// whose size matches the item's size.
public struct MediaItem: Hashable, Sendable {
    public let id: Int64
    public let volumeID: Int64
    public let folderID: Int64
    public let kind: MediaKind
    public let path: RelativePath
    public let randomKey: RandomKey
    public let metadata: TechnicalMetadata
    public let fileSize: Int64
    public let modifiedAt: Int64
    public let dateAdded: Int64
    public let contentFingerprint: ContentFingerprint?
    public let isMissing: Bool
    public let isProvisional: Bool
    public private(set) var colorLabel: Label?
    /// A second name for this file in its folder's last listing, which differs
    /// only by case or Unicode form. Nil if there was just one.
    public let otherName: String?

    public init(
        id: Int64,
        volumeID: Int64,
        folderID: Int64,
        kind: MediaKind,
        path: RelativePath,
        randomKey: RandomKey,
        metadata: TechnicalMetadata,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64,
        contentFingerprint: ContentFingerprint?,
        isMissing: Bool = false,
        isProvisional: Bool = false,
        colorLabel: Label? = nil,
        otherName: String? = nil
    ) throws {
        guard id > 0, volumeID > 0, folderID > 0, fileSize >= 0 else {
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

        self.id = id
        self.volumeID = volumeID
        self.folderID = folderID
        self.kind = kind
        self.path = path
        self.randomKey = randomKey
        self.metadata = metadata
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.dateAdded = dateAdded
        self.contentFingerprint = contentFingerprint
        self.isMissing = isMissing
        self.isProvisional = isProvisional
        self.colorLabel = colorLabel
        self.otherName = otherName
    }

    /// Returns a copy carrying the supplied color label; nil clears it.
    public func withColorLabel(_ label: Label?) -> MediaItem {
        var copy = self
        copy.colorLabel = label
        return copy
    }

    /// Whether a listing that shows `path` and `otherName` would change nothing
    /// about this file's names. Unlike `==`, it tells Unicode forms apart.
    public func isListed(as path: RelativePath, otherName: String?) -> Bool {
        self.path.hasSameDisplaySpelling(as: path)
            && RelativePath.isSameSpelling(self.otherName, otherName)
    }

    /// Whether `other` describes the same unchanged file, so a thumbnail of one
    /// also fits the other. Catalog details that say nothing about the file,
    /// such as a color label or a fingerprint computed later, may differ. So may
    /// the spelling of the name, because it is still the same path.
    public func isSameFile(as other: MediaItem) -> Bool {
        path.canonicalKey == other.path.canonicalKey
            && fileSize == other.fileSize
            && modifiedAt == other.modifiedAt
            && kind == other.kind
            && isMissing == other.isMissing
    }

    /// The file name shown in the UI: the last component of the display path.
    public var displayName: String {
        path.lastComponent
    }

    /// The local clock time at capture, in milliseconds as if that clock showed
    /// UTC, or nil when unavailable.
    public var captureDate: Int64? {
        switch metadata {
        case .photo(let photo):
            return photo.captureDate
        case .video(let video):
            return video.captureDate
        case .unsupported:
            return nil
        }
    }
}

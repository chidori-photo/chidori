/// One indexed regular non-junk file in the catalog (domain invariants D5, D7, D17).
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
    public private(set) var folderID: Int64
    public private(set) var kind: MediaKind
    public private(set) var path: RelativePath
    public private(set) var metadata: TechnicalMetadata
    public private(set) var fileSize: Int64
    public private(set) var modifiedAt: Int64
    public let dateAdded: Int64
    public private(set) var contentFingerprint: ContentFingerprint?
    public private(set) var isMissing: Bool
    public private(set) var isProvisional: Bool
    public private(set) var colorLabel: Label?
    public private(set) var rating: Rating
    /// Whether the item has any keywords. Which ones only `KeywordCatalog` says,
    /// because nothing that handles many items needs to know.
    public private(set) var hasKeywords: Bool
    /// A second name for this file in its folder's last listing, which is another
    /// spelling of the same name, differing only by case or Unicode form. Nil if
    /// there was just one, and always nil while the item is missing.
    public private(set) var otherName: String?

    /// Builds a new item, refusing a rating or keywords that an unsupported file cannot get.
    /// A stored row can still carry them from before; only `init(stored:...)` accepts that.
    public init(
        id: Int64,
        volumeID: Int64,
        folderID: Int64,
        kind: MediaKind,
        path: RelativePath,
        metadata: TechnicalMetadata,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64,
        contentFingerprint: ContentFingerprint?,
        isMissing: Bool = false,
        isProvisional: Bool = false,
        colorLabel: Label? = nil,
        rating: Rating = .unrated,
        hasKeywords: Bool = false,
        otherName: String? = nil
    ) throws {
        try self.init(
            id: id, volumeID: volumeID, folderID: folderID, kind: kind, path: path, metadata: metadata,
            fileSize: fileSize, modifiedAt: modifiedAt, dateAdded: dateAdded,
            contentFingerprint: contentFingerprint, isMissing: isMissing, isProvisional: isProvisional,
            colorLabel: colorLabel, rating: rating, hasKeywords: hasKeywords, otherName: otherName,
            allowsLegacyAnnotations: false
        )
    }

    /// Rebuilds an item from a catalog row. Unlike `init`, this keeps a rating or keywords that
    /// an unsupported file has from when it was a photo. Changes still go through `withRating(_:)`
    /// and `withKeywords(_:)`, which refuse new ones.
    public init(
        stored id: Int64,
        volumeID: Int64,
        folderID: Int64,
        kind: MediaKind,
        path: RelativePath,
        metadata: TechnicalMetadata,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64,
        contentFingerprint: ContentFingerprint?,
        isMissing: Bool = false,
        isProvisional: Bool = false,
        colorLabel: Label? = nil,
        rating: Rating = .unrated,
        hasKeywords: Bool = false,
        otherName: String? = nil
    ) throws {
        try self.init(
            id: id, volumeID: volumeID, folderID: folderID, kind: kind, path: path, metadata: metadata,
            fileSize: fileSize, modifiedAt: modifiedAt, dateAdded: dateAdded,
            contentFingerprint: contentFingerprint, isMissing: isMissing, isProvisional: isProvisional,
            colorLabel: colorLabel, rating: rating, hasKeywords: hasKeywords, otherName: otherName,
            allowsLegacyAnnotations: true
        )
    }

    private init(
        id: Int64,
        volumeID: Int64,
        folderID: Int64,
        kind: MediaKind,
        path: RelativePath,
        metadata: TechnicalMetadata,
        fileSize: Int64,
        modifiedAt: Int64,
        dateAdded: Int64,
        contentFingerprint: ContentFingerprint?,
        isMissing: Bool,
        isProvisional: Bool,
        colorLabel: Label?,
        rating: Rating,
        hasKeywords: Bool,
        otherName: String?,
        allowsLegacyAnnotations: Bool
    ) throws {
        // A second name that doesn't fit is dropped, as in `Folder`, and an empty file can't be told
        // from other empty ones, so it is never provisional. Correcting both is harmless and keeps
        // stored rows readable.
        let otherName = !isMissing && path.isAnotherSpelling(otherName) ? otherName : nil
        guard id > 0, volumeID > 0, folderID > 0, fileSize >= 0, metadata.kind == kind else {
            throw CatalogError.invalidMediaItem
        }
        if let contentFingerprint, contentFingerprint.fileSize != fileSize {
            throw CatalogError.invalidMediaItem
        }
        if !allowsLegacyAnnotations, kind == .unsupported, rating != .unrated || hasKeywords {
            throw CatalogError.invalidMediaItem
        }

        self.id = id
        self.volumeID = volumeID
        self.folderID = folderID
        self.kind = kind
        self.path = path
        self.metadata = metadata
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.dateAdded = dateAdded
        self.contentFingerprint = contentFingerprint
        self.isMissing = isMissing
        self.isProvisional = isProvisional && fileSize > 0
        self.colorLabel = colorLabel
        self.rating = rating
        self.hasKeywords = hasKeywords
        self.otherName = otherName
    }

    /// Whether the user gave the item a color label, a rating or keywords. It then stands for
    /// one photo for good (decision 0017, section 8). Whatever else the user can add
    /// to an item later has to count here too, in the same rule in SQL
    /// (`CatalogDatabase.isAnnotatedSQL`), and in `withAnnotations(of:)` and `takingOver(_:)`.
    public var isAnnotated: Bool {
        colorLabel != nil || rating != .unrated || hasKeywords
    }

    /// Whether a new item with the same fingerprint can turn out to be this one's photo. One that
    /// is new itself, and has nothing from the user, waits to be compared first. The rule is in
    /// SQL too (`CatalogDatabase.missingSizesToMatchSQL`).
    public var canBeMatched: Bool {
        contentFingerprint != nil && (!isProvisional || isAnnotated)
    }

    /// Whether the user can give the item keywords. It can still have some if not: a photo
    /// that can't be decoded for a while is stored as unsupported and keeps its own.
    public var canGetKeywords: Bool { kind.canGetKeywords }

    /// Whether the user can rate or reject the item. As with keywords, one that can't have a
    /// rating can still have one from before.
    public var canGetRating: Bool { kind != .unsupported }

    /// Whether the item matters when somebody asks which ratings several items have. A file that
    /// can't get one only does if it has one from before.
    public var countsForRatings: Bool { canGetRating || rating != .unrated }

    /// Returns a copy with this rating, or nil if an unsupported file cannot get one.
    /// `.unrated` is allowed for every item, to clear a rating that an unsupported file has from before.
    public func withRating(_ rating: Rating) -> MediaItem? {
        guard rating == .unrated || canGetRating else {
            return nil
        }
        if rating == self.rating {
            return self
        }
        var copy = self
        copy.rating = rating
        return copy
    }

    /// Returns a copy carrying the supplied color label; nil clears it. Every item can get a label.
    public func withColorLabel(_ label: Label?) -> MediaItem {
        var copy = self
        copy.colorLabel = label
        return copy
    }

    /// Returns a copy that has keywords, or none, or nil if an unsupported file cannot get them.
    /// Removing them is allowed for every item, so a file that has them from before can lose them.
    public func withKeywords(_ hasKeywords: Bool) -> MediaItem? {
        guard !hasKeywords || canGetKeywords else {
            return nil
        }
        if hasKeywords == self.hasKeywords {
            return self
        }
        var copy = self
        copy.hasKeywords = hasKeywords
        return copy
    }

    /// Returns a copy with what the user gave `other` instead of this item, or with
    /// nothing if there is no other one.
    public func withAnnotations(of other: MediaItem?) -> MediaItem {
        var copy = self
        copy.colorLabel = other?.colorLabel
        copy.rating = other?.rating ?? .unrated
        copy.hasKeywords = other?.hasKeywords ?? false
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
    /// the spelling of the name, because it is still the same path. But two known fingerprints
    /// that differ are two photos.
    public func isSameFile(as other: MediaItem) -> Bool {
        path.canonicalKey == other.path.canonicalKey
            && fileSize == other.fileSize
            && modifiedAt == other.modifiedAt
            && kind == other.kind
            && isMissing == other.isMissing
            && (contentFingerprint == nil || other.contentFingerprint == nil
                || contentFingerprint == other.contentFingerprint)
    }

    /// Whether this item, as the catalog has it now, is still where `shown` says,
    /// with the same file. If not, a label, rating or keyword meant for `shown` could end up on
    /// another photo. Everything else may differ, such as the spelling of the
    /// name, so that a change to an unchanged photo is never refused.
    public func isStillInPlace(_ shown: MediaItem) -> Bool {
        isInSamePlace(as: shown)
            && KnownFile(self).isSameFile(size: shown.fileSize, modifiedAt: shown.modifiedAt)
    }

    /// Whether both have the same name in the same folder, whichever files they stand for.
    public func isInSamePlace(as other: MediaItem) -> Bool {
        folderID == other.folderID && path.canonicalName == other.path.canonicalName
    }

    /// This missing item once it has taken over the place and the file of `newItem`,
    /// because both turned out to be the same photo (D7, D17). The new item is removed then.
    ///
    /// Preconditions: this item is missing, `newItem` is present, and both have the same content
    /// fingerprint. It keeps its ID, volume and date added, and what the user gave either of the
    /// two. It is an ordinary item afterwards, because its photo is known.
    ///
    /// Returns nil if a precondition doesn't hold, or if the two have different labels or ratings:
    /// then both stay as they are.
    public func takingOver(_ newItem: MediaItem) -> MediaItem? {
        guard isMissing, !newItem.isMissing, contentFingerprint == newItem.contentFingerprint else {
            return nil
        }
        guard canTakeOverLabel(of: newItem), canTakeOverRating(of: newItem) else {
            return nil
        }
        // It starts as a copy of this item, not of the new one. So if a later property is
        // forgotten here, the item keeps its own instead of losing what the user added.
        var item = self
        item.folderID = newItem.folderID
        item.kind = newItem.kind
        item.path = newItem.path
        item.otherName = newItem.otherName
        item.metadata = newItem.metadata
        item.fileSize = newItem.fileSize
        item.modifiedAt = newItem.modifiedAt
        item.contentFingerprint = newItem.contentFingerprint
        item.isMissing = false
        item.isProvisional = false
        item.colorLabel = colorLabel ?? newItem.colorLabel
        item.rating = rating == .unrated ? newItem.rating : rating
        item.hasKeywords = hasKeywords || newItem.hasKeywords
        return item
    }

    /// Two different labels are never merged. Keywords can't contradict each other, so
    /// they never prevent anything.
    private func canTakeOverLabel(of newItem: MediaItem) -> Bool {
        colorLabel == nil || newItem.colorLabel == nil || colorLabel == newItem.colorLabel
    }

    /// The same for ratings. Rejected and stars contradict each other too.
    private func canTakeOverRating(of newItem: MediaItem) -> Bool {
        rating == .unrated || newItem.rating == .unrated || rating == newItem.rating
    }

    /// The file name shown in the UI: the last component of the display path.
    public var displayName: String {
        path.lastComponent
    }

    /// The local clock time at capture, in milliseconds as if that clock showed
    /// UTC, or nil when unavailable.
    public var captureDate: Int64? {
        metadata.captureDate
    }
}

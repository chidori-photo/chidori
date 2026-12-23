/// A labeled photo that another photo replaced under the same name (decision
/// 0017).
///
/// The item keeps the label for now, but the label belongs to this photo. If it
/// turns up elsewhere, or if the item goes missing, the item stands for this
/// photo again. So it has every detail that tells whether a file is this one.
public struct ReplacedPhoto: Hashable, Sendable {
    public let fingerprint: ContentFingerprint
    public let modifiedAt: Int64
    public let captureDate: Int64

    public init(fingerprint: ContentFingerprint, modifiedAt: Int64, captureDate: Int64) {
        self.fingerprint = fingerprint
        self.modifiedAt = modifiedAt
        self.captureDate = captureDate
    }
}

extension MediaItem {
    /// The replaced photo that this item remembers once it describes the file of
    /// `draft`.
    ///
    /// Call it on the item as the catalog has it, in the transaction that saves
    /// the draft. The user can change the label while files are being read, and
    /// a draft made from an older copy of the item must not undo that.
    ///
    /// - Only a labeled item remembers a photo.
    /// - Another capture date means that the new file may be another photo.
    ///   Unless both have one, it counts as an edit.
    /// - While the new file can't be read, nobody can tell, so the photo is
    ///   remembered until it can (`isReplacementUnreadable`).
    /// - After several replacements, the label still belongs to the first photo.
    /// - Nothing is left to remember if the item's own file is that photo.
    public func replacedPhoto(after draft: MediaItemDraft) -> ReplacedPhoto? {
        guard colorLabel != nil else {
            return nil
        }
        let isUnchanged = KnownFile(self).isSameFile(size: draft.fileSize, modifiedAt: draft.modifiedAt)
        let ownFingerprint = draft.contentFingerprint ?? (isUnchanged ? contentFingerprint : nil)
        let earlier: ReplacedPhoto
        let isConfirmed: Bool
        if let replacedPhoto {
            earlier = replacedPhoto
            isConfirmed = !isReplacementUnreadable
        } else if !isMissing, !isUnchanged, let contentFingerprint, let captureDate {
            earlier = ReplacedPhoto(
                fingerprint: contentFingerprint,
                modifiedAt: modifiedAt,
                captureDate: captureDate
            )
            isConfirmed = false
        } else {
            return nil
        }
        guard ownFingerprint != earlier.fingerprint else {
            return nil
        }
        if isConfirmed || draft.kind == .unsupported {
            return earlier
        }
        guard let newCaptureDate = draft.captureDate, newCaptureDate != earlier.captureDate else {
            return nil
        }
        return earlier
    }

    /// Whether the file that replaced a remembered photo couldn't be read yet,
    /// for example because it is still being copied. It may turn out to be an
    /// edit of that photo.
    public var isReplacementUnreadable: Bool {
        replacedPhoto != nil && kind == .unsupported
    }

    /// Whether this missing item may take over the file of `newItem`, as far as
    /// labels are concerned. Two different labels are never merged (D17). Neither
    /// is one that belongs to a photo that `newItem`'s file replaced.
    public func canTakeOverLabel(of newItem: MediaItem) -> Bool {
        guard let colorLabel, let newLabel = newItem.colorLabel else {
            return true
        }
        return colorLabel == newLabel && newItem.replacedPhoto == nil
    }

    /// Whether this item's label belongs to the photo of `newItem`, so that the
    /// two may swap places. The name keeps labels away from backups such as
    /// `IMG_0001.JPG_original`, which exiftool leaves when it corrects dates.
    ///
    /// Without a fingerprint of its own, this item's file may be the remembered
    /// photo again. A new item with that photo is then only a copy. With one, it
    /// is another photo, or else nothing would be remembered
    /// (`replacedPhoto(after:)`).
    public func canSwapPlaces(with newItem: MediaItem) -> Bool {
        guard let colorLabel, let replacedPhoto, !isReplacementUnreadable,
              contentFingerprint != nil else {
            return false
        }
        return replacedPhoto.fingerprint == newItem.contentFingerprint
            && path.canonicalName == newItem.path.canonicalName
            && (newItem.colorLabel == nil || newItem.colorLabel == colorLabel)
    }

    /// The label that the new item keeps when it takes the replacement's place.
    /// A label for the old photo stays with the old photo; one for a photo that
    /// the new item remembers stays with the new item.
    public var labelAfterSwap: Label? {
        replacedPhoto == nil ? nil : colorLabel
    }
}

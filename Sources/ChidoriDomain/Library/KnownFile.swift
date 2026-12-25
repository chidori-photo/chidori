/// The file a media item was last seen with, for deciding which item a file on
/// the NAS belongs to (domain invariant D5, decision 0017).
///
/// Several items can share one name: at most one that is present, and missing
/// ones whose files are gone. Camera names repeat, so the name alone doesn't
/// tell whether a missing photo is back or a new one took its name.
public struct KnownFile: Hashable, Sendable {
    public let itemID: Int64
    public let isMissing: Bool
    public let fileSize: Int64
    public let modifiedAt: Int64
    /// Whether the user gave the item a color label or keywords. It then stands for
    /// this one photo and never for another.
    public let isAnnotated: Bool
    public let fingerprint: ContentFingerprint?
    /// `MediaItem.unreadChange`: if it isn't nil, `fingerprint` may be that of a photo which
    /// was in this place before the user gave the item something. Then the item belongs to the
    /// file in its place. The fingerprint only helps to find it elsewhere.
    public let unreadChange: Int64?

    public init(
        itemID: Int64,
        isMissing: Bool,
        fileSize: Int64,
        modifiedAt: Int64,
        isAnnotated: Bool,
        fingerprint: ContentFingerprint?,
        unreadChange: Int64? = nil
    ) {
        self.itemID = itemID
        self.isMissing = isMissing
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.isAnnotated = isAnnotated
        self.fingerprint = fingerprint
        self.unreadChange = unreadChange
    }

    public init(_ item: MediaItem) {
        self.init(
            itemID: item.id,
            isMissing: item.isMissing,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            isAnnotated: item.isAnnotated,
            fingerprint: item.contentFingerprint,
            unreadChange: item.unreadChange
        )
    }

    /// Whether a file with this size and modification time, in milliseconds
    /// since the Unix epoch, is the same one. Only whole seconds count, because
    /// not every way to copy a file back keeps the rest.
    public func isSameFile(size: Int64, modifiedAt: Int64) -> Bool {
        fileSize == size && Self.isSameTime(self.modifiedAt, modifiedAt)
    }

    /// The part of `isSameFile` about modification times, for code that has no
    /// item yet.
    public static func isSameTime(_ lhs: Int64, _ rhs: Int64) -> Bool {
        second(of: lhs) == second(of: rhs)
    }

    /// Whether `fingerprint` shows another photo than this one. If either isn't known, or the
    /// user means the file, whatever it is (`unreadChange`), this is false.
    public func isOtherPhoto(than fingerprint: ContentFingerprint?) -> Bool {
        unreadChange == nil && hasOtherFingerprint(than: fingerprint)
    }

    /// Whether both fingerprints are known and differ.
    public func hasOtherFingerprint(than fingerprint: ContentFingerprint?) -> Bool {
        guard let fingerprint, let known = self.fingerprint else {
            return false
        }
        return fingerprint != known
    }

    /// Whether a file that `isSameFile` accepts may still be another photo than the
    /// annotated one, so that its fingerprint has to decide.
    ///
    /// Without a fingerprint of its own there is nothing to compare, so such an item keeps
    /// the file.
    ///
    /// - Parameter hasTwin: Whether another photo in the catalog has the same size and
    ///   modification time.
    public func needsProof(ofFileModifiedAt modifiedAt: Int64, hasTwin: Bool) -> Bool {
        isAnnotated && fingerprint != nil && (hasTwin || self.modifiedAt != modifiedAt)
    }

    /// Chooses the item that a file belongs to, among those with its name.
    ///
    /// - The present item keeps its file.
    /// - A missing item comes back only for the same file. Of several that fit, one with
    ///   the file's fingerprint comes back, or else the newest.
    /// - Any other file is another photo. A present item without a label or keywords
    ///   takes it over. One with them doesn't, unless `fingerprint`, which is that of
    ///   the new file, says that only the time changed.
    /// - A file with the same size and time is another photo too if both fingerprints are
    ///   known and differ. Then no item takes it over, also none without a label: the ID
    ///   tells whose thumbnail is in the cache, where the two have the same key (D18).
    ///
    /// Returns nil if the file needs a new item. If the present item isn't the owner,
    /// its file is gone. The caller marks it missing if it is annotated, and removes it
    /// otherwise, because nothing the user added depends on it (decision 0017).
    public static func owner(
        ofFileWithSize size: Int64,
        modifiedAt: Int64,
        fingerprint: ContentFingerprint?,
        among known: [KnownFile]
    ) -> KnownFile? {
        let present = known.first { !$0.isMissing }
        let looksUnchanged = present?.isSameFile(size: size, modifiedAt: modifiedAt) ?? false
        if let present, looksUnchanged, !present.isOtherPhoto(than: fingerprint) {
            return present
        }
        let returning = known.filter {
            $0.isMissing && $0.isSameFile(size: size, modifiedAt: modifiedAt)
                && !$0.isOtherPhoto(than: fingerprint)
        }
        let proven = returning.filter { fingerprint != nil && $0.fingerprint == fingerprint }
        if let returning = (proven.isEmpty ? returning : proven).max(by: { $0.itemID < $1.itemID }) {
            return returning
        }
        guard let present, present.isAnnotated || looksUnchanged else {
            return present
        }
        return fingerprint != nil && fingerprint == present.fingerprint ? present : nil
    }

    /// Rounds down, also before 1970, where Swift's division rounds up.
    private static func second(of milliseconds: Int64) -> Int64 {
        let (seconds, rest) = milliseconds.quotientAndRemainder(dividingBy: 1_000)
        return rest < 0 ? seconds - 1 : seconds
    }
}

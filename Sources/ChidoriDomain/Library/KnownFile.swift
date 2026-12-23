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
    /// Only needed for an annotated item.
    public let fingerprint: ContentFingerprint?

    public init(
        itemID: Int64,
        isMissing: Bool,
        fileSize: Int64,
        modifiedAt: Int64,
        isAnnotated: Bool,
        fingerprint: ContentFingerprint?
    ) {
        self.itemID = itemID
        self.isMissing = isMissing
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.isAnnotated = isAnnotated
        self.fingerprint = fingerprint
    }

    public init(_ item: MediaItem) {
        self.init(
            itemID: item.id,
            isMissing: item.isMissing,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt,
            isAnnotated: item.isAnnotated,
            fingerprint: item.contentFingerprint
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

    /// Chooses the item that a file belongs to, among those with its name.
    ///
    /// - The present item keeps its file.
    /// - A missing item comes back only for the same file. Of several that fit, the
    ///   newest comes back.
    /// - Any other file is another photo. A present item without a label or keywords
    ///   takes it over. One with them doesn't, unless `fingerprint`, which is that of
    ///   the new file, says that only the time changed.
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
        if let present, present.isSameFile(size: size, modifiedAt: modifiedAt) {
            return present
        }
        let returning = known
            .filter { $0.isMissing && $0.isSameFile(size: size, modifiedAt: modifiedAt) }
            .max { $0.itemID < $1.itemID }
        if let returning {
            return returning
        }
        guard let present, present.isAnnotated else {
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

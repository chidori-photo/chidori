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

    public init(itemID: Int64, isMissing: Bool, fileSize: Int64, modifiedAt: Int64) {
        self.itemID = itemID
        self.isMissing = isMissing
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
    }

    public init(_ item: MediaItem) {
        self.init(
            itemID: item.id,
            isMissing: item.isMissing,
            fileSize: item.fileSize,
            modifiedAt: item.modifiedAt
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
    /// - The present item keeps its file, also when the file changed.
    /// - A missing item comes back only for the same file. If a present item
    ///   took its place meanwhile, that one's file is gone, and the caller must
    ///   mark it missing. Of several that fit, the newest comes back.
    ///
    /// Returns nil if the file needs a new item.
    public static func owner(
        ofFileWithSize size: Int64,
        modifiedAt: Int64,
        among known: [KnownFile]
    ) -> KnownFile? {
        let present = known.first { !$0.isMissing }
        if let present, present.isSameFile(size: size, modifiedAt: modifiedAt) {
            return present
        }
        let returning = known
            .filter { $0.isMissing && $0.isSameFile(size: size, modifiedAt: modifiedAt) }
            .max { $0.itemID < $1.itemID }
        return returning ?? present
    }

    /// Rounds down, also before 1970, where Swift's division rounds up.
    private static func second(of milliseconds: Int64) -> Int64 {
        let (seconds, rest) = milliseconds.quotientAndRemainder(dividingBy: 1_000)
        return rest < 0 ? seconds - 1 : seconds
    }
}

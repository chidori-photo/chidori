/// A file size of which there is an item to match, and whether a round of matching can go past it
/// (decision 0017, section 4; issue #1166).
public struct SizeToMatch: Equatable, Sendable {
    /// A size with more items than this never has to wait, because finding that out could take long.
    /// Matching reads those in steps.
    public static let mostItems = 100

    public let fileSize: Int64
    /// Whether nothing about its items can be decided yet, and there is nothing to look up either:
    ///
    /// - One of them is provisional, isn't missing and has no fingerprint. So it could be the same photo as
    ///   any other. One in a folder that failed before it was ever finished doesn't count, because
    ///   nothing reads it.
    /// - Of those that aren't missing, none that can be matched (`MediaItem.canBeMatched`) has the
    ///   fingerprint of another one that is provisional. The place of such an item is looked up all the
    ///   same, because another photo can be there, and that one's size may not have to wait.
    ///
    /// The catalog doesn't know which files a check couldn't read. Those hold up nothing.
    public let hasToWait: Bool

    public init(fileSize: Int64, hasToWait: Bool) {
        self.fileSize = fileSize
        self.hasToWait = hasToWait
    }
}

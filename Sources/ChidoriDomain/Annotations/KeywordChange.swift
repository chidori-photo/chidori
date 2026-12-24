/// Another name for a keyword. Its photos don't change.
public struct KeywordRename: Equatable, Sendable {
    public let keywordID: Int64
    public let before: KeywordName
    public let after: KeywordName

    public init(keywordID: Int64, before: KeywordName, after: KeywordName) {
        self.keywordID = keywordID
        self.before = before
        self.after = after
    }
}

/// How much deleting a keyword would delete.
public struct KeywordDeletionSize: Equatable, Sendable {
    /// The keyword and all that are nested in it.
    public let keywordCount: Int
    /// The photos that have any of them, each once, missing ones included.
    public let photoCount: Int

    public init(keywordCount: Int, photoCount: Int) {
        self.keywordCount = keywordCount
        self.photoCount = photoCount
    }
}

/// What adding, removing or deleting keywords really changed, with everything that undoing it
/// needs (decision 0021, section 4).
public struct KeywordChange: Equatable, Sendable {
    public enum Kind: Sendable {
        case added, removed
    }

    /// A photo that got or lost keywords, with its file at that time. If the file is
    /// another one later, undoing leaves the photo out.
    public struct Photo: ChangedPhoto, Hashable {
        public let itemID: Int64
        public let fileSize: Int64
        public let modifiedAt: Int64
        /// Only those that it didn't have before, or doesn't have anymore.
        ///
        /// Swift copies an array only when it is changed. So photos with the same
        /// keywords can share one array, and the catalog makes sure they do: the
        /// changes of a large selection stay in memory until chidori quits.
        public let keywordIDs: [Int64]

        public init(itemID: Int64, fileSize: Int64, modifiedAt: Int64, keywordIDs: [Int64]) {
            self.itemID = itemID
            self.fileSize = fileSize
            self.modifiedAt = modifiedAt
            self.keywordIDs = keywordIDs
        }
    }

    public let kind: Kind
    /// Photos on which the change did nothing aren't here.
    public let photos: [Photo]
    /// The keywords that were created for the change, each after its parent.
    public let newKeywords: [Keyword]
    /// The keywords that were deleted with the change, each after its parent.
    public let deletedKeywords: [Keyword]
    /// `MatchHistory.count` when it was made.
    public let matchCount: Int

    public init(
        _ kind: Kind, photos: [Photo] = [], newKeywords: [Keyword] = [], deletedKeywords: [Keyword] = [],
        matchCount: Int = 0
    ) {
        self.kind = kind
        self.photos = photos
        self.newKeywords = newKeywords
        self.deletedKeywords = deletedKeywords
        self.matchCount = matchCount
    }
}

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

/// A keyword that exists, to put into another one. It keeps its ID, so its photos and what
/// is nested in it stay with it.
public struct KeywordMove: Hashable, Sendable {
    public let keywordID: Int64
    /// The keyword to put it into, which is created if it is missing.
    public let target: KeywordChoice

    public init(_ keywordID: Int64, into target: KeywordChoice) {
        self.keywordID = keywordID
        self.target = target
    }
}

/// How much deleting a keyword would delete, and what comes along if it is moved.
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

/// What adding, removing, moving or deleting keywords really changed, with everything that undoing it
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

    /// A keyword that is in another place now.
    public struct Move: Equatable, Sendable {
        public let keywordID: Int64
        /// The keyword it was in, or nil if it was at the top.
        public let before: Int64?
        public let after: Int64?

        public init(keywordID: Int64, before: Int64?, after: Int64?) {
            self.keywordID = keywordID
            self.before = before
            self.after = after
        }
    }

    public let kind: Kind
    /// Photos on which the change did nothing aren't here.
    public let photos: [Photo]
    /// The keywords that were created for the change, each after its parent.
    public let newKeywords: [Keyword]
    /// The keywords that were deleted with the change, each after its parent.
    public let deletedKeywords: [Keyword]
    /// In the order in which they were moved, because one can depend on the one before.
    public let moves: [Move]
    /// `MatchHistory.count` when it was made.
    public let matchCount: Int
    /// `matchCount` of the change that the user made, if this undid or redid it. It says which
    /// photo that was for (`MatchHistory.wasForOtherPhoto`).
    public let madeAt: Int
    /// Whether this took back what the user did, so that undoing it means doing that again.
    public let isUndo: Bool
    /// How many of the items got nothing because they can't get keywords
    /// (`MediaItem.canGetKeywords`).
    public let leftOutCount: Int
    /// How many of `photos` can't get keywords and only had one from before, so that a message
    /// can call them files. Not counted when a keyword is deleted, because no message needs it.
    public let otherCount: Int

    /// Whether nothing was changed, neither photos nor the keywords themselves.
    public var isEmpty: Bool {
        photos.isEmpty && newKeywords.isEmpty && deletedKeywords.isEmpty && moves.isEmpty
    }

    public init(
        _ kind: Kind, photos: [Photo] = [], newKeywords: [Keyword] = [], deletedKeywords: [Keyword] = [],
        moves: [Move] = [], matchCount: Int = 0, madeAt: Int? = nil, isUndo: Bool = false, leftOutCount: Int = 0,
        otherCount: Int = 0
    ) {
        self.kind = kind
        self.photos = photos
        self.newKeywords = newKeywords
        self.deletedKeywords = deletedKeywords
        self.moves = moves
        self.matchCount = matchCount
        self.madeAt = madeAt ?? matchCount
        self.isUndo = isUndo
        self.leftOutCount = leftOutCount
        self.otherCount = otherCount
    }
}

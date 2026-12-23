/// What adding or removing keywords really changed, with everything that undoing it
/// needs (decision 0021, section 4).
public struct KeywordChange: Equatable, Sendable {
    public enum Kind: Sendable {
        case added, removed
    }

    /// A photo that got or lost keywords, with its file at that time. If the file is
    /// another one later, undoing leaves the photo out.
    public struct Photo: Hashable, Sendable {
        public let itemID: Int64
        public let fileSize: Int64
        public let modifiedAt: Int64
        /// Only those that it didn't have before, or doesn't have anymore.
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

    public init(_ kind: Kind, photos: [Photo] = [], newKeywords: [Keyword] = []) {
        self.kind = kind
        self.photos = photos
        self.newKeywords = newKeywords
    }
}

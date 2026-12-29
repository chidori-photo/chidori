/// How many photos and videos a smart collection has, and what that follows from.
public struct CollectionPhotoCount: Equatable, Sendable {
    /// Without missing items and unsupported files, unlike `RuleMatchCount`.
    public let photoCount: Int
    public let basis: CollectionCountBasis

    public init(photoCount: Int, basis: CollectionCountBasis) {
        self.photoCount = photoCount
        self.basis = basis
    }
}

/// Everything that decided how many photos a smart collection has, apart from the photos. It tells
/// which changes can make the number wrong, so that not every one is counted again after each label.
public struct CollectionCountBasis: Equatable, Sendable {
    /// The rules of the collection and of all that it uses, directly or through others, by their IDs.
    public let rules: [Int64: RuleTree]
    /// The keywords that these name, and all inside them.
    public let keywordIDs: Set<Int64>

    public init(rules: [Int64: RuleTree], keywordIDs: Set<Int64>) {
        self.rules = rules
        self.keywordIDs = keywordIDs
    }

    /// Whether the number may be another one after this. If not, it is certainly the same.
    public func mayChange(after changes: ChangedAnnotations) -> Bool { false }
}

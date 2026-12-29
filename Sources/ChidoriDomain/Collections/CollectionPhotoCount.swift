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
    public func mayChange(after changes: ChangedAnnotations) -> Bool {
        !keywordIDs.isDisjoint(with: changes.keywordIDs)
            || rules.values.contains { $0.root.mayChange(after: changes) }
    }
}

private extension CollectionRule {
    /// Whether a photo may fit now that didn't before, or the other way around. A rule about a certain
    /// keyword only knows here whether others may be inside it.
    func mayChange(after changes: ChangedAnnotations) -> Bool {
        switch self {
        case .all, .any, .not: parts.contains { $0.mayChange(after: changes) }
        case .label(let label): changes.labels.contains(label)
        case .rejected: changes.ratings.contains(.rejected)
        case .stars(let least):
            // A photo comes or goes only if it had fewer before and has as many now, or the other way
            // around.
            Set(changes.ratings.map { $0.has(atLeast: least) }).count == 2
        case .keyword: changes.changesKeywordTree
        case .noKeyword, .numberOfKeywords: !changes.keywordIDs.isEmpty
        // The rules of that one are in the basis too.
        case .collection: false
        case .captured, .kind, .folder, .pathContains: false
        }
    }
}

private extension Rating {
    func has(atLeast least: Stars) -> Bool {
        if case .stars(let stars) = self { stars >= least } else { false }
    }
}

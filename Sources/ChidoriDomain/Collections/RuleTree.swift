/// One rule of a smart collection: what an item has to be, or a combination of
/// other rules (decision 0023).
///
/// Every rule is either true or false for an item, also if the item lacks what the
/// rule asks about. So `not` finds exactly the items that the rule doesn't find.
///
/// `indirect` lets a rule contain rules: Swift then stores them behind a pointer.
public indirect enum CollectionRule: Hashable, Sendable {
    case all([CollectionRule])
    case any([CollectionRule])
    case not(CollectionRule)
    /// Nil stands for "no label", as everywhere else.
    case label(Label?)
    /// Is rejected. `not` around it finds all others, with and without stars.
    case rejected
    /// Has so many stars or more. Rejected and unrated items have none.
    case stars(atLeast: Rating.Stars)
    /// Has this keyword itself or, if `includesNested`, one nested in it.
    case keyword(Int64, includesNested: Bool)
    case noKeyword
    /// Was given so many keywords. `exactly` 0 finds the same as `noKeyword`.
    case numberOfKeywords(NumberOfKeywords.Condition)
    case captured(CaptureDateRange)
    case kind(MediaKind)
    case folder(Int64, includesSubfolders: Bool)
    /// Has this text in its path: in a folder's name, in its filename or across several.
    case pathContains(PathText)
    /// Is in another smart collection. `not` around it means "is not in".
    case collection(Int64)

    /// The rules directly inside this one.
    var parts: [CollectionRule] {
        switch self {
        case .all(let rules), .any(let rules): rules
        case .not(let rule): [rule]
        case .label, .rejected, .stars, .keyword, .noKeyword, .numberOfKeywords, .captured, .kind, .folder,
             .pathContains, .collection: []
        }
    }

    /// A description that is the same for rules that find the same items, and that depends only on
    /// what a rule is: its kind, its values, the IDs it names and the canonical text of path rules.
    /// Display spelling and hash values are not part of it. A group's rules are sorted by their
    /// keys, so the order in which they were put there isn't either. Lengths keep the joined keys
    /// unambiguous.
    fileprivate var canonicalKey: String { canonicalKey(of: self) }

    fileprivate func canonicalKey(of rule: CollectionRule) -> String {
        func field(_ value: String) -> String { "\(value.utf8.count):\(value)" }
        func number(_ value: Int64) -> String { field(String(value)) }
        func optional(_ value: Int64?) -> String { value.map { "1" + number($0) } ?? "0" }
        func flag(_ value: Bool) -> String { field(value ? "1" : "0") }
        func group(_ name: String, _ rules: [CollectionRule]) -> String {
            let keys = rules.map(canonicalKey).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
            return name + keys.map(field).joined()
        }
        return switch rule {
        case .all(let rules): group("all", rules)
        case .any(let rules): group("any", rules)
        case .not(let inner): "not" + field(canonicalKey(of: inner))
        case .label(let label): "label" + (label.map { "1" + field($0.rawValue) } ?? "0")
        case .rejected: "rejected"
        case .stars(let stars): "stars" + field(String(stars.rawValue))
        case .keyword(let id, let includesNested): "keyword" + number(id) + flag(includesNested)
        case .noKeyword: "noKeyword"
        case .numberOfKeywords(let condition):
            switch condition {
            case .exactly(let count): "numberExactly" + field(String(count.value))
            case .lessThan(let count): "numberLessThan" + field(String(count.value))
            case .atMost(let count): "numberAtMost" + field(String(count.value))
            case .atLeast(let count): "numberAtLeast" + field(String(count.value))
            case .moreThan(let count): "numberMoreThan" + field(String(count.value))
            case .between(let range):
                "numberBetween" + field(String(range.lowerBound.value)) + field(String(range.upperBound.value))
            }
        case .captured(let range): "captured" + optional(range.from) + optional(range.before)
        case .kind(let kind): "kind" + field(kind.rawValue)
        case .folder(let id, let includesSubfolders): "folder" + number(id) + flag(includesSubfolders)
        case .pathContains(let text): "path" + field(text.canonicalText)
        case .collection(let id): "collection" + number(id)
        }
    }

    fileprivate var target: RuleTarget? {
        switch self {
        case .keyword(let id, _): .keyword(id)
        case .folder(let id, _): .folder(id)
        case .collection(let id): .collection(id)
        case .all, .any, .not, .label, .rejected, .stars, .noKeyword, .numberOfKeywords, .captured, .kind,
             .pathContains: nil
        }
    }
}

/// When a photo or video was taken, in milliseconds of local clock time like
/// `MediaItem.captureDate`. An item without a capture date is in no range.
public struct CaptureDateRange: Hashable, Sendable {
    /// The first moment that belongs to the range, or nil if it has no start.
    public let from: Int64?
    /// The first moment after the range, or nil if it has no end. A range of days ends
    /// at the start of the next day, so nothing in the last second can be forgotten.
    public let before: Int64?

    /// Nil if the range has neither start nor end, or is empty.
    public init?(from: Int64?, before: Int64?) {
        if let from, let before, from >= before { return nil }
        guard from != nil || before != nil else { return nil }
        self.from = from
        self.before = before
    }
}

/// Something in the catalog that a rule names by its ID.
public enum RuleTarget: Hashable, Sendable {
    case keyword(Int64)
    case folder(Int64)
    case collection(Int64)
}

/// The rules of a smart collection, checked: no group is empty, and there are neither
/// too many rules nor too many levels (domain invariant D15).
///
/// Whether the rules make a loop depends on the other collections, so
/// `CollectionUses` answers that.
public struct RuleTree: Hashable, Sendable {
    /// Far more than anyone would build by hand. SQLite limits how deep and long a
    /// query can be, and a damaged catalog mustn't fill the memory.
    public static let maxDepth = 10
    public static let maxRuleCount = 200

    public let root: CollectionRule
    /// Groups count too.
    public let ruleCount: Int
    /// What the rules name, in the order of the rules and each only once.
    public let targets: [RuleTarget]

    /// - Throws: `CatalogError.invalidRuleTree`. An empty group is refused because
    ///   "all of nothing" finds everything, and "any of nothing" finds nothing.
    public init(_ root: CollectionRule) throws {
        var ruleCount = 0
        var targets: [RuleTarget] = []
        // Recursion is safe, because it ends at `maxDepth`.
        func check(_ rule: CollectionRule, depth: Int) throws {
            ruleCount += 1
            guard depth <= Self.maxDepth, ruleCount <= Self.maxRuleCount else {
                throw CatalogError.invalidRuleTree
            }
            switch rule {
            case .all([]), .any([]): throw CatalogError.invalidRuleTree
            default: break
            }
            if let target = rule.target, !targets.contains(target) { targets.append(target) }
            for part in rule.parts { try check(part, depth: depth + 1) }
        }
        try check(root, depth: 1)
        self.root = root
        self.ruleCount = ruleCount
        self.targets = targets
    }

    /// Whether both have the same rules in the same groups, in whatever order. Then they find the
    /// same items.
    public func hasSameRules(as other: RuleTree) -> Bool { root.canonicalKey == other.root.canonicalKey }

    /// Whether a rule about the path can find something else in one of these folders, or in one inside them, than
    /// it would with other names for them and the folders above them (`PathText.isAbout`).
    ///
    /// - Parameter paths: As for `PathText.isAbout`, each folder's with its old names and with its new ones.
    public func hasPathRule(aboutFoldersAt paths: [String]) -> Bool {
        pathTexts.contains { text in paths.contains(where: text.isAbout) }
    }

    /// The texts that the rules look for in paths.
    var pathTexts: [PathText] {
        func texts(_ rule: CollectionRule) -> [PathText] {
            if case .pathContains(let text) = rule { [text] } else { rule.parts.flatMap(texts) }
        }
        return texts(root)
    }

    /// The smart collections that the rules name.
    public var usedCollectionIDs: Set<Int64> {
        Set(targets.compactMap { target in
            if case .collection(let id) = target { id } else { nil }
        })
    }
}

public extension RuleTree {
    /// Rules that find what a filter shows of a population.
    ///
    /// - Throws: `CatalogError.invalidRuleTree` if the filter has too many keywords.
    init(_ filter: MediaFilter, in population: Population) throws {
        // In the same order each time. Sets have none.
        let keywords = filter.keywordIDs.sorted().map { CollectionRule.keyword($0, includesNested: true) }
        let labels = ([nil] + Label.allCases).filter(filter.labels.contains).map(CollectionRule.label)
        let shown: CollectionRule = switch population {
        case .folder(let id, let includesSubfolders): .folder(id, includesSubfolders: includesSubfolders)
        case .collection(let id): .collection(id)
        }
        try self.init(.all(
            [shown]
                + keywords + (labels.isEmpty ? [] : [.any(labels)])
                + (filter.rating.map { [$0.rule] } ?? [])))
    }
}

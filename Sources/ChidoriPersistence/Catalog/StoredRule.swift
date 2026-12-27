import Foundation
import ChidoriDomain

/// How a rule of a smart collection is stored: as JSON with one key that says what kind
/// it is, such as `{"keyword":12,"nested":true}` (decision 0023).
///
/// Catalogs have these keys and values, so none of them ever changes its meaning. A new
/// kind of rule, or a new option of one, gets a new key. A version that doesn't know a key
/// refuses the rules instead of leaving a part of them out. The key "collection" always
/// holds the ID of a smart collection, because a trigger looks for it.
///
/// `Codable` is Swift's protocol for reading and writing formats such as JSON. The
/// compiler could write this code for an enum, but not in such a short form.
struct StoredRule: Codable {
    let rule: CollectionRule

    init(_ rule: CollectionRule) {
        self.rule = rule
    }

    /// Any key, also an unknown one. With an enum of the known keys, Swift would drop the
    /// others without a word.
    private struct Key: CodingKey, ExpressibleByStringLiteral {
        let stringValue: String
        var intValue: Int? { nil }

        init(stringLiteral value: String) { stringValue = value }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: any Decoder) throws {
        // Rules inside each other are decoded inside each other. `RuleTree` checks the
        // depth again, but this ends before a damaged catalog uses up the stack.
        guard decoder.codingPath.count <= 2 * RuleTree.maxDepth else {
            throw CatalogError.invalidRuleTree
        }
        let values = try decoder.container(keyedBy: Key.self)
        func rules(_ key: Key) throws -> [CollectionRule] {
            try values.decode([StoredRule].self, forKey: key).map(\.rule)
        }
        func number(_ key: Key) throws -> NumberOfKeywords {
            guard let number = NumberOfKeywords(try values.decode(Int.self, forKey: key)) else {
                throw CatalogError.invalidRuleTree
            }
            return number
        }
        let keys = Set(values.allKeys.map(\.stringValue))
        switch keys {
        case ["all"]: rule = .all(try rules("all"))
        case ["any"]: rule = .any(try rules("any"))
        case ["not"]: rule = .not(try values.decode(StoredRule.self, forKey: "not").rule)
        case ["label"]:
            rule = .label(try values.decode(String?.self, forKey: "label").map { name in
                guard let label = Label(rawValue: name) else { throw CatalogError.invalidRuleTree }
                return label
            })
        case ["rejected"]:
            guard try values.decode(Bool.self, forKey: "rejected") else { throw CatalogError.invalidRuleTree }
            rule = .rejected
        case ["minStars"]:
            guard let stars = Rating.Stars(rawValue: try values.decode(Int.self, forKey: "minStars")) else {
                throw CatalogError.invalidRuleTree
            }
            rule = .stars(atLeast: stars)
        case ["keyword"]:
            guard try values.decodeNil(forKey: "keyword") else { throw CatalogError.invalidRuleTree }
            rule = .noKeyword
        case ["keyword", "nested"]:
            rule = .keyword(
                try values.decode(Int64.self, forKey: "keyword"),
                includesNested: try values.decode(Bool.self, forKey: "nested"))
        case ["keywordCount"]: rule = .numberOfKeywords(.exactly(try number("keywordCount")))
        case ["keywordCountBelow"]: rule = .numberOfKeywords(.lessThan(try number("keywordCountBelow")))
        case ["keywordCountTo"]: rule = .numberOfKeywords(.atMost(try number("keywordCountTo")))
        case ["keywordCountFrom"]: rule = .numberOfKeywords(.atLeast(try number("keywordCountFrom")))
        case ["keywordCountAbove"]: rule = .numberOfKeywords(.moreThan(try number("keywordCountAbove")))
        case ["keywordCountFrom", "keywordCountTo"]:
            rule = .numberOfKeywords(.between(try number("keywordCountFrom"), and: try number("keywordCountTo")))
        case ["capturedFrom"], ["capturedBefore"], ["capturedFrom", "capturedBefore"]:
            guard let range = CaptureDateRange(
                from: try values.decodeIfPresent(Int64.self, forKey: "capturedFrom"),
                before: try values.decodeIfPresent(Int64.self, forKey: "capturedBefore")
            ) else { throw CatalogError.invalidRuleTree }
            rule = .captured(range)
        case ["kind"]:
            guard let kind = MediaKind(rawValue: try values.decode(String.self, forKey: "kind")) else {
                throw CatalogError.invalidRuleTree
            }
            rule = .kind(kind)
        case ["folder", "subfolders"]:
            rule = .folder(
                try values.decode(Int64.self, forKey: "folder"),
                includesSubfolders: try values.decode(Bool.self, forKey: "subfolders"))
        case ["pathContains"]:
            guard let text = PathText(try values.decode(String.self, forKey: "pathContains")) else {
                throw CatalogError.invalidRuleTree
            }
            rule = .pathContains(text)
        case ["collection"]: rule = .collection(try values.decode(Int64.self, forKey: "collection"))
        default: throw CatalogError.invalidRuleTree
        }
    }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        switch rule {
        case .all(let rules): try values.encode(rules.map(StoredRule.init), forKey: "all")
        case .any(let rules): try values.encode(rules.map(StoredRule.init), forKey: "any")
        case .not(let rule): try values.encode(StoredRule(rule), forKey: "not")
        // `encode` writes nil as null, unlike `encodeIfPresent`.
        case .label(let label): try values.encode(label?.rawValue, forKey: "label")
        case .rejected: try values.encode(true, forKey: "rejected")
        case .stars(let stars): try values.encode(stars.rawValue, forKey: "minStars")
        case .noKeyword: try values.encodeNil(forKey: "keyword")
        case .numberOfKeywords(let condition):
            switch condition {
            case .exactly(let number): try values.encode(number.value, forKey: "keywordCount")
            case .lessThan(let number): try values.encode(number.value, forKey: "keywordCountBelow")
            case .atMost(let number): try values.encode(number.value, forKey: "keywordCountTo")
            case .atLeast(let number): try values.encode(number.value, forKey: "keywordCountFrom")
            case .moreThan(let number): try values.encode(number.value, forKey: "keywordCountAbove")
            case .between(let numbers):
                try values.encode(numbers.lowerBound.value, forKey: "keywordCountFrom")
                try values.encode(numbers.upperBound.value, forKey: "keywordCountTo")
            }
        case .keyword(let id, let includesNested):
            try values.encode(id, forKey: "keyword")
            try values.encode(includesNested, forKey: "nested")
        case .captured(let range):
            try values.encodeIfPresent(range.from, forKey: "capturedFrom")
            try values.encodeIfPresent(range.before, forKey: "capturedBefore")
        case .kind(let kind): try values.encode(kind.rawValue, forKey: "kind")
        case .folder(let id, let includesSubfolders):
            try values.encode(id, forKey: "folder")
            try values.encode(includesSubfolders, forKey: "subfolders")
        case .pathContains(let text): try values.encode(text.text, forKey: "pathContains")
        case .collection(let id): try values.encode(id, forKey: "collection")
        }
    }

    /// The text for the catalog. The same rules always give the same text.
    static func text(of rules: RuleTree) throws -> String {
        let encoder = JSONEncoder()
        // Without the second option, a slash would become `\/`.
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(StoredRule(rules.root)), as: UTF8.self)
    }

    /// How many bytes of text the catalog reads at most. The longest text that `text(of:)`
    /// writes is much shorter.
    static let maxTextLength = 1_000 * RuleTree.maxRuleCount

    /// Reads what `text(of:)` wrote. Throws any error if it is something else. Whoever reads
    /// the text from the catalog checks `maxTextLength` before.
    static func rules(in text: String) throws -> RuleTree {
        try RuleTree(JSONDecoder().decode(StoredRule.self, from: Data(text.utf8)).rule)
    }
}

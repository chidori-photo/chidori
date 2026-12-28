import ChidoriDomain
import Foundation

/// Turns the rules of LightCraft's smart albums into those of chidori (#470, section 4).
///
/// Each rule either means the same in both programs or refuses the whole album. What LightCraft's
/// rules mean is in `Rule::matches` in its `rules.rs`, and `Filter::matches_in` in `query.rs`, at
/// c425fc976a: the build that writes the maintainer's library.
///
/// Whether a collection really finds the same is checked afterwards, by `SharedPhotos.compare`.
struct RuleTranslator {
    struct Translation {
        /// Nil if something is refused.
        var rules: RuleTree?
        var refusals: [CollectionRefusal] = []
        var keywordRules: [TakeoverReport.Collection.KeywordRule] = []
    }

    private struct Keyword {
        let path: [String]
        /// In lower case, as LightCraft compares them.
        let levels: [ExactText]
        let whole: String
        let place: KeywordPlace
    }

    private let keywords: [Keyword]
    /// Those that each keyword of chidori is nested in.
    private let tree: KeywordTree
    /// In lower case too.
    private let labelNames: [Label: ExactText]
    private let places: PhotoPlaces

    /// What the album that is being translated uses.
    private var used: [UInt64: Result<Int64, CollectionRefusal>] = [:]
    private var result = Translation()

    init(_ library: LightCraftLibrary, _ keywordPlaces: [KeywordPlace], _ tree: KeywordTree, _ places: PhotoPlaces) {
        keywords = zip(library.keywords, keywordPlaces).map { keyword, place in
            let levels = keyword.path.map(lowercasedAsInLightCraft)
            return Keyword(
                path: keyword.path, levels: levels.map(ExactText.init), whole: levels.joined(separator: "|"), place: place)
        }
        self.tree = tree
        labelNames = library.labelNames.mapValues { ExactText(text: lowercasedAsInLightCraft($0)) }
        self.places = places
    }

    /// - Parameter used: The collection in chidori for each album that the filter names, or why
    ///   there is none.
    mutating func translate(_ filter: AlbumFilter, using used: [UInt64: Result<Int64, CollectionRefusal>]) -> Translation {
        self.used = used
        result = Translation()
        let parts = filter.members.sorted { $0.key < $1.key }.compactMap { part($0.key, $0.value) }
        // Every refusal makes a part nil. So nothing is left out without one.
        guard result.refusals.isEmpty else { return result }
        if parts.isEmpty {
            refuse(.emptyGroup)
        } else if let rules = try? RuleTree(parts.count == 1 ? parts[0] : .all(parts)) {
            result.rules = rules
        } else {
            refuse(.tooManyRules)
        }
        return result
    }

    /// Always nil, so that a rule can return it.
    @discardableResult
    private mutating func refuse(_ refusal: CollectionRefusal) -> CollectionRule? {
        if !result.refusals.contains(refusal) { result.refusals.append(refusal) }
        return nil
    }

    // MARK: - The filter and its groups

    private mutating func part(_ name: String, _ value: JSONValue) -> CollectionRule? {
        guard value != .null, value != AlbumFilter.defaults[name] else { return nil }
        switch (name, value) {
        case ("ruleSet", _): return group(value)
        case ("flag", _): return flag("is", value)
        case ("album", _): return album("is", value)
        // Unlike in a rule, this is always the color, whatever name it has.
        case ("label", .string(let label)): return Label(rawValue: label).map { .label($0) } ?? refuse(.filter(name))
        case ("labels", .array(let values)):
            let labels = values.compactMap { Label(rawValue: $0.text) }
            return labels.count == values.count ? any(labels.map { .label($0) }) : refuse(.filter(name))
        case ("keyword", .string(let text)):
            // This one and those inside it, by the full path.
            let wanted = lowercasedAsInLightCraft(text)
            return keywords(text, includesNested: true) {
                $0.whole.utf8.elementsEqual(wanted.utf8) || $0.whole.utf8.starts(with: (wanted + "|").utf8)
            }
        default: return refuse(.filter(name))
        }
    }

    private mutating func group(_ group: JSONValue) -> CollectionRule? {
        guard case .array(let all) = group["rules"], !all.isEmpty else { return refuse(.emptyGroup) }
        let rules = all.compactMap { rule($0) }
        switch group["match"] {
        case .string("all"): return .all(rules)
        case .string("any"): return .any(rules)
        case .string("none"): return .not(.any(rules))
        default: return refuse(.value(field: "match", group["match"].text))
        }
    }

    private mutating func rule(_ rule: JSONValue) -> CollectionRule? {
        if case .object = rule["group"] { return group(rule["group"]) }
        let field = rule["field"].text, comparison = rule["op"].text, value = rule["value"]
        return switch field {
        case "label": label(comparison, value)
        case "flag": flag(comparison, value)
        case "album": album(comparison, value)
        case "keywords": keywords(comparison, value)
        case "keywordCount": keywordCount(comparison, value)
        case "filePath": path(comparison, value)
        case "captureDate": captured(comparison, value)
        // Stars are among these. In LightCraft, a rejected photo keeps them, and in chidori it never
        // has any. So "at least 3 stars" doesn't find the same.
        default: refuse(.field(field))
        }
    }

    // MARK: - Labels, flags and other collections

    /// For fields that only have "is" and "isn't".
    private mutating func isOrNot(_ field: String, _ comparison: String, _ rule: CollectionRule?) -> CollectionRule? {
        switch comparison {
        case "is": rule
        case "isNot": rule.map { .not($0) }
        default: refuse(.comparison(field: field, comparison))
        }
    }

    private func any(_ rules: [CollectionRule]) -> CollectionRule { rules.count == 1 ? rules[0] : .any(rules) }

    /// A label fits by the word for its color and by its own name. So one text can mean two labels.
    private mutating func label(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        // LightCraft makes text of anything else, such as "5" of 5.
        guard let wanted = compared(value).map(ExactText.init) else { return refuse(.value(field: "label", value.text)) }
        let fitting = ([nil] + Label.allCases).filter { label in
            wanted.text == label?.rawValue ?? "none" || label.flatMap { labelNames[$0] } == wanted
        }
        return isOrNot("label", comparison, fitting.isEmpty
            ? refuse(.value(field: "label", value.text)) : any(fitting.map { .label($0) }))
    }

    /// chidori only has rejected photos.
    private mutating func flag(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        let isRejected = ["reject", "rejected"].contains(compared(value))
        return isOrNot("flag", comparison, isRejected ? .rejected : refuse(.value(field: "flag", value.text)))
    }

    private mutating func album(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        guard let id = value.albumID else { return refuse(.value(field: "album", value.text)) }
        let rule: CollectionRule? = switch used[id] ?? .failure(.usesDeleted(id)) {
        case .success(let id): .collection(id)
        case .failure(let refusal): refuse(refusal)
        }
        // LightCraft once compared the IDs of albums like numbers, and shows such a rule as "isn't"
        // since (`RuleSet::upgrade`).
        let isOld = ["gte", "lte", "gt", "lt", "between"].contains(comparison)
        return isOrNot("album", isOld ? "isNot" : comparison, rule)
    }

    // MARK: - Keywords

    private mutating func keywords(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        switch comparison {
        case "isEmpty": return .noKeyword
        case "isNotEmpty": return .not(.noKeyword)
        case "contains", "notContains", "is", "startsWith": break
        default: return refuse(.comparison(field: "keywords", comparison))
        }
        guard let wanted = compared(value), !wanted.isEmpty else {
            return refuse(.value(field: "keywords", value.text))
        }
        switch comparison {
        case "startsWith":
            return keywords(value.text, includesNested: true) { $0.whole.utf8.starts(with: wanted.utf8) }
        case "is":
            // One level, wherever it is, or the full path. Nothing inside that has the same path.
            let isPath = wanted.unicodeScalars.contains("|"), level = ExactText(text: wanted)
            return keywords(value.text, includesNested: !isPath) {
                isPath ? $0.whole.utf8.elementsEqual(wanted.utf8) : $0.levels.contains(level)
            }
        default:
            let words = wanted.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map(String.init)
            let rule = keywords(value.text, includesNested: true) { keyword in
                words.allSatisfy { keyword.whole.utf8.contains($0.utf8) }
            }
            return comparison == "contains" ? rule : rule.map { .not($0) }
        }
    }

    /// The comparison stays, and the number becomes the whole one that finds the same: no photo has 2.5
    /// keywords, so "more than 2.5" is "more than 2", and "at least 2.5" is "at least 3". Where there is
    /// none, as for "is 2.5", the rule is refused.
    ///
    /// LightCraft allows a tiny difference for some comparisons and not for others (`num_op` in its
    /// `rules.rs`). So these are the same calculations as there, and only then the number is rounded.
    private mutating func keywordCount(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        /// Nil for one that `NumberOfKeywords` can't hold.
        func whole(_ number: Double?) -> NumberOfKeywords? { number.flatMap(Int.init(exactly:)).flatMap { NumberOfKeywords($0) } }
        // For "at least" and "less than", 0 finds the same as every number below it.
        func up(_ number: Double) -> NumberOfKeywords? { whole(max(0, number.rounded(.up))) }
        func down(_ number: Double) -> NumberOfKeywords? { whole(number.rounded(.down)) }
        func nearest(_ number: Double) -> NumberOfKeywords? { whole(abs(number.rounded() - number) < 1e-6 ? number.rounded() : nil) }

        let number = value.plainNumber
        let condition: NumberOfKeywords.Condition?
        switch comparison {
        case "is", "isNot": condition = number.flatMap(nearest).map { .exactly($0) }
        case "gte": condition = number.flatMap { up($0 - 1e-9) }.map { .atLeast($0) }
        case "lte": condition = number.flatMap { down($0 + 1e-9) }.map { .atMost($0) }
        case "gt": condition = number.flatMap(down).map { .moreThan($0) }
        case "lt": condition = number.flatMap(up).map { .lessThan($0) }
        case "between":
            if case .array(let both) = value, both.count == 2, let one = both[0].plainNumber, let other = both[1].plainNumber,
               let first = up(min(one, other)), let last = down(max(one, other)), first <= last {
                condition = .between(first...last)
            } else {
                condition = nil
            }
        default: return refuse(.comparison(field: "keywordCount", comparison))
        }
        guard let condition else { return refuse(.value(field: "keywordCount", value.text)) }
        return comparison == "isNot" ? .not(Self.rule(condition)) : Self.rule(condition)
    }

    /// "None" and "at least one" are rules of their own, which chidori shows as "has none" and "has any".
    private static func rule(_ condition: NumberOfKeywords.Condition) -> CollectionRule {
        switch condition {
        case .exactly(let number) where number.value == 0, .atMost(let number) where number.value == 0,
             .lessThan(let number) where number.value == 1: .noKeyword
        case .between(let numbers) where numbers.upperBound.value == 0: .noKeyword
        case .atLeast(let number) where number.value == 1, .moreThan(let number) where number.value == 0: .not(.noKeyword)
        default: .numberOfKeywords(condition)
        }
    }

    /// The keywords that fit now, by their IDs. If all those inside one fit too, only that one is
    /// named, and chidori finds the others with it. If chidori has something else inside it, such as a
    /// keyword that he added or moved there, those that fit are named one by one.
    private mutating func keywords(
        _ text: String, includesNested: Bool, where fits: (Keyword) -> Bool
    ) -> CollectionRule? {
        let fitting = keywords.filter(fits)
        guard !fitting.isEmpty else { return refuse(.noKeyword(text)) }
        // Without one of them, the rule would find other photos.
        if let missing = fitting.first(where: { $0.place.id == nil }) { return refuse(.missingKeyword(missing.path)) }
        // As they are nested in chidori, where he may have moved one since an earlier run.
        func above(_ id: Int64) -> some Sequence<Int64> { tree.path(of: id).dropLast().lazy.map(\.id) }
        var complete = includesNested ? Set(fitting.compactMap(\.place.id)) : []
        let others = Set(tree.keywords.map(\.id)).subtracting(complete)
        for other in others where !complete.isEmpty { complete.subtract(above(other)) }
        var named: [(rule: CollectionRule, keyword: TakeoverReport.Collection.KeywordRule.Named)] = []
        for keyword in fitting {
            guard let id = keyword.place.id, !above(id).contains(where: complete.contains) else { continue }
            named.append((
                .keyword(id, includesNested: complete.contains(id)), .init(path: keyword.path, includesNested: complete.contains(id))))
        }
        result.keywordRules.append(.init(text: text, keywords: named.map(\.keyword)))
        return any(named.map(\.rule))
    }

    // MARK: - Paths

    private mutating func path(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        guard ["contains", "notContains"].contains(comparison) else {
            return refuse(.comparison(field: "filePath", comparison))
        }
        guard case .string(let typed) = value else { return refuse(.value(field: "filePath", value.text)) }
        // To LightCraft, both slashes separate names.
        let wanted = withSlashes(trimmedText(typed))
        // `PathText` makes one of two slashes, and in LightCraft no path has two.
        guard !wanted.utf8.contains("//".utf8), wanted == "/" || PathText(wanted) != nil else {
            return refuse(.value(field: "filePath", typed))
        }
        let rule: CollectionRule? = switch places.meaning(of: wanted) {
        case .folder(let id): .folder(id, includesSubfolders: true)
        case .belowRoot: PathText(wanted).map { .pathContains($0) }
        case .unknownFolder: refuse(.unknownFolder(trimmedText(typed)))
        case .severalMountPoints: refuse(.severalMountPoints(trimmedText(typed)))
        case .noSlashAtTheEnd: refuse(.noSlashAtTheEnd(trimmedText(typed)))
        case .outsideRoot: refuse(.outsideRoot(trimmedText(typed)))
        }
        return comparison == "contains" ? rule : rule.map { .not($0) }
    }

    // MARK: - Dates

    /// LightCraft compares dates as text, so "2019-07" is all of July. Both programs have the time
    /// that the camera showed.
    private mutating func captured(_ comparison: String, _ value: JSONValue) -> CollectionRule? {
        let range: CaptureDateRange?
        switch comparison {
        case "is":
            let time = timeSpan(value)
            range = CaptureDateRange(from: time?.lowerBound, before: time?.upperBound)
        case "after": range = CaptureDateRange(from: timeSpan(value)?.upperBound, before: nil)
        case "before": range = CaptureDateRange(from: nil, before: timeSpan(value)?.lowerBound)
        case "between":
            guard case .array(let both) = value, both.count == 2, let first = timeSpan(both[0]), let last = timeSpan(both[1]) else {
                range = nil
                break
            }
            range = CaptureDateRange(from: first.lowerBound, before: last.upperBound)
        default: return refuse(.comparison(field: "captureDate", comparison))
        }
        return range.map { .captured($0) } ?? refuse(.value(field: "captureDate", value.text))
    }

    private func timeSpan(_ value: JSONValue) -> Range<Int64>? {
        guard case .string(let text) = value else { return nil }
        return spanOfTime(trimmedText(text))
    }

    /// Text as LightCraft compares it with labels, flags and keywords.
    private func compared(_ value: JSONValue) -> String? {
        guard case .string(let text) = value else { return nil }
        return lowercasedAsInLightCraft(trimmedText(text))
    }
}

/// From the first to the last moment of a year, month, day, hour, minute or second, such as
/// `2019-07` or `2019-07-14T15:21`, in milliseconds as `CaptureDateRange` has them. Nil for anything
/// else, also for a day that no month has.
func spanOfTime(_ text: String) -> Range<Int64>? {
    let bytes = Array(text.utf8), lengths = [4, 7, 10, 13, 16, 19]
    guard lengths.contains(bytes.count), text.wholeMatch(of: /[-0-9T: ]+/) != nil else { return nil }
    // Everything that is missing is the first one. `secondsOfCapture` checks the characters between.
    let first = text + "0001-01-01T00:00:00".dropFirst(bytes.count)
    func number(_ start: Int, _ length: Int) -> Int { Int(first.dropFirst(start).prefix(length)) ?? 0 }
    let year = number(0, 4), month = number(5, 2), day = number(8, 2)
    guard year > 0, number(17, 2) < 60, let start = secondsOfCapture(first) else { return nil }
    let next = month == 12 ? (year: year + 1, month: 1) : (year: year, month: month + 1)
    let endOfMonth = secondsSince1970(year: next.year, month: next.month, day: 1)
    guard secondsSince1970(year: year, month: month, day: day) < endOfMonth else { return nil }
    let end = switch bytes.count {
    case 4: secondsSince1970(year: year + 1, month: 1, day: 1)
    case 7: endOfMonth
    case 10: start + 86_400
    case 13: start + 3_600
    case 16: start + 60
    default: start + 1
    }
    return start * 1_000..<end * 1_000
}

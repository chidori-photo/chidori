import ChidoriDomain
import Foundation

/// Which photos a smart album has in LightCraft, by LightCraft's own rules: `Filter::matches_in` in
/// its `query.rs` and `Rule::matches` in `rules.rs`, at c425fc976a, which writes the maintainer's
/// library.
///
/// This checks `RuleTranslator`, so it is written on its own and shares none of its decisions: it
/// compares text and dates as LightCraft does and knows nothing about chidori. A rule that it doesn't
/// know makes the whole album unknown, and nobody can compare that one.
struct LightCraftRules {
    typealias Test = (RulePhoto) -> Bool

    private let filters: [UInt64: AlbumFilter]
    private let labelNames: [Label: [UInt8]]
    private let keywords: KeywordSets
    /// Nil for those that it doesn't know, and for one that is being worked out: it uses itself.
    private var tests: [UInt64: Test?] = [:]

    init(_ filters: [UInt64: AlbumFilter], labelNames: [Label: String], _ keywords: KeywordSets) {
        self.filters = filters
        self.labelNames = labelNames.mapValues { Array(lowercasedAsInLightCraft($0).utf8) }
        self.keywords = keywords
    }

    /// Nil if the album is no smart one, or has a rule that this program doesn't know.
    mutating func test(for album: UInt64) -> Test? {
        if let known = tests[album] { return known }
        tests.updateValue(nil, forKey: album)
        let test = filters[album].flatMap { self.test(for: $0) }
        tests.updateValue(test, forKey: album)
        return test
    }

    private mutating func test(for filter: AlbumFilter) -> Test? {
        var tests: [Test] = [{ !$0.isHidden }]
        for (name, value) in filter.restrictions {
            guard let test = member(name, value) else { return nil }
            tests.append(test)
        }
        return { photo in tests.allSatisfy { $0(photo) } }
    }

    private mutating func member(_ name: String, _ value: JSONValue) -> Test? {
        switch (name, value) {
        case ("ruleSet", _): return group(value)
        case ("flag", .string("reject")): return { $0.isRejected }
        case ("label", .string(let text)): return Label(rawValue: text).map { label in { $0.label == label } }
        case ("labels", .array(let values)):
            let labels = values.map { Label(rawValue: $0.text) }
            return labels.contains(nil) ? nil : { photo in photo.label != nil && labels.contains(photo.label) }
        case ("keyword", .string(let text)):
            // The keyword or what is inside it (`is_under`). Neither text is trimmed.
            let wanted = Array(lowercasedAsInLightCraft(text).utf8), inside = wanted + [UInt8(ascii: "|")]
            return anyKeyword { $0.elementsEqual(wanted) || $0.starts(with: inside) }
        case ("album", _): return value.albumID.flatMap { test(for: $0) }
        default: return nil
        }
    }

    private mutating func group(_ group: JSONValue) -> Test? {
        guard case .array(let rules) = group["rules"] else { return nil }
        var tests: [Test] = []
        for rule in rules {
            guard let test = if case .object = rule["group"] { self.group(rule["group"]) } else { self.rule(rule) } else { return nil }
            tests.append(test)
        }
        return switch group["match"] {
        case .string("all"): { photo in tests.allSatisfy { $0(photo) } }
        case .string("any"): { photo in tests.contains { $0(photo) } }
        case .string("none"): { photo in !tests.contains { $0(photo) } }
        default: nil
        }
    }

    private mutating func rule(_ rule: JSONValue) -> Test? {
        let comparison = rule["op"].text, value = rule["value"]
        switch rule["field"].text {
        case "label":
            guard let wanted = lowercased(value) else { return nil }
            return isOrNot(comparison) { [labelNames] photo in
                guard let label = photo.label else { return wanted.elementsEqual("none".utf8) }
                return wanted.elementsEqual(label.rawValue.utf8) || labelNames[label] == wanted
            }
        case "flag":
            guard let wanted = lowercased(value), wanted == Array("reject".utf8) || wanted == Array("rejected".utf8) else { return nil }
            return isOrNot(comparison) { $0.isRejected }
        case "album":
            // Anything but "is" means "isn't" (`RuleSet::upgrade`).
            guard let test = value.albumID.flatMap({ test(for: $0) }) else { return nil }
            return comparison == "is" ? test : { !test($0) }
        case "keywords": return keywords(comparison, value)
        case "keywordCount": return keywordCount(comparison, value)
        case "filePath": return path(comparison, value)
        case "captureDate": return captured(comparison, value)
        default: return nil
        }
    }

    private func isOrNot(_ comparison: String, _ test: @escaping Test) -> Test? {
        switch comparison {
        case "is": test
        case "isNot": { !test($0) }
        default: nil
        }
    }

    // MARK: - Text

    /// The bytes that LightCraft compares.
    private func lowercased(_ value: JSONValue) -> [UInt8]? {
        guard case .string(let text) = value else { return nil }
        return Array(lowercasedAsInLightCraft(trimmedText(text)).utf8)
    }

    /// Asks each keyword once, and then each set of them.
    private func anyKeyword(_ fits: ([UInt8]) -> Bool) -> Test {
        let fitting = keywords.texts.map { fits(Array($0.utf8)) }
        let sets = keywords.sets.map { set in set.texts.contains { fitting[Int($0)] } }
        return { sets[Int($0.keywords)] }
    }

    /// Text without anything in it is no keyword.
    private func hasNoKeywords() -> Test {
        let hasSome = anyKeyword { !trimmedText(String(decoding: $0, as: UTF8.self)).isEmpty }
        let hasOthers = keywords.sets.map(\.hasOthers)
        return { !hasSome($0) && !hasOthers[Int($0.keywords)] }
    }

    private func keywords(_ comparison: String, _ value: JSONValue) -> Test? {
        let hasNone = hasNoKeywords()
        if comparison == "isEmpty" { return hasNone }
        if comparison == "isNotEmpty" { return { !hasNone($0) } }
        guard let wanted = lowercased(value) else { return nil }
        func trimmed(_ keyword: [UInt8]) -> [UInt8] { Array(trimmedText(String(decoding: keyword, as: UTF8.self)).utf8) }
        switch comparison {
        case "is":
            return anyKeyword { keyword in
                trimmed(keyword) == wanted
                    || keyword.split(separator: UInt8(ascii: "|"), omittingEmptySubsequences: false).contains { trimmed(Array($0)) == wanted }
            }
        case "startsWith": return anyKeyword { trimmed($0).starts(with: wanted) }
        case "contains", "notContains":
            let words = String(decoding: wanted, as: UTF8.self).unicodeScalars.split(whereSeparator: \.properties.isWhitespace)
                .map { Array(String($0).utf8) }
            let contains = anyKeyword { keyword in
                let keyword = String(decoding: keyword, as: UTF8.self)
                return words.allSatisfy { contains(keyword, $0) }
            }
            return comparison == "contains" ? contains : { !contains($0) }
        default: return nil
        }
    }

    /// `Photo::keyword_count` and `num_op`. One that only chidori has counts too.
    private func keywordCount(_ comparison: String, _ value: JSONValue) -> Test? {
        let fits: (Double) -> Bool
        if comparison == "between" {
            guard case .array(let both) = value, both.count == 2, let a = both[0].plainNumber, let b = both[1].plainNumber else { return nil }
            fits = { $0 >= min(a, b) && $0 <= max(a, b) }
        } else {
            guard let wanted = value.plainNumber else { return nil }
            switch comparison {
            case "is": fits = { abs($0 - wanted) < 1e-6 }
            case "isNot": fits = { abs($0 - wanted) >= 1e-6 }
            case "gte": fits = { $0 >= wanted - 1e-9 }
            case "lte": fits = { $0 <= wanted + 1e-9 }
            case "gt": fits = { $0 > wanted }
            case "lt": fits = { $0 < wanted }
            default: return nil
            }
        }
        // A keyword with all its levels is one.
        let names = keywords.texts.map { ExactText(text: trimmedText($0)) }
        let sets = keywords.sets.map { set in
            fits(Double(Set(set.texts.map { names[Int($0)] }.filter { !$0.text.isEmpty }).count + (set.hasOthers ? 1 : 0)))
        }
        return { sets[Int($0.keywords)] }
    }

    private func path(_ comparison: String, _ value: JSONValue) -> Test? {
        guard let wanted = lowercased(value)?.map({ $0 == UInt8(ascii: "\\") ? UInt8(ascii: "/") : $0 }), !wanted.isEmpty else { return nil }
        return switch comparison {
        case "contains": { contains($0.path, wanted) }
        case "notContains": { !contains($0.path, wanted) }
        default: nil
        }
    }

    // MARK: - Dates

    /// Dates are text: "2019-07" is the beginning of every time in July (`date_op`).
    private func captured(_ comparison: String, _ value: JSONValue) -> Test? {
        func date(_ value: JSONValue) -> [UInt8]? {
            guard case .string(let text) = value else { return nil }
            var bytes = Array(trimmedText(text).utf8)
            if bytes.count > 10, bytes[10] == UInt8(ascii: " ") { bytes[10] = UInt8(ascii: "T") }
            return bytes.isEmpty ? nil : bytes
        }
        if comparison == "between" {
            guard case .array(let both) = value, both.count == 2, let first = date(both[0]), let last = date(both[1]) else { return nil }
            return { photo in
                guard !photo.captured.isEmpty, compare(photo.captured, first).order >= 0 else { return false }
                let end = compare(photo.captured, last)
                return end.order <= 0 || end.isPrefix
            }
        }
        guard let wanted = date(value) else { return nil }
        return switch comparison {
        case "is": { compare($0.captured, wanted).isPrefix }
        case "after": { photo in
            let result = compare(photo.captured, wanted)
            return result.order > 0 && !result.isPrefix
        }
        case "before": { !$0.captured.isEmpty && compare($0.captured, wanted).order < 0 }
        default: nil
        }
    }
}

/// Whether these bytes are anywhere in the text. Unlike `String.contains`, it finds an "é" only
/// where it is stored the same way.
private func contains(_ text: String, _ part: [UInt8]) -> Bool {
    // Strings of Swift give out their bytes without a copy, but only as something that may change.
    var text = text
    return text.withUTF8 { memmem($0.baseAddress, $0.count, part, part.count) != nil }
}

/// - Returns: `order` below 0 if the text comes first, and whether the text begins with `other`.
private func compare(_ text: String, _ other: [UInt8]) -> (order: Int, isPrefix: Bool) {
    var text = text
    return text.withUTF8 { bytes in
        let order = memcmp(bytes.baseAddress, other, min(bytes.count, other.count))
        return (order == 0 ? bytes.count - other.count : Int(order), order == 0 && bytes.count >= other.count)
    }
}

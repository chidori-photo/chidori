import Foundation
import ChidoriDomain

/// The rules of a smart collection while the user edits them. Values can be missing, and nothing
/// is checked before `rules` makes a `RuleTree` of them.
///
/// It is a value and knows no view, so all of editing can be tested without a window.
struct RuleDraft: Equatable {
    /// How the rules of a group count together. A stored "not" around a group is one of the two
    /// last ones.
    enum GroupKind: CaseIterable, Sendable {
        case all, any, none, notAll
    }

    /// A rule or a group. Its number stays the same while it is edited.
    struct Row: Identifiable, Equatable {
        let id: Int
        var content: Content

        /// The number doesn't matter: a rule that was removed and added again is no change.
        static func == (one: Row, other: Row) -> Bool { one.content == other.content }
    }

    enum Content: Equatable {
        case group(GroupKind, [Row])
        case rule(DraftRule)
    }

    /// Always a group. One that is stored as a single rule gets one around it, which finds the same.
    private(set) var root: Row
    private var lastID = 0

    static func == (one: RuleDraft, other: RuleDraft) -> Bool { one.root == other.root }

    /// For a new smart collection, which begins with one rule.
    init(_ rule: DraftRule = DraftRule(.label(.red))) {
        root = Row(id: 0, content: .group(.all, []))
        root.content = .group(.all, [newRow(.rule(rule))])
    }

    init(_ rules: RuleTree) {
        root = Row(id: 0, content: .group(.all, []))
        let content = content(of: rules.root)
        if case .group = content {
            root.content = content
        } else {
            root.content = .group(.all, [newRow(content)])
        }
    }

    private mutating func newRow(_ content: Content) -> Row {
        lastID += 1
        return Row(id: lastID, content: content)
    }

    private mutating func content(of rule: CollectionRule, isNegated: Bool = false) -> Content {
        // Several rules in the catalog, but one for the user.
        if rule == RatingFilter.unrated.rule {
            return .rule(DraftRule(.rating(.unrated), isNegated: isNegated))
        }
        switch rule {
        case .not(let rule): return content(of: rule, isNegated: !isNegated)
        case .all(let rules):
            return .group(isNegated ? .notAll : .all, rules.map { newRow(content(of: $0)) })
        case .any(let rules):
            return .group(isNegated ? .none : .any, rules.map { newRow(content(of: $0)) })
        default: return .rule(DraftRule(of: rule, isNegated: isNegated))
        }
    }

    // MARK: - What it means

    /// The rules to save.
    ///
    /// - Throws: `RuleProblem` for the first one that can't be saved yet.
    func rules(in context: RuleContext) throws(RuleProblem) -> RuleTree {
        let rule = try Self.rule(of: root, in: context)
        do {
            return try RuleTree(rule)
        } catch {
            throw RuleProblem(rowID: root.id, reason: .tooMany)
        }
    }

    private static func rule(of row: Row, in context: RuleContext) throws(RuleProblem) -> CollectionRule {
        switch row.content {
        case .rule(let rule):
            do {
                return try rule.rule(in: context)
            } catch {
                throw RuleProblem(rowID: row.id, reason: error)
            }
        case .group(let kind, let rows):
            // `map` doesn't pass on which error it can throw.
            var rules: [CollectionRule] = []
            for row in rows { rules.append(try rule(of: row, in: context)) }
            return kind.rule(rules)
        }
    }

    /// Whether what is there is within the limits of `RuleTree`, whatever is missing yet.
    private var isWithinLimits: Bool {
        func shape(_ row: Row) -> CollectionRule {
            switch row.content {
            case .rule(let rule):
                // "No rating" is the only one that takes more than one level.
                let shape = if case .rating(let rating) = rule.value { rating.rule } else { CollectionRule.noKeyword }
                return rule.isNegated ? .not(shape) : shape
            case .group(let kind, let rows): return kind.rule(rows.map(shape))
            }
        }
        return (try? RuleTree(shape(root))) != nil
    }

    // MARK: - Rows

    /// One row as the list shows it.
    struct Line: Identifiable, Equatable {
        let row: Row
        let depth: Int
        /// From 1 on, among the rules of its group.
        let number: Int
        let siblingCount: Int
        /// Nil for the outermost group.
        let parent: (id: Int, kind: GroupKind)?

        var id: Int { row.id }

        static func == (one: Line, other: Line) -> Bool {
            one.row.id == other.row.id && one.row == other.row && one.depth == other.depth
                && one.number == other.number && one.siblingCount == other.siblingCount
                && one.parent?.id == other.parent?.id && one.parent?.kind == other.parent?.kind
        }
    }

    /// From top to bottom, without what is in a closed group.
    func lines(closed: Set<Int> = []) -> [Line] {
        var lines: [Line] = []
        func add(_ row: Row, _ depth: Int, _ number: Int, _ count: Int, _ parent: (Int, GroupKind)?) {
            lines.append(Line(
                row: row, depth: depth, number: number, siblingCount: count,
                parent: parent.map { (id: $0.0, kind: $0.1) }))
            guard case .group(let kind, let rows) = row.content, !closed.contains(row.id) else { return }
            for (index, part) in rows.enumerated() { add(part, depth + 1, index + 1, rows.count, (row.id, kind)) }
        }
        add(root, 0, 1, 1, nil)
        return lines
    }

    /// The keywords, folders and other smart collections that the rules name.
    var targets: Set<RuleTarget> {
        Set(lines().compactMap { line in
            guard case .rule(let rule) = line.row.content else { return nil }
            return switch rule.value {
            case .keyword(let id?, _): .keyword(id)
            case .folder(let id?, _): .folder(id)
            case .collection(let id?): .collection(id)
            default: nil
            }
        })
    }

    var folderIDs: Set<Int64> {
        Set(targets.compactMap { if case .folder(let id) = $0 { id } else { nil } })
    }

    subscript(id: Int) -> Row? { lines().first { $0.id == id }?.row }

    // MARK: - Changing them

    /// Changes one row in its place, and does nothing if it is gone.
    mutating func change(_ id: Int, _ body: (inout Content) -> Void) {
        func visit(_ row: inout Row) -> Bool {
            if row.id == id {
                body(&row.content)
                return true
            }
            guard case .group(let kind, var rows) = row.content else { return false }
            for index in rows.indices where visit(&rows[index]) {
                row.content = .group(kind, rows)
                return true
            }
            return false
        }
        _ = visit(&root)
    }

    mutating func setKind(_ kind: GroupKind, of id: Int) {
        change(id) { content in
            if case .group(_, let rows) = content { content = .group(kind, rows) }
        }
    }

    mutating func setRule(_ rule: DraftRule, of id: Int) {
        change(id) { $0 = .rule(rule) }
    }

    /// Adds a new rule at the end of a group, or a group with a new rule in it.
    ///
    /// - Returns: The number of the new row, or nil if there would be too many rules or levels.
    @discardableResult
    mutating func add(group isGroup: Bool, to groupID: Int) -> Int? {
        var new = self
        let rule = new.newRow(.rule(DraftRule(.label(.red))))
        let row = isGroup ? new.newRow(.group(.any, [rule])) : rule
        new.change(groupID) { content in
            if case .group(let kind, let rows) = content { content = .group(kind, rows + [row]) }
        }
        guard new.isWithinLimits, new[row.id] != nil else { return nil }
        self = new
        return row.id
    }

    func canAdd(group isGroup: Bool, to groupID: Int) -> Bool {
        var copy = self
        return copy.add(group: isGroup, to: groupID) != nil
    }

    /// The last rule of all stays, because a collection needs one.
    func canRemove(_ id: Int) -> Bool {
        id != root.id && Self.removing(id, from: root) != nil
    }

    /// Removes a row, and also the groups that have no rule without it.
    ///
    /// - Returns: The row that comes in its place: the next one, or else the one before.
    @discardableResult
    mutating func remove(_ id: Int) -> Int? {
        guard canRemove(id), let left = Self.removing(id, from: root) else { return nil }
        let before = lines().map(\.id)
        root = left
        let now = Set(lines().map(\.id))
        guard let index = before.firstIndex(of: id) else { return nil }
        return before[index...].first(where: now.contains) ?? before[..<index].last(where: now.contains)
    }

    // MARK: - Moving them

    /// Among the rules of a group, before the one that has this index now. The number of its rules
    /// stands for its end.
    struct Place: Equatable {
        let groupID: Int
        let index: Int
    }

    /// The moves with the keys.
    enum MoveStep: CaseIterable {
        case up, down, outOfGroup, intoGroupAbove
    }

    enum Move: Equatable {
        case moved(RuleDraft)
        /// There would be too many levels of groups.
        case tooDeep
        /// It is there already, or the group would be inside itself.
        case nowhere
    }

    /// Where a step takes a row, or nil if there is no such place.
    func place(_ step: MoveStep, from id: Int) -> Place? {
        let lines = lines()
        guard let line = lines.first(where: { $0.id == id }), let parent = line.parent,
              let group = lines.first(where: { $0.id == parent.id }),
              case .group(_, let rows) = group.row.content else { return nil }
        switch step {
        case .up: return line.number > 1 ? Place(groupID: group.id, index: line.number - 2) : nil
        case .down: return line.number < rows.count ? Place(groupID: group.id, index: line.number + 1) : nil
        case .outOfGroup: return group.parent.map { Place(groupID: $0.id, index: group.number) }
        case .intoGroupAbove:
            guard line.number > 1, case .group(_, let inside) = rows[line.number - 2].content else { return nil }
            return Place(groupID: rows[line.number - 2].id, index: inside.count)
        }
    }

    /// The rules with a row at another place. It keeps its number and everything in it. Groups that
    /// have no rule without it go, as when it is removed.
    func moving(_ id: Int, to place: Place) -> Move {
        let lines = lines()
        guard let line = lines.first(where: { $0.id == id }), let parent = line.parent,
              let group = lines.first(where: { $0.id == place.groupID })?.row,
              case .group(_, let rows) = group.content, (0...rows.count).contains(place.index),
              parent.id != place.groupID || ![line.number - 1, line.number].contains(place.index),
              !ids(in: id).contains(place.groupID) else { return .nowhere }

        func moved(_ row: Row) -> Row? {
            guard case .group(let kind, let rows) = row.content else { return row }
            var new = rows.flatMap { $0.id == id ? [nil] : [moved($0)] }
            if row.id == place.groupID { new.insert(line.row, at: place.index) }
            let left = new.compactMap(\.self)
            return left.isEmpty ? nil : Row(id: row.id, content: .group(kind, left))
        }
        var new = self
        new.root = moved(root) ?? root
        return new.isWithinLimits ? .moved(new) : .tooDeep
    }

    func canMove(_ id: Int, to place: Place) -> Bool {
        if case .moved = moving(id, to: place) { true } else { false }
    }

    /// The numbers of a row and of everything in it.
    func ids(in id: Int) -> Set<Int> {
        var ids: Set<Int> = []
        func add(_ row: Row) {
            ids.insert(row.id)
            if case .group(_, let rows) = row.content { rows.forEach(add) }
        }
        self[id].map(add)
        return ids
    }

    /// Nil if nothing is left of it.
    private static func removing(_ id: Int, from row: Row) -> Row? {
        guard row.id != id else { return nil }
        guard case .group(let kind, let rows) = row.content else { return row }
        let left = rows.compactMap { removing(id, from: $0) }
        return left.isEmpty ? nil : Row(id: row.id, content: .group(kind, left))
    }
}

extension RuleDraft.GroupKind {
    fileprivate func rule(_ rules: [CollectionRule]) -> CollectionRule {
        switch self {
        case .all: .all(rules)
        case .any: .any(rules)
        case .none: .not(.any(rules))
        case .notAll: .not(.all(rules))
        }
    }
}

/// One rule in the editor.
struct DraftRule: Equatable {
    enum Value: Equatable {
        case label(Label?)
        /// "Not rejected" is "is not" and "Rejected", so it isn't here.
        case rating(RatingFilter)
        /// Nil until one is chosen.
        case keyword(Int64?, includesNested: Bool)
        case noKeyword
        case numberOfKeywords(DraftNumbers)
        case captured(DraftDates)
        case kind(MediaKind)
        case path(String)
        /// Nil until one is chosen.
        case folder(Int64?, includesSubfolders: Bool)
        /// Nil until one is chosen.
        case collection(Int64?)
        /// One that the editor shows but can't change. It is saved as it was.
        case fixed(CollectionRule)
    }

    var value: Value
    /// The second menu's "is not", "doesn't have" and so on.
    var isNegated = false

    init(_ value: Value, isNegated: Bool = false) {
        self.value = value
        self.isNegated = isNegated
    }

    /// - Parameter rule: Neither a group nor "not".
    init(of rule: CollectionRule, isNegated: Bool) {
        let value: Value = switch rule {
        case .label(let label): .label(label)
        case .stars(let stars): .rating(.atLeast(stars))
        case .rejected: .rating(.rejected)
        case .keyword(let id, let includesNested): .keyword(id, includesNested: includesNested)
        case .noKeyword: .noKeyword
        case .numberOfKeywords(let condition): .numberOfKeywords(DraftNumbers(condition))
        case .captured(let range): DraftDates(range).map(Value.captured) ?? .fixed(rule)
        case .kind(let kind): .kind(kind)
        case .pathContains(let text): .path(text.text)
        case .folder(let id, let includesSubfolders): .folder(id, includesSubfolders: includesSubfolders)
        case .collection(let id): .collection(id)
        case .all, .any, .not: .fixed(rule)
        }
        self.init(value, isNegated: isNegated)
    }

    fileprivate func rule(in context: RuleContext) throws(RuleProblem.Reason) -> CollectionRule {
        let rule: CollectionRule
        switch value {
        case .label(let label): rule = .label(label)
        case .rating(let rating): rule = rating.rule
        case .keyword(let id, let includesNested):
            guard let id else { throw .noKeywordChosen }
            guard context.hasKeyword(id) else { throw .keywordDeleted }
            rule = .keyword(id, includesNested: includesNested)
        case .noKeyword: rule = .noKeyword
        case .numberOfKeywords(let numbers):
            guard let condition = numbers.condition else { throw .noSuchNumber }
            rule = .numberOfKeywords(condition)
        case .captured(let dates):
            guard let range = dates.range else { throw .daysReversed }
            rule = .captured(range)
        case .kind(let kind): rule = .kind(kind)
        case .path(let typed):
            guard typed.contains(where: { $0 != "/" && !$0.isWhitespace }) else { throw .noPathText }
            guard let text = PathText(typed) else {
                throw typed.utf8.count > PathText.maxLength ? .pathTextTooLong : .pathTextHasHiddenCharacters
            }
            rule = .pathContains(text)
        case .folder(let id, let includesSubfolders):
            guard let id else { throw .noFolderChosen }
            guard context.folder(id) != nil else { throw .folderDeleted }
            rule = .folder(id, includesSubfolders: includesSubfolders)
        case .collection(let id):
            guard let id else { throw .noCollectionChosen }
            guard !context.isCollectionGone(id) else { throw .collectionDeleted }
            guard !context.looping.contains(id) else { throw .makesLoop }
            rule = .collection(id)
        case .fixed(let fixed): rule = fixed
        }
        return isNegated ? .not(rule) : rule
    }
}

/// What the first menu of a rule offers.
enum RuleKind: CaseIterable, Sendable {
    case rating, label, keyword, numberOfKeywords, date, kind, folder, path, collection

    /// Cases of a group follow each other in the list above, or the menu would have its heading twice.
    var group: RuleKindGroup {
        switch self {
        case .rating, .label: .marks
        case .keyword, .numberOfKeywords: .keywords
        case .date, .kind: .file
        case .folder, .path, .collection: .source
        }
    }
}

/// The headings in the menu for `RuleKind`.
enum RuleKindGroup {
    case marks, keywords, file, source
}

extension DraftRule {
    /// Nil for one that can't be changed.
    var kind: RuleKind? {
        switch value {
        case .label: .label
        case .rating: .rating
        case .keyword, .noKeyword: .keyword
        case .numberOfKeywords: .numberOfKeywords
        case .captured: .date
        case .kind: .kind
        case .path: .path
        case .folder: .folder
        case .collection: .collection
        case .fixed: nil
        }
    }

    /// A new rule of this kind, before its value is chosen.
    init(_ kind: RuleKind, today: CaptureDay) {
        let value: Value = switch kind {
        case .label: .label(.red)
        case .rating: .rating(.atLeast(.one))
        case .keyword: .keyword(nil, includesNested: true)
        case .numberOfKeywords: .numberOfKeywords(DraftNumbers(form: .exactly, first: "1", last: "1"))
        case .date: .captured(DraftDates(form: .between, first: today, last: today))
        case .kind: .kind(.photo)
        case .path: .path("")
        case .folder: .folder(nil, includesSubfolders: true)
        case .collection: .collection(nil)
        }
        self.init(value)
    }
}

/// A whole day as capture dates count: in local clock time, whatever the time zone was.
struct CaptureDay: Hashable, Comparable, Sendable {
    static let length: Int64 = 86_400_000

    /// Its first moment, as in `CaptureDateRange`.
    let start: Int64

    /// The day that this moment is in. The very lowest numbers belong to a day whose first moment
    /// is no `Int64` any more. For them it is the first day that has one.
    init(containing moment: Int64) {
        let days = moment.quotientAndRemainder(dividingBy: Self.length)
        // An overflow would end chidori.
        let (first, isTooLow) = (days.quotient * Self.length)
            .subtractingReportingOverflow(days.remainder < 0 ? Self.length : 0)
        start = isTooLow ? days.quotient * Self.length : first
    }

    /// The day that a clock in this time zone shows at a moment since 1970.
    static func today(at milliseconds: Int64, in zone: TimeZone) -> CaptureDay {
        let offset = zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
        return CaptureDay(containing: milliseconds + Int64(offset) * 1_000)
    }

    static func < (one: CaptureDay, other: CaptureDay) -> Bool { one.start < other.start }
}

/// The days of a rule for the capture date.
struct DraftDates: Equatable {
    enum Form: CaseIterable, Sendable {
        case between, from, before
    }

    var form: Form
    /// The only one of "is from" and "is before".
    var first: CaptureDay
    /// The last one that counts, in full.
    var last: CaptureDay

    init(form: Form, first: CaptureDay, last: CaptureDay) {
        self.form = form
        self.first = first
        self.last = last
    }

    /// Nil if the range isn't made of whole days. Showing days would then say something else.
    init?(_ range: CaptureDateRange) {
        func day(_ moment: Int64) -> CaptureDay? {
            let day = CaptureDay(containing: moment)
            return day.start == moment ? day : nil
        }
        switch (range.from, range.before) {
        case (let from?, let before?):
            guard let first = day(from), let end = day(before) else { return nil }
            self.init(form: .between, first: first, last: CaptureDay(containing: end.start - 1))
        case (let from?, nil):
            guard let first = day(from) else { return nil }
            self.init(form: .from, first: first, last: first)
        case (nil, let before?):
            guard let first = day(before) else { return nil }
            self.init(form: .before, first: first, last: first)
        case (nil, nil): return nil
        }
    }

    /// Nil if the last day is before the first one.
    fileprivate var range: CaptureDateRange? {
        switch form {
        case .between: CaptureDateRange(from: first.start, before: last.start + CaptureDay.length)
        case .from: CaptureDateRange(from: first.start, before: nil)
        case .before: CaptureDateRange(from: nil, before: first.start)
        }
    }
}

/// The numbers of a rule about how many keywords a photo has, as they are typed.
struct DraftNumbers: Equatable {
    enum Form: CaseIterable, Sendable {
        case exactly, lessThan, atMost, atLeast, moreThan, between
    }

    var form: Form
    /// The only one, except for "is between".
    var first: String
    var last: String

    init(form: Form, first: String, last: String) {
        self.form = form
        self.first = first
        self.last = last
    }

    init(_ condition: NumberOfKeywords.Condition) {
        let (form, first, last): (Form, NumberOfKeywords, NumberOfKeywords) = switch condition {
        case .exactly(let number): (.exactly, number, number)
        case .lessThan(let number): (.lessThan, number, number)
        case .atMost(let number): (.atMost, number, number)
        case .atLeast(let number): (.atLeast, number, number)
        case .moreThan(let number): (.moreThan, number, number)
        case .between(let numbers): (.between, numbers.lowerBound, numbers.upperBound)
        }
        self.init(form: form, first: String(first.value), last: String(last.value))
    }

    /// The same numbers, compared in another way.
    ///
    /// "Is between" shows the second number again, which may be older than the first one. If it is
    /// smaller by now, it starts as the same: "is 5" becomes "is between 5 and 5", not "5 and 1".
    func compared(_ form: Form) -> DraftNumbers {
        var numbers = self
        numbers.form = form
        if self.form != .between, form == .between, let low = Self.number(first), let high = Self.number(last), high < low {
            numbers.last = first
        }
        return numbers
    }

    /// Also as chidori writes large numbers, such as "9,999". But "2,5" is no number, because
    /// it means two and a half in many countries.
    private static func number(_ typed: String) -> NumberOfKeywords? {
        let text = typed.trimmingCharacters(in: .whitespaces)
        if let value = Int(text) { return NumberOfKeywords(value) }
        guard let separator = Locale.autoupdatingCurrent.groupingSeparator,
              let value = Int(text.replacing(separator, with: "")), value.formatted() == text else { return nil }
        return NumberOfKeywords(value)
    }

    /// Nil if a text is no number that a rule can have.
    fileprivate var condition: NumberOfKeywords.Condition? {
        guard let first = Self.number(first) else { return nil }
        return switch form {
        case .exactly: .exactly(first)
        case .lessThan: .lessThan(first)
        case .atMost: .atMost(first)
        case .atLeast: .atLeast(first)
        case .moreThan: .moreThan(first)
        case .between: Self.number(last).map { .between(first, and: $0) }
        }
    }
}

/// Why the rules can't be saved yet, and at which one the user has to do something.
struct RuleProblem: Error, Equatable {
    enum Reason: Error, Equatable {
        case noKeywordChosen, keywordDeleted, noSuchNumber, daysReversed, noPathText, pathTextTooLong
        case pathTextHasHiddenCharacters, noFolderChosen, folderDeleted
        case noCollectionChosen, collectionDeleted, makesLoop, tooMany
    }

    let rowID: Int
    let reason: Reason
}

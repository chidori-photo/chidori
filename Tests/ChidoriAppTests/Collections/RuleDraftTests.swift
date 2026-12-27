// Scenarios: features/collections/edit-smart-collections.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let day = CaptureDay.length

/// Rome is keyword 1.
private func makeContext() throws -> RuleContext {
    RuleContext(
        keywords: try KeywordTree([Keyword(id: 1, parentID: nil, name: KeywordName("Rome"))]),
        folders: FolderList(), collections: nil)
}

private extension RuleDraft {
    /// The numbers of the rows from top to bottom.
    var ids: [Int] { lines().map(\.id) }

    /// The outermost group, as it would be saved.
    func saved() throws -> CollectionRule { try rules(in: makeContext()).root }

    func problem() throws -> RuleProblem? {
        do {
            _ = try rules(in: makeContext())
            return nil
        } catch let error as RuleProblem {
            return error
        }
    }
}

private func dates(_ from: Int64?, _ before: Int64?) throws -> CollectionRule {
    .captured(try #require(CaptureDateRange(from: from, before: before)))
}

/// The first whole day that an `Int64` can hold.
private let lowestDay = Int64.min / day * day

private let red = CollectionRule.label(.red)
private let noRating = RatingFilter.unrated.rule

// MARK: - What I see is what is saved

@Test func rulesOfEveryKindStayAsTheyAre() throws {
    let rules: [CollectionRule] = [
        red, .label(nil), .rejected, .stars(atLeast: .one), .stars(atLeast: .three), .stars(atLeast: .five), noRating,
        .keyword(1, includesNested: true), .keyword(1, includesNested: false),
        .noKeyword, try dates(0, day), try dates(-3 * day, 400 * day), try dates(day, nil), try dates(nil, -day),
        // To the millisecond.
        try dates(5, 9), try dates(nil, 7),
        // As a damaged catalog could have them.
        try dates(.min, nil), try dates(nil, .min + 1), try dates(.min, .max), try dates(lowestDay, nil),
        try dates(nil, lowestDay),
        .kind(.photo), .kind(.video), .kind(.unsupported), .folder(7, includesSubfolders: true),
        .folder(7, includesSubfolders: false), .pathContains(try #require(PathText("/Winter/"))), .collection(9),
    ]
    let all = CollectionRule.all(rules + rules.map(CollectionRule.not))
    for root in [
        all, .not(all), .any(rules), .not(.any(rules)), .all([.any([red]), .not(.all([red, .not(.any([red]))]))]),
        // These rules in a group of their own aren't "no rating".
        .all([.any([.stars(atLeast: .one), .rejected])]),
    ] {
        #expect(try RuleDraft(RuleTree(root)).saved() == root)
    }
}

/// "No rating" is stored as several rules. The filter in a folder is two: the folder and the rating.
@Test(arguments: FilterText.ratings)
func aFilterByRatingIsOneRule(rating: RatingFilter) throws {
    let filter = try RuleTree(MediaFilter(rating: rating), in: .folder(7, includesSubfolders: false))
    let draft = RuleDraft(filter)
    #expect(try draft.saved() == filter.root)
    let context = try makeContext()
    let texts = draft.lines().map { EditorText.spoken($0, isClosed: false, in: context) }
    try #require(texts.count == 3)
    let name = rating == .notRejected ? "is not Rejected" : "is \(FilterText.rating(rating))"
    #expect(texts[2] == "Rating \(name). Rule 2 of 2 in All of")
}

/// A rule alone gets a group, and "not" twice says nothing.
@Test(arguments: [
    (red, .all([red])), (.not(red), .all([.not(red)])), (.not(.not(red)), .all([red])),
    (.not(.not(.any([red]))), .any([red])),
] as [(CollectionRule, CollectionRule)])
func whatIsShownInAnotherFormFindsTheSame(stored: CollectionRule, saved: CollectionRule) throws {
    #expect(try RuleDraft(RuleTree(stored)).saved() == saved)
}

@Test func aNewSmartCollectionBeginsWithARule() throws {
    #expect(try RuleDraft().saved() == .all([red]))
}

// MARK: - Groups

@Test func rulesAndGroupsAreAddedAtTheEnd() throws {
    var draft = RuleDraft(try RuleTree(.all([.any([red]), .noKeyword])))
    #expect(draft.lines().map(\.depth) == [0, 1, 2, 1])
    let group = draft.ids[1]
    let added1 = draft.add(group: false, to: group)
    let rule = try #require(added1)
    draft.setRule(DraftRule(.kind(.video), isNegated: true), of: rule)
    #expect(try draft.saved() == .all([.any([red, .not(.kind(.video))]), .noKeyword]))
    let added2 = draft.add(group: true, to: draft.ids[0])
    let new = try #require(added2)
    draft.setKind(.none, of: new)
    #expect(try draft.saved() == .all([.any([red, .not(.kind(.video))]), .noKeyword, .not(.any([red]))]))
    let line = try #require(draft.lines().first { $0.id == rule })
    #expect(line.number == 2 && line.siblingCount == 2 && line.parent?.id == group && line.parent?.kind == .any)
    #expect(draft.lines(closed: [group]).map(\.id) == draft.ids.filter { $0 != rule && $0 != draft.ids[2] })
}

@Test func aGroupGoesWithItsLastRule() throws {
    var draft = RuleDraft(try RuleTree(.all([red, .any([.all([.noKeyword])]), .kind(.photo)])))
    let ids = draft.ids
    try #require(ids.count == 6)
    let next = draft.remove(ids[4])
    #expect(next == ids[5], "the next one comes in its place")
    #expect(try draft.saved() == .all([red, .kind(.photo)]))
    let last = draft.remove(ids[5])
    #expect(last == ids[1])
    #expect(!draft.canRemove(ids[1]) && !draft.canRemove(ids[0]))
    let refused = [draft.remove(ids[1]), draft.remove(ids[0])]
    #expect(refused == [nil, nil])
    #expect(try draft.saved() == .all([red]))
}

/// The last rule inside a group is the last one of all here.
@Test func theLastRuleStaysAlsoInAGroup() throws {
    let draft = RuleDraft(try RuleTree(.all([.any([red])])))
    #expect(draft.ids.allSatisfy { !draft.canRemove($0) })
}

@Test func thereAreNeitherTooManyRulesNorLevels() throws {
    var rule = red
    for _ in 0..<8 { rule = .all([rule]) }
    var deep = RuleDraft(try RuleTree(rule))
    let inner = deep.ids[7]
    // The new group and its rule are on the levels 9 and 10.
    let added3 = deep.add(group: true, to: inner)
    let group = try #require(added3)
    #expect(!deep.canAdd(group: true, to: group) && deep.canAdd(group: false, to: group))
    // "Not" is a level too.
    deep.setKind(.none, of: group)
    #expect(try deep.problem()?.reason == .tooMany)

    var long = RuleDraft(try RuleTree(.all(Array(repeating: red, count: 198))))
    #expect(!long.canAdd(group: true, to: 0))
    let (last, tooMany) = (long.add(group: false, to: 0), long.add(group: false, to: 0))
    #expect(last != nil && tooMany == nil)
    #expect(try long.problem() == nil)

    // "Is not" counts as well.
    var negated = RuleDraft(try RuleTree(.all(Array(repeating: .not(red), count: 99))))
    let added = [negated.add(group: false, to: 0), negated.add(group: false, to: 0)]
    #expect(added[0] != nil && added[1] == nil)

    // "No rating" is four rules on three levels in the catalog.
    var unrated = RuleDraft(try RuleTree(.all(Array(repeating: noRating, count: 49))))
    let more = [false, false, false, false].map { unrated.add(group: $0, to: 0) }
    #expect(more.map { $0 != nil } == [true, true, true, false])
}

// MARK: - What is missing

@Test func theFirstProblemIsNamed() throws {
    var draft = RuleDraft(try RuleTree(.all([red, .any([red, red])])))
    let ids = draft.ids
    for (value, reason) in [
        (.keyword(nil, includesNested: true), .noKeywordChosen), (.keyword(2, includesNested: false), .keywordDeleted),
        (.path(""), .noPathText), (.path(" / "), .noPathText), (.path("a\u{200B}b"), .pathTextHasHiddenCharacters),
        (.path(String(repeating: "a", count: 401)), .pathTextTooLong),
        (.captured(DraftDates(form: .between, first: CaptureDay(containing: day), last: CaptureDay(containing: 0))), .daysReversed),
    ] as [(DraftRule.Value, RuleProblem.Reason)] {
        draft.setRule(DraftRule(value), of: ids[4])
        #expect(try draft.problem() == RuleProblem(rowID: ids[4], reason: reason))
    }
    draft.setRule(DraftRule(.keyword(nil, includesNested: true)), of: ids[1])
    #expect(try draft.problem()?.rowID == ids[1])
}

@Test func onlyADifferenceIsAChange() throws {
    let before = RuleDraft(try RuleTree(.all([red, .noKeyword])))
    var draft = before
    let removed = draft.ids[2]
    draft.remove(removed)
    #expect(draft != before)
    let added4 = draft.add(group: false, to: 0)
    let new = try #require(added4)
    draft.setRule(DraftRule(.noKeyword), of: new)
    #expect(draft == before)
}

// MARK: - Whole days

@Test func theLastDayCountsInFull() throws {
    // 1/1/2024 and 12/31/2024.
    let (first, last) = (CaptureDay(containing: 1_704_067_200_000 + 5), CaptureDay(containing: 1_735_689_600_000 - 1))
    var draft = RuleDraft()
    let id = draft.ids[1]
    func range(_ form: DraftDates.Form) throws -> CollectionRule {
        draft.setRule(DraftRule(.captured(DraftDates(form: form, first: first, last: last))), of: id)
        return try draft.saved()
    }
    #expect(try range(.between) == .all([dates(1_704_067_200_000, 1_735_689_600_000)]))
    #expect(try range(.from) == .all([dates(1_704_067_200_000, nil)]))
    #expect(try range(.before) == .all([dates(nil, 1_704_067_200_000)]))
    #expect(CaptureDay(containing: -1).start == -day)
    #expect(CaptureDay(first.date) == first)
}

@Test func noMomentIsTooLowForADay() throws {
    #expect(CaptureDay(containing: lowestDay).start == lowestDay)
    #expect(CaptureDay(containing: lowestDay + day - 1).start == lowestDay)
    for moment in [Int64.min, lowestDay - 1] {
        #expect(CaptureDay(containing: moment).start == lowestDay)
        #expect(DraftDates(try #require(CaptureDateRange(from: moment, before: nil))) == nil, "it is shown as text")
    }
    #expect(DraftDates(try #require(CaptureDateRange(from: nil, before: lowestDay)))?.first.start == lowestDay)
}

/// In the evening in New York, Greenwich already has the next day, and in the morning in Tokyo it
/// still has the one before.
@Test func todayIsTheDayOnMyClock() throws {
    let newYear: Int64 = 1_704_067_200_000
    let (west, east) = (try #require(TimeZone(secondsFromGMT: -5 * 3_600)), try #require(TimeZone(secondsFromGMT: 9 * 3_600)))
    #expect(CaptureDay.today(at: newYear + 3 * 3_600_000, in: west).start == newYear - day)
    #expect(CaptureDay.today(at: newYear + 5 * 3_600_000, in: west).start == newYear)
    #expect(CaptureDay.today(at: newYear - 3 * 3_600_000, in: east).start == newYear)
    #expect(CaptureDay.today(at: newYear - 10 * 3_600_000, in: east).start == newYear - day)
}

// MARK: - In words

@Test(arguments: [
    (DraftRule(.label(nil)), "Label is No label"),
    (DraftRule(.label(.red), isNegated: true), "Label is not Red"),
    (DraftRule(.keyword(1, includesNested: true)), "Keyword has Rome, with nested ones"),
    (DraftRule(.keyword(1, includesNested: false), isNegated: true), "Keyword doesn't have Rome"),
    (DraftRule(.keyword(5, includesNested: true)), "Keyword has Deleted keyword"),
    (DraftRule(.keyword(nil, includesNested: true)), "Keyword has no keyword chosen"),
    (DraftRule(.noKeyword), "Keywords has none"), (DraftRule(.noKeyword, isNegated: true), "Keywords has any"),
    (DraftRule(.kind(.unsupported)), "Kind is Other file"),
    (DraftRule(.path("/Winter/"), isNegated: true), "Path doesn't contain /Winter/"),
    (DraftRule(.rating(.atLeast(.one))), "Rating is 1 star or more"),
    (DraftRule(.rating(.atLeast(.five)), isNegated: true), "Rating is not 5 stars"),
    (DraftRule(.rating(.unrated)), "Rating is No rating"),
    (DraftRule(.rating(.rejected), isNegated: true), "Rating is not Rejected"),
    (DraftRule(.fixed(.folder(3, includesSubfolders: true))), "Is in a deleted folder or its subfolders"),
])
func voiceOverReadsARule(rule: DraftRule, text: String) throws {
    var draft = RuleDraft(try RuleTree(.any([red, red, red])))
    let id = draft.ids[2]
    draft.setRule(rule, of: id)
    let line = try #require(draft.lines().first { $0.id == id })
    #expect(EditorText.spoken(line, isClosed: false, in: try makeContext()) == "\(text). Rule 2 of 3 in Any of")
}

/// Such as 1/1/2024, 6:30:05 PM. Capture dates have no time zone.
private func moment(_ milliseconds: Int64) -> String {
    var style = Date.FormatStyle(date: .numeric, time: .standard)
    style.timeZone = .gmt
    return Date(timeIntervalSince1970: Double(milliseconds) / 1_000).formatted(style)
}

@Test func aTimeThatIsNoWholeDayIsShown() throws {
    func text(_ from: Int64?, _ before: Int64?, isNegated: Bool = false) throws -> String {
        let rule = DraftRule(of: try dates(from, before), isNegated: isNegated)
        try #require(rule.kind == nil)
        return EditorText.value(of: rule, in: try makeContext())
    }
    let (first, last) = (1_704_067_200_000 + Int64(5_000), 1_704_067_200_000 + day + 65_000)
    #expect(try text(first, last) == "Date is from \(moment(first)) until \(moment(last))")
    #expect(try text(first, last, isNegated: true) == "Date is not from \(moment(first)) until \(moment(last))")
    #expect(try text(first, nil) == "Date is from \(moment(first))")
    #expect(try text(nil, last) == "Date is before \(moment(last))")
    // To the millisecond, but only if there are any.
    #expect(try text(first + 7, nil) != text(first + 8, nil))
    #expect(try text(.min, nil).count > 20)
}

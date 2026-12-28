// Scenarios: features/collections/edit-smart-collections.feature
import Foundation
import Testing
import ChidoriDomain
import ChidoriServices
@testable import ChidoriApp

private let day = CaptureDay.length

/// Rome is keyword 1, and 2024/Winter and the missing Old are the folders 7 and 6. Italy in Trips is
/// edited: Europe uses it, World uses Europe, and France uses Printed. The name of 13 can't be read.
private func makeContext(isNew: Bool = false, readsCollections: Bool = true) throws -> RuleContext {
    let names: [(Int64, String)] = [(5, "Italy"), (9, "Printed"), (10, "France"), (11, "Europe"), (12, "World")]
    let tree = try CollectionTree(
        folders: [CollectionFolder(id: 1, parentID: nil, name: CollectionName("Trips"))],
        collections: names.map {
            CollectionReference(id: $0.0, folderID: $0.0 == 5 ? 1 : nil, name: try CollectionName($0.1))
        } + [CollectionReference(id: 13, name: nil)])
    return RuleContext(
        keywords: try KeywordTree([Keyword(id: 1, parentID: nil, name: KeywordName("Rome"))]),
        folders: [
            try Folder(id: 7, volumeID: 1, parentID: 2, path: RelativePath("2024/Winter"), indexState: .notIndexed),
            try Folder(
                id: 6, volumeID: 1, parentID: 2, path: RelativePath("2024/Old"), indexState: .notIndexed, isMissing: true),
        ],
        collections: readsCollections ? tree : nil,
        uses: CollectionUses([10: [9], 11: [5], 12: [11]]), editedID: isNew ? nil : 5)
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

private func number(_ value: Int) throws -> NumberOfKeywords { try #require(NumberOfKeywords(value)) }

private func numbers(_ form: DraftNumbers.Form, _ first: String, _ last: String = "") -> DraftRule.Value {
    .numberOfKeywords(DraftNumbers(form: form, first: first, last: last))
}

private let red = CollectionRule.label(.red)
private let noRating = RatingFilter.unrated.rule

// MARK: - What I see is what is saved

@Test func rulesOfEveryKindStayAsTheyAre() throws {
    let rules: [CollectionRule] = [
        red, .label(nil), .rejected, .stars(atLeast: .one), .stars(atLeast: .three), .stars(atLeast: .five), noRating,
        .keyword(1, includesNested: true), .keyword(1, includesNested: false),
        .noKeyword, .numberOfKeywords(.exactly(try number(0))), .numberOfKeywords(.lessThan(try number(3))),
        .numberOfKeywords(.atMost(try number(3))), .numberOfKeywords(.atLeast(try number(3))),
        .numberOfKeywords(.moreThan(try number(9_999))), .numberOfKeywords(.between(try number(2), and: try number(5))),
        try dates(0, day), try dates(-3 * day, 400 * day), try dates(day, nil), try dates(nil, -day),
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
    let texts = draft.lines().map { EditorText.spoken($0, isClosed: false, in: context, labels: .colors) }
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
        (.folder(nil, includesSubfolders: true), .noFolderChosen), (.folder(8, includesSubfolders: true), .folderDeleted),
        (.collection(nil), .noCollectionChosen), (.collection(99), .collectionDeleted),
        (.collection(5), .makesLoop), (.collection(12), .makesLoop), (.path(""), .noPathText), (.path(" / "), .noPathText), (.path("a\u{200B}b"), .pathTextHasHiddenCharacters),
        (.path(String(repeating: "a", count: 401)), .pathTextTooLong),
        (.captured(DraftDates(form: .between, first: CaptureDay(containing: day), last: CaptureDay(containing: 0))), .daysReversed),
        (numbers(.exactly, ""), .noSuchNumber), (numbers(.exactly, "-1"), .noSuchNumber),
        (numbers(.atLeast, "2.5"), .noSuchNumber), (numbers(.lessThan, "many"), .noSuchNumber),
        (numbers(.atMost, "10000"), .noSuchNumber), (numbers(.atMost, "10,000"), .noSuchNumber),
        (numbers(.atMost, "2,5"), .noSuchNumber), (numbers(.atMost, "99,99"), .noSuchNumber),
        (numbers(.between, "1", "x"), .noSuchNumber),
        (numbers(.between, "", "1"), .noSuchNumber),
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

/// "Between 5 and 2" means the same as "between 2 and 5", and spaces come along when pasting.
@Test func theNumbersOfKeywordsAreReadAsTheyAreMeant() throws {
    var draft = RuleDraft()
    draft.setRule(DraftRule(numbers(.between, " 5", "2 ")), of: draft.ids[1])
    #expect(try draft.saved() == .all([.numberOfKeywords(.between(number(2)...number(5)))]))
    // Only "is between" has a second one.
    draft.setRule(DraftRule(numbers(.atMost, "5", "many")), of: draft.ids[1])
    #expect(try draft.saved() == .all([.numberOfKeywords(.atMost(number(5)))]))
    // As chidori itself writes it.
    draft.setRule(DraftRule(numbers(.atMost, "9,999")), of: draft.ids[1])
    #expect(try draft.saved() == .all([.numberOfKeywords(.atMost(number(9999)))]))
}

/// The second number can be left from earlier.
@Test func isBetweenDoesNotStartBackwards() {
    let numbers = DraftNumbers(form: .exactly, first: "5", last: "1")
    #expect(numbers.compared(.between) == DraftNumbers(form: .between, first: "5", last: "5"))
    let range = DraftNumbers(form: .between, first: "2", last: "7")
    #expect(range.compared(.atLeast).compared(.between) == range, "a number that still fits stays")
    let typed = DraftNumbers(form: .between, first: "7", last: "3")
    #expect(typed.compared(.between) == typed, "nothing changes while typing")
}

/// Of "is not", the menu has only the one for "is". Another one can only come from a change of the
/// catalog by hand, and then the menu has that too, so that nobody reads the opposite.
@Test func theMenuHasEachWayToCompareTheNumberOfKeywords() throws {
    let names = ["is", "is not", "is less than", "is at most", "is at least", "is more than", "is between"]
    #expect(EditorText.relations(of: DraftRule(numbers(.atLeast, "3"))).map(\.name) == names)
    #expect(EditorText.relations(of: DraftRule(numbers(.exactly, "3"), isNegated: true)).map(\.name) == names)
    for (form, name) in [
        (.lessThan, "is not less than"), (.atMost, "is not at most"), (.atLeast, "is not at least"),
        (.moreThan, "is not more than"), (.between, "is not between"),
    ] as [(DraftNumbers.Form, String)] {
        let rule = DraftRule(numbers(form, "3", "4"), isNegated: true)
        #expect(EditorText.relations(of: rule).map(\.name) == names + [name])
        #expect(EditorText.relation(of: rule) == name)
    }
}

// MARK: - Other smart collections and folders

@Test(arguments: [(false, [9, 10]), (true, [5, 9, 10, 11, 12])] as [(Bool, [Int64])])
func onlyWhatMakesNoLoopIsOffered(isNew: Bool, offered: [Int64]) throws {
    let context = try makeContext(isNew: isNew)
    let ids: [Int64] = [5, 9, 10, 11, 12, 13]
    func node(_ id: Int64) -> OutlineNodeSnapshot<CollectionRowID> {
        OutlineNodeSnapshot(id: .collection(id), title: "\(id)", detail: nil, children: [])
    }
    let choices = offered.map { CollectionChoice.collection($0, "\($0)") }
    #expect(CollectionChoice.choices(in: ids.map(node), context: context) == choices)
    // As submenus. One without anything to choose is left out.
    let folders = [
        OutlineNodeSnapshot<CollectionRowID>(id: .folder(1), title: "Trips", detail: nil, children: ids.map(node)),
        OutlineNodeSnapshot(id: .folder(2), title: "Empty", detail: nil, children: [node(13)]),
    ]
    #expect(CollectionChoice.choices(in: folders, context: context) == [.folder("Trips", choices)])
}

@Test func theWayOfALoopIsNamed() throws {
    let tree = try #require(makeContext().collections)
    let collections = ([5, 11, 12] as [Int64]).compactMap { id in tree.collections.first { $0.id == id } }
    #expect(EditorText.loop(collections, in: tree)
        == "“Trips/Italy” would use itself: it uses “Europe”, which uses “World”, which uses “Trips/Italy”.")
    #expect(EditorText.loop([collections[0]], in: tree) == "“Trips/Italy” would use itself.")
}

@Test(arguments: [
    (.folder(8, includesSubfolders: true), true), (.folder(6, includesSubfolders: true), true),
    (.folder(7, includesSubfolders: true), false), (.folder(nil, includesSubfolders: true), false),
    (.collection(99), true), (.collection(5), true), (.collection(11), true),
    (.collection(9), false), (.collection(13), false), (.collection(nil), false),
    (.keyword(2, includesNested: true), true), (.keyword(1, includesNested: true), false),
] as [(DraftRule.Value, Bool)])
func whatIsGoneMissingOrALoopIsMarked(value: DraftRule.Value, isMarked: Bool) throws {
    #expect(try makeContext().marks(DraftRule(value)) == isMarked)
}

/// Nobody knows then what was deleted. The catalog looks when the rules are saved.
@Test func rulesStayGoodIfTheSmartCollectionsCannotBeRead() throws {
    var draft = RuleDraft()
    draft.setRule(DraftRule(.collection(9)), of: draft.ids[1])
    #expect(try draft.rules(in: makeContext(readsCollections: false)).root == .all([.collection(9)]))
}

@Test func aMissingFolderCanBeSavedAndHasAHint() throws {
    var draft = RuleDraft()
    let rule = DraftRule(.folder(6, includesSubfolders: false))
    draft.setRule(rule, of: draft.ids[1])
    #expect(try draft.saved() == .all([.folder(6, includesSubfolders: false)]))
    let context = try makeContext()
    #expect(EditorText.hint(rule, in: context)
        == "This folder is missing. If it was renamed or moved, choose it again.")
    #expect(EditorText.hint(DraftRule(.folder(7, includesSubfolders: false)), in: context) == nil)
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
    (DraftRule(.label(nil)), "Color Label is No label"),
    (DraftRule(.label(.red), isNegated: true), "Color Label is not Red"),
    (DraftRule(.keyword(1, includesNested: true)), "Keyword has Rome, with nested ones"),
    (DraftRule(.keyword(1, includesNested: false), isNegated: true), "Keyword doesn't have Rome"),
    (DraftRule(.keyword(5, includesNested: true)), "Keyword has Deleted keyword"),
    (DraftRule(.keyword(nil, includesNested: true)), "Keyword has no keyword chosen"),
    (DraftRule(.noKeyword), "Keyword has none"), (DraftRule(.noKeyword, isNegated: true), "Keyword has any"),
    (DraftRule(numbers(.exactly, "0")), "Number of Keywords is 0"),
    (DraftRule(numbers(.exactly, "2"), isNegated: true), "Number of Keywords is not 2"),
    (DraftRule(numbers(.lessThan, "3")), "Number of Keywords is less than 3"),
    (DraftRule(numbers(.atMost, "3", "4")), "Number of Keywords is at most 3"),
    (DraftRule(numbers(.atLeast, "3")), "Number of Keywords is at least 3"),
    (DraftRule(numbers(.moreThan, "3")), "Number of Keywords is more than 3"),
    (DraftRule(numbers(.between, "2", "5")), "Number of Keywords is between 2 and 5"),
    (DraftRule(numbers(.between, "2")), "Number of Keywords is between 2 and no number"),
    (DraftRule(.kind(.unsupported)), "Kind is Other file"),
    (DraftRule(.path("/Winter/"), isNegated: true), "Path doesn't contain /Winter/"),
    (DraftRule(.rating(.atLeast(.one))), "Rating is 1 star or more"),
    (DraftRule(.rating(.atLeast(.five)), isNegated: true), "Rating is not 5 stars"),
    (DraftRule(.rating(.unrated)), "Rating is No rating"),
    (DraftRule(.rating(.rejected), isNegated: true), "Rating is not Rejected"),
    (DraftRule(.folder(7, includesSubfolders: true)), "Folder is in 2024/Winter and its subfolders"),
    (DraftRule(.folder(7, includesSubfolders: false), isNegated: true), "Folder is not in 2024/Winter"),
    (DraftRule(.folder(6, includesSubfolders: true)), "Folder is in 2024/Old and its subfolders, missing"),
    (DraftRule(.folder(3, includesSubfolders: true)), "Folder is in Deleted folder"),
    (DraftRule(.collection(5)), "Collection is in Trips/Italy"),
    (DraftRule(.collection(9), isNegated: true), "Collection is not in Printed"),
    (DraftRule(.collection(13)), "Collection is in Unreadable name"),
    (DraftRule(.collection(99)), "Collection is in Deleted smart collection"),
    (DraftRule(.collection(nil)), "Collection is in no smart collection chosen"),
])
func voiceOverReadsARule(rule: DraftRule, text: String) throws {
    var draft = RuleDraft(try RuleTree(.any([red, red, red])))
    let id = draft.ids[2]
    draft.setRule(rule, of: id)
    let line = try #require(draft.lines().first { $0.id == id })
    #expect(EditorText.spoken(line, isClosed: false, in: try makeContext(), labels: .colors) == "\(text). Rule 2 of 3 in Any of")
}

@Test func eachHeadingOfTheKindsOfRulesIsThereOnce() {
    var headings: [String] = []
    for name in RuleKind.allCases.map({ EditorText.name($0.group) }) where headings.last != name { headings.append(name) }
    #expect(headings == ["Rating and Label", "Keywords", "File", "Source"])
}

@Test func aRuleForAKeywordAlsoAsksForAnyOrNone() {
    let rome = DraftRule(.keyword(1, includesNested: false), isNegated: true)
    #expect(EditorText.relation(of: rome) == "doesn't have")
    let relations = EditorText.relations(of: rome)
    #expect(relations.map(\.name) == ["has", "doesn't have", "has any", "has none"])
    #expect(relations.first?.rule == DraftRule(.keyword(1, includesNested: false)), "the keyword stays")
    let none = DraftRule(.noKeyword)
    #expect(relations.last?.rule == none && EditorText.relation(of: none) == "has none")
    #expect(EditorText.relations(of: none).first?.rule == DraftRule(.keyword(nil, includesNested: true)))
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
        return EditorText.value(of: rule, in: try makeContext(), labels: .colors)
    }
    let (first, last) = (1_704_067_200_000 + Int64(5_000), 1_704_067_200_000 + day + 65_000)
    #expect(try text(first, last) == "Capture Date is from \(moment(first)) until \(moment(last))")
    #expect(try text(first, last, isNegated: true) == "Capture Date is not from \(moment(first)) until \(moment(last))")
    #expect(try text(first, nil) == "Capture Date is from \(moment(first))")
    #expect(try text(nil, last) == "Capture Date is before \(moment(last))")
    // To the millisecond, but only if there are any.
    #expect(try text(first + 7, nil) != text(first + 8, nil))
    #expect(try text(.min, nil).count > 20)
}

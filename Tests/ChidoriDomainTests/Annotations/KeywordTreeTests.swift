// Covers features/labeling/keywords.feature.
import Testing
import ChidoriDomain

private func keyword(_ id: Int64, _ name: String, in parent: Int64? = nil) throws -> Keyword {
    Keyword(id: id, parentID: parent, name: try KeywordName(name))
}

/// Italy > Rome > Forum, Italy > Food, France > Food, Café, Decaf
private func makeTree() throws -> KeywordTree {
    // A keyword that was moved later can have a lower ID than its parent.
    try KeywordTree([
        keyword(1, "Rome", in: 2), keyword(2, "Italy"), keyword(3, "Forum", in: 1),
        keyword(4, "Food", in: 2), keyword(5, "France"), keyword(6, "Food", in: 5),
        keyword(7, "Café"), keyword(8, "Decaf"),
    ])
}

private func path(_ typed: String) throws -> KeywordPath {
    try #require(try KeywordPath.list(in: typed).first)
}

private func matches(_ typed: String) throws -> [KeywordMatch] {
    try makeTree().matches(KeywordPath.list(in: typed))
}

@Test func theTreeKnowsWhereAKeywordBelongs() throws {
    let tree = try makeTree()
    #expect(tree.path(of: 3).map(\.name.text) == ["Italy", "Rome", "Forum"])
    #expect(tree.path(of: 99).isEmpty)
    #expect(tree.keyword(id: 6)?.parentID == 5)
    #expect(tree.keywords.count == 8)
}

@Test(arguments: [
    ("rome", 1), ("FORUM", 3), ("Italy > Rome", 1), ("italy > rome > forum", 3), ("Rome > Forum", 3),
    ("France > Food", 6),
] as [(String, Int64)])
func aNameThatExistsInOnePlaceMeansThatKeyword(typed: String, id: Int64) throws {
    #expect(try matches(typed) == [.one(.existing(id))])
}

@Test func aNameInSeveralPlacesHasToBePicked() throws {
    let choices = [KeywordChoice.existing(4), .existing(6)]
    #expect(try matches("food") == [.several(choices, rest: [])])
    #expect(try matches("food > Pizza") == [.several(choices, rest: [KeywordName("Pizza")])])
    #expect(try choices.map { $0.followed(by: try path("Pizza > Salami").names) }
        == [.new(path("Pizza > Salami"), inside: 4), .new(path("Pizza > Salami"), inside: 6)])
    #expect(choices[0].followed(by: []) == choices[0])
}

@Test func onlyTheMissingPartOfAPathIsNew() throws {
    #expect(try matches("Spain > Madrid") == [.one(.new(path("Spain > Madrid"), inside: nil))])
    #expect(try matches("Rome > Market > Fish") == [.one(.new(path("Market > Fish"), inside: 1))])
    // An accent makes another name.
    #expect(try matches("Cafe") == [.one(.new(path("Cafe"), inside: nil))])
}

@Test func everyPartOfTheTextHasItsOwnMatch() throws {
    let food = [KeywordChoice.existing(4), .existing(6)]
    #expect(try matches("Family, food > Pizza, rome, Food") == [
        .one(.new(path("Family"), inside: nil)),
        .several(food, rest: [KeywordName("Pizza")]),
        .one(.existing(1)),
        .several(food, rest: []),
    ])
    #expect(try matches(" , ").isEmpty)
}

@Test func whatAnEarlierPartCreatesExistsForTheLaterOnes() throws {
    let empty = try KeywordTree([])
    let rome = KeywordChoice.new(try path("Italy > Rome"), inside: nil)
    #expect(try empty.matches(KeywordPath.list(in: "Italy > Rome, ROME, Rome > Forum, forum, italy")) == [
        .one(rome), .one(rome),
        .one(.new(path("Italy > Rome > Forum"), inside: nil)), .one(.new(path("Italy > Rome > Forum"), inside: nil)),
        .one(.new(path("Italy"), inside: nil)),
    ])
    // In order: the first one was meant for the top.
    #expect(try empty.matches(KeywordPath.list(in: "Rome, Italy > Rome, Rome")) == [
        .one(.new(path("Rome"), inside: nil)), .one(rome),
        .several([.new(path("Rome"), inside: nil), rome], rest: []),
    ])
    // Inside a keyword that exists, and next to one with the same name.
    #expect(try matches("Italy > Pisa, Pisa > Tower") == [
        .one(.new(path("Pisa"), inside: 2)), .one(.new(path("Pisa > Tower"), inside: 2)),
    ])
    #expect(try matches("France > Rome, Rome > Pantheon") == [
        .elsewhere([1], [.move(KeywordMove(1, into: .existing(5))), .create(.new(path("Rome"), inside: 5))]),
        .waiting,
    ])
}

/// Nobody knows yet which of the two gets it. Once that is picked, there is nothing left to ask.
@Test func aNameThatAnAmbiguousPartCreatesWaitsForThatPart() throws {
    #expect(try matches("Food > Pizza, Pizza") == [
        .several([.existing(4), .existing(6)], rest: [KeywordName("Pizza")]), .waiting,
    ])
    let picked = try makeTree().read(
        KeywordPath.list(in: "Food > Pizza, Pizza"), answers: [.init(part: 0, name: 0): .use(.existing(6))])
    #expect(try picked.choices == Array(repeating: .new(path("Pizza"), inside: 6), count: 2))
}

@Test(arguments: [
    ("cafe", ["Café"]), ("CAF", ["Café", "Decaf"]), ("fo", ["Food", "Food", "Forum"]), (" ", []), ("x", []),
])
func suggestionsIgnoreCaseAndAccents(typed: String, expected: [String]) throws {
    #expect(try makeTree().suggestions(for: typed).map(\.name.text) == expected)
}

/// While I type a list or a path, only the name at its end is unfinished.
@Test(arguments: [
    ("Family, fo", [4, 6, 3]), ("Family; Italy > fo", [4]), ("italy>", [4, 1]), ("Italy > Rome > ", [3]),
    ("Italy > foru", []), ("Rome > foru", [3]), ("Spain > fo", []), ("> fo", []), ("fo, ", []), (">", []),
] as [(String, [Int64])])
func suggestionsAreForTheNameBeingTyped(typed: String, expected: [Int64]) throws {
    #expect(try makeTree().suggestions(for: typed).map(\.id) == expected)
}

@Test func invisibleCharactersDontHideAKeyword() throws {
    let tree = try KeywordTree([keyword(1, "Rome"), keyword(2, "❤\u{FE0F}"), keyword(3, "می\u{200C}خواهم")])
    #expect(try tree.matches([path("Ro\u{200B}me"), path("❤")]) == [.one(.existing(1)), .one(.existing(2))])
    #expect(tree.suggestions(for: "o\u{200B}m\0").map(\.id) == [1])
    #expect(tree.suggestions(for: "❤").map(\.id) == [2])
    #expect(tree.suggestions(for: "میخ").map(\.id) == [3])
    #expect(tree.suggestions(for: "\u{200D}").isEmpty)
    #expect(throws: CatalogError.invalidKeywordTree) {
        try KeywordTree([keyword(1, "❤"), keyword(2, "❤\u{FE0F}")])
    }
}

@Test func namesAreUniqueOnlyUnderTheSameParent() throws {
    #expect(throws: CatalogError.invalidKeywordTree) {
        try KeywordTree([keyword(1, "Rome"), keyword(2, "ROME")])
    }
    #expect(throws: CatalogError.invalidKeywordTree) {
        try KeywordTree([keyword(1, "Italy"), keyword(2, "Rome", in: 1), keyword(3, "rome", in: 1)])
    }
    #expect(try KeywordTree([keyword(1, "Rome"), keyword(2, "Rome", in: 1)]).keywords.count == 2)
}

@Test func aKeywordHasTheSamePlaceOnlyWithTheSameCanonicalNameUnderTheSameParent() throws {
    #expect(try keyword(1, "Rome").hasSamePlace(as: keyword(2, "ROME")))
    #expect(try keyword(1, "Café").hasSamePlace(as: keyword(2, "Cafe\u{0301}")))
    #expect(try !keyword(1, "Rome").hasSamePlace(as: keyword(2, "Milan")))
    #expect(try !keyword(1, "Rome").hasSamePlace(as: keyword(2, "Rome", in: 3)))
}

@Test func findingKeywordsByTextNeedsVisibleText() throws {
    let tree = try makeTree()
    #expect(tree.keywords(containing: "") == nil)
    #expect(tree.keywords(containing: " \u{200B} ") == nil)
    #expect(tree.keywords(containing: "caf")?.map(\.id) == [7, 8])
    #expect(tree.keywords(containing: "zzz") == [])
}

@Test func aTreeHasNoCyclesAndNoUnknownParents() throws {
    for keywords in try [
        [keyword(1, "A", in: 1)],
        [keyword(1, "A", in: 2), keyword(2, "B", in: 1), keyword(3, "C")],
        [keyword(1, "A", in: 9)],
        [keyword(1, "A"), keyword(1, "B")],
        [keyword(1, "A"), keyword(1, "B", in: 1)],
    ] {
        #expect(throws: CatalogError.invalidKeywordTree) { try KeywordTree(keywords) }
    }
}

@Test func aChoiceStandsForAKeywordOnceItExists() throws {
    let tree = try makeTree()
    #expect(tree.id(of: .existing(3)) == 3)
    #expect(tree.id(of: .existing(99)) == nil)
    #expect(try tree.id(of: .new(path("italy > ROME"), inside: nil)) == 1)
    #expect(try tree.id(of: .new(path("Food"), inside: 5)) == 6)
    // There is a Rome, but not at the top.
    #expect(try tree.id(of: .new(path("Rome"), inside: nil)) == nil)
    #expect(try tree.id(of: .new(path("Italy > Pisa"), inside: nil)) == nil)
}

// MARK: - One move or new name

private func checkMove(_ id: Int64, into parentID: Int64?, in keywords: [Keyword]) throws {
    let moved = try #require(keywords.first { $0.id == id })
    try KeywordTree.checkMove(of: moved, into: parentID, among: keywords.map(KeywordTree.Place.init))
}

private func checkRename(_ id: Int64, to name: String, in keywords: [Keyword]) throws {
    let renamed = try #require(keywords.first { $0.id == id })
    try KeywordTree.checkRename(
        of: renamed, to: KeywordName(name), among: keywords.map(KeywordTree.Place.init))
}

@Test func aKeywordCannotGoIntoItselfOrOneInsideIt() throws {
    let keywords = try makeTree().keywords
    // Italy into Italy, Rome and Forum.
    for target in [2, 1, 3] as [Int64] {
        #expect(throws: CatalogError.invalidKeywordTree, "\(target)") { try checkMove(2, into: target, in: keywords) }
    }
    try checkMove(2, into: 5, in: keywords)
    try checkMove(3, into: 2, in: keywords)
    try checkMove(1, into: nil, in: keywords)
}

@Test func aKeywordCannotGoWhereItsNameIsTaken() throws {
    let keywords = try makeTree().keywords + [keyword(9, "ROME"), keyword(10, "Cafe\u{301}", in: 5)]
    #expect(throws: CatalogError.keywordNameTaken(by: 6)) { try checkMove(4, into: 5, in: keywords) }
    #expect(throws: CatalogError.keywordNameTaken(by: 10)) { try checkMove(7, into: 5, in: keywords) }
    #expect(throws: CatalogError.keywordNameTaken(by: 9)) { try checkMove(1, into: nil, in: keywords) }
    // Where it is already, only it has the name.
    try checkMove(4, into: 2, in: keywords)
}

/// Another name wouldn't help, so that isn't the reason to give.
@Test func aPlaceInsideTheKeywordIsRefusedBeforeItsNameIsCompared() throws {
    let keywords = try [keyword(1, "Japan"), keyword(2, "Kyoto", in: 1), keyword(3, "Japan", in: 2)]
    #expect(throws: CatalogError.invalidKeywordTree) { try checkMove(1, into: 2, in: keywords) }
}

@Test func aNewNameHasToBeFreeInTheSamePlace() throws {
    let keywords = try makeTree().keywords
    #expect(throws: CatalogError.keywordNameTaken(by: 7)) { try checkRename(8, to: "CAFE\u{301}", in: keywords) }
    #expect(throws: CatalogError.keywordNameTaken(by: 1)) { try checkRename(4, to: "ro\u{200D}me", in: keywords) }
    // Another spelling of its own name, and a name that is only taken elsewhere.
    try checkRename(7, to: "CAFE\u{301}", in: keywords)
    try checkRename(6, to: "Rome", in: keywords)
    try checkRename(8, to: "Rome", in: keywords)
}

/// Something else changed the catalog. Then `KeywordTree` can't be built, but keywords that have
/// nothing to do with the damage can still be changed.
@Test func damageElsewhereIsNoReasonToRefuse() throws {
    let keywords = try [
        keyword(1, "Loop", in: 2), keyword(2, "Knot", in: 1), keyword(3, "Lost", in: 99),
        keyword(4, "Twin"), keyword(5, "Twin"), keyword(6, "Italy"), keyword(7, "Rome", in: 6),
    ]
    #expect(throws: CatalogError.invalidKeywordTree) { try KeywordTree(keywords) }
    try checkRename(6, to: "Italia", in: keywords)
    try checkMove(7, into: nil, in: keywords)
    try checkMove(6, into: 3, in: keywords)
    try checkMove(6, into: 1, in: keywords)
    #expect(throws: CatalogError.invalidKeywordTree) { try checkMove(6, into: 7, in: keywords) }
    // This ends the loop.
    try checkMove(1, into: nil, in: keywords)
    #expect(throws: CatalogError.invalidKeywordTree) { try checkMove(1, into: 2, in: keywords) }
}

/// SQLite compares bytes, but Swift calls both spellings of "café" equal.
@Test func namesAreComparedAsTheCatalogComparesThem() throws {
    let cafe = try keyword(1, "Café")
    let places = [KeywordTree.Place(cafe), .init(id: 2, parentID: nil, comparedName: "cafe\u{301}")]
    try KeywordTree.checkRename(of: cafe, to: KeywordName("CAFÉ"), among: places)
}
